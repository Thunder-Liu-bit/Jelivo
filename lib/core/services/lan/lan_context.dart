part of 'lan_chat_sync.dart';

const _contextKey = '#context';
const _maxContextBytes = 32 * 1024 * 1024;
const _chunkBytes = 256 * 1024;

// Only the history record travels. Do not copy compression tasks, live
// configuration, database owner IDs, or any other extension records.
Uint8List _operationBytes(ContextOperation op) => utf8.encode(
  jsonEncode({
    ...op.toJson(),
    'createdAt': op.createdAt.toUtc().toIso8601String(),
  }),
);

// A backup merge remaps operation IDs, even when message IDs are unchanged.
// Compare the complete record with intra-history references expressed by
// position. Preserve the recipient's existing IDs when appending descendants.
ContextOperation _remapOperation(ContextOperation op, Map<String, String> ids) {
  final details = {...op.compressionDetails};
  if (details['carried'] case final Map carried) {
    if (carried['items'] case final List items) {
      details['carried'] = {
        ...carried,
        'items': [
          for (final item in items.cast<Map>())
            {
              ...item,
              if (ids.containsKey(item['fromOperationId']))
                'fromOperationId': ids[item['fromOperationId']],
            },
        ],
      };
    }
  }
  return ContextOperation.fromJson({
    ...op.toJson(),
    'id': ids[op.id] ?? op.id,
    'dependencies': [for (final id in op.dependencies) ids[id] ?? id],
    'compressionDetails': details,
  });
}

List<LanMap> _contextIndex(List<ContextOperation> history) {
  final ids = {for (final (index, op) in history.indexed) op.id: '#$index'};
  return [
    for (final op in history)
      {
        'id': op.id,
        'hash': lanEncodedHash(_operationBytes(_remapOperation(op, ids))),
        'bytes': _operationBytes(op).length,
      },
  ];
}

String _indexDigest(List<LanMap> index) =>
    lanHash([for (final item in index) item['hash']]);

String _contextDigest(List<ContextOperation> history) =>
    _indexDigest(_contextIndex(history));

bool _boundedContext(List<LanMap> index) {
  var remaining = _maxContextBytes;
  final ids = <String>{};
  for (final item in index) {
    final id = item['id'] as String;
    final length = item['bytes'] as int;
    if (!validLanId(id) ||
        !ids.add(id) ||
        length <= 0 ||
        (remaining -= length) < 0 ||
        (item['hash'] as String).length != 64) {
      return false;
    }
  }
  return true;
}

bool _contextNeedsFiles(ContextOperation op) =>
    op.isNative ||
    op.carried?.items.any(
          (item) => item.imageHandles.isNotEmpty || item.wire != null,
        ) ==
        true;

bool _validContext(
  List<ContextOperation> history,
  List<LanMap> rows, {
  required bool files,
}) {
  if (history.isEmpty) return true;
  final groups = {for (final row in rows) row['group'] ?? row['id']};
  final revisions = {for (final row in rows) row['id']};
  final seen = <String>{};
  final active = <String>{};
  for (final op in history) {
    if (!seen.add(op.id)) return false;
    if (!files && _contextNeedsFiles(op)) return false;
    if (op.revoked) continue;
    final sources = op.compressionDetails['sourceRevisionIds'];
    if (sources is List && !sources.every(revisions.contains)) return false;
    if (!groups.contains(op.anchorGroupId) ||
        !groups.contains(op.appliedAfterGroupId) ||
        !op.sourceGroups.every(groups.contains) ||
        !op.dependencies.every(active.contains) ||
        !active.add(op.id)) {
      return false;
    }
    if (op.isNative && op.nativePayload == null) return false;
    if (op.compressionDetails['carried'] != null && op.carried == null) {
      return false;
    }
  }
  return true;
}

// A local rewrite of text covered by the other side's summary cannot be
// merged into that summary merely because the group ID stayed the same.
bool _coversChangedSource(
  List<ContextOperation> history,
  List<LanMap> rows,
  Set<String> changes,
) {
  final affected = {
    for (final row in rows)
      if (changes.contains(row['id'])) row['group'] ?? row['id'],
  };
  return history.any(
    (op) =>
        !op.revoked &&
        op.isCompression &&
        op.sourceGroups.any(affected.contains),
  );
}

enum _HistoryAction { same, send, receive, conflict }

/// Operation order, revocations and dependencies form a single history.
/// A strict prefix can catch up even on the first post-upgrade sync. Edits
/// require a common checkpoint. Never pick a winner by wall clock.
_HistoryAction _historyAction(
  List<LanMap> mine,
  List<LanMap> theirs,
  String? base,
  String? peerBase,
) {
  final a = _indexDigest(mine);
  final b = _indexDigest(theirs);
  if (a == b) return _HistoryAction.same;
  final longer = mine.length >= theirs.length ? mine : theirs;
  final shorter = mine.length >= theirs.length ? theirs : mine;
  var prefix = true;
  for (var i = 0; i < shorter.length; i++) {
    if (shorter[i]['hash'] != longer[i]['hash']) prefix = false;
  }
  if (prefix && longer.length > shorter.length) {
    return mine.length > theirs.length
        ? _HistoryAction.send
        : _HistoryAction.receive;
  }
  if (base != null && base == peerBase) {
    if (base == a && theirs.length >= mine.length) {
      return _HistoryAction.receive;
    }
    if (base == b && mine.length >= theirs.length) return _HistoryAction.send;
  }
  return _HistoryAction.conflict;
}

extension _LanContextExchange on LanChatSync {
  // Keep incompatible histories local while continuing to deliver independent
  // revisions. Both sides must remove exactly the same protected replacements
  // before negotiating pages, even when only one has a compression history.
  Future<_HistoryAction> _protectHistory(
    String id,
    ChatPlan plan,
    _HistoryAction action,
    List<LanMap> rows,
    List<LanMap> theirs,
    Map<String, String> previous,
    List<LanMap> mine,
  ) async {
    final replacements = <String>{
      for (final row in rows)
        if (plan.receive.containsKey(row['id']) &&
            !plan.repair.contains(row['id']))
          row['id'] as String,
      for (final row in theirs)
        if (plan.send.containsKey(row['id']) &&
            !plan.repair.contains(row['id']))
          row['id'] as String,
    };
    if (replacements.isEmpty &&
        plan.held.isEmpty &&
        plan.selectionDifferences.isEmpty) {
      return action;
    }
    final history = mine.isEmpty
        ? const <ContextOperation>[]
        : await repository.readContextOperations(id);
    if (_contextDigest(history) != _indexDigest(mine)) {
      throw StateError('Context changed');
    }
    final sources = <String>{
      for (final op in history)
        if (!op.revoked) ...[
          op.anchorGroupId,
          op.appliedAfterGroupId,
          ...op.sourceGroups,
        ],
    };
    final protected = <LanMap>[];
    var unsafe = plan.selectionDifferences.any(sources.contains);
    for (final row in rows) {
      final revision = row['id'] as String;
      if (!sources.contains(row['group'] ?? revision)) continue;
      if (plan.held.contains(revision)) unsafe = true;
      if (replacements.contains(revision)) protected.add({'id': revision});
    }
    final blocked = await _exchangeList('protected', protected);
    for (final item in [...protected, ...blocked]) {
      final revision = item['id'] as String;
      if (!replacements.contains(revision)) throw const FormatException();
      plan.revisionHeld = true;
      plan.retain(revision, previous);
      unsafe = true;
    }
    if (action == _HistoryAction.same || action == _HistoryAction.conflict) {
      return action;
    }
    final peer = await _channel.swap('historySafe', {'id': id, 'ok': !unsafe});
    if (peer['id'] != id) throw const FormatException();
    return unsafe || peer['ok'] != true ? _HistoryAction.conflict : action;
  }

  /// Exchange only missing/changed operations, in bounded frames. Validate
  /// the entire chain before accepting any message pages for this chat.
  Future<List<ContextOperation>?> _transferHistory(
    String id,
    _HistoryAction action,
    List<LanMap> mine,
    List<LanMap> theirs,
    List<LanMap> rows,
  ) async {
    if (action == _HistoryAction.same) return null;
    final sending = action == _HistoryAction.send;
    final local = await repository.readContextOperations(id);
    if (lanHash(_contextIndex(local)) != lanHash(mine)) {
      throw StateError('Context changed during scan');
    }
    final source = sending ? mine : theirs;
    final target = sending ? theirs : mine;
    final ids = <String, String>{
      for (var i = 0; i < target.length && i < source.length; i++)
        source[i]['id'] as String: target[i]['id'] as String,
    };
    final next = <ContextOperation>[];
    for (final (i, item) in source.indexed) {
      if (i < target.length && item['hash'] == target[i]['hash']) {
        if (!sending) next.add(local[i]);
        continue;
      }
      final length = item['bytes'] as int;
      if (sending) {
        final bytes = _operationBytes(local[i]);
        for (var start = 0; start < length; start += _chunkBytes) {
          await _channel.bytes(
            Uint8List.sublistView(
              bytes,
              start,
              min(start + _chunkBytes, length),
            ),
          );
        }
      } else {
        final bytes = Uint8List(length);
        for (var start = 0; start < length; start += _chunkBytes) {
          final size = min(length - start, _chunkBytes);
          final chunk = await _channel.receive(limit: size);
          if (chunk.length != size) throw const FormatException();
          bytes.setRange(start, start + size, chunk);
        }
        final op = ContextOperation.fromJson(
          jsonDecode(utf8.decode(bytes)) as LanMap,
        );
        if (op.id != item['id']) {
          throw const FormatException();
        }
        next.add(_remapOperation(op, ids));
      }
    }
    if (sending) return null;
    if (_contextDigest(next) != _indexDigest(theirs) ||
        !_validContext(next, rows, files: _files != null)) {
      throw const FormatException();
    }
    return next;
  }
}
