import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals, mapEquals, setEquals;

import '../../database/chat_database_repository.dart';
import '../../models/assistant.dart';
import '../../models/chat_message.dart';
import '../../models/context_operation.dart';
import '../../models/conversation.dart';
import '../../models/conversation_folder.dart';
import '../../models/message_part.dart';
import '../../providers/assistant_provider.dart';
import 'chat_plan.dart';
import 'lan_attachments.dart';
import 'lan_channel.dart';
import 'lan_settings.dart';

part 'lan_context.dart';
part 'lan_report.dart';
part 'lan_assistant.dart';

enum ChatSyncPhase {
  scanning,
  comparing,
  sending,
  receiving,
  saving,
  confirming,
}

typedef ChatSyncProgress =
    void Function(ChatSyncPhase phase, int done, int total);

typedef LanRecovery = ({
  String id,
  String title,
  String state,
  DateTime deletedAt,
});

final class ChatSyncResult {
  final report = LanRoundReport();
  int sent = 0;
  int received = 0;
  int sentBytes = 0;
  int receivedBytes = 0;
  int skipped = 0;
  int pages = 0;
  bool foldersChanged = false;
  final changed = <String>{};
  final recoverable = <String, LanRecovery>{};
  final conflicts = <String, String>{};
  final partial = <String, String>{};
}

/// Both peers leave the current chat at a negotiated frame boundary. A
/// deferred page was never acknowledged and the prior agreement stays intact.
final class _DeferredChat implements Exception {
  const _DeferredChat([this.note = SyncNote.peerPaused]);
  final SyncNote note;
}

final class _LocalChat {
  _LocalChat(this.chat, this.previous);
  final Conversation chat;
  final Map<String, String> previous;
  final rows = <LanMap>[];
  final fingerprints = <String, String>{};
  late LanMap header;
}

/// Manual, additive sync. Rebuild the manifest on each connection, including
/// after losing an ACK. Committed rows are their own durable delivery receipts.
final class LanChatSync {
  // Peers without operation histories must not acknowledge a partial chat.
  static const protocolVersion = 2;
  LanChatSync({
    required this.repository,
    required this.root,
    required this.cache,
    required this.includeFiles,
    this.progress,
    this.pageBytes = 1024 * 1024,
    this.onChanged,
    this.assistants,
    this.settings,
    LanChannel? channel,
    this.scope,
    this.expectedGeneration,
    this.expectedPeer,
    this.restore,
  }) : _channel = channel ?? LanChannel();
  final ChatDatabaseRepository repository;
  final AssistantProvider? assistants;
  final LanSettingsSync? settings;
  final Directory root;
  final Directory cache;
  final bool includeFiles;
  final ChatSyncProgress? progress;
  final int pageBytes;
  final Future<void> Function(Set<String>)? onChanged;
  final result = ChatSyncResult();
  LanRoundReport get _report => result.report;
  String? _activeChat;
  ChatSyncPhase _phase = ChatSyncPhase.scanning;
  void _block(String id, SyncNote reason) {
    _blocked.add(id);
    _report._note(id, reason);
  }

  void _pause(String id, SyncNote reason) {
    _paused.add(id);
    _report._note(id, reason);
  }

  void _fileProgress(int bytes) {
    final id = _activeChat;
    if (id != null) {
      final detail = _report._chat(id);
      if (_phase == ChatSyncPhase.sending) {
        detail.sentBytes += bytes;
      } else {
        detail.receivedBytes += bytes;
      }
    }
    _show(_phase);
  }

  final LanChannel _channel;
  final Set<String>? scope;
  final String? expectedGeneration;
  final String? expectedPeer;
  final LanRecovery? restore;
  final _local = <String, _LocalChat>{};
  final _blocked = <String>{};
  final _paused = <String>{};
  late final String _generation;
  late final String _peer;
  late final bool _mergeRows;
  late final bool _deferRows;
  LanAttachments? _files;
  int get transferredBytes => (_files?.sent ?? 0) + (_files?.received ?? 0);
  int _done = 0;
  int _total = 0;
  bool authenticated = false;
  static const _prepareTimeout = Duration(minutes: 5);

  void close() => _channel.close();
  void _show(ChatSyncPhase phase) {
    _phase = phase;
    progress?.call(phase, _done, _total);
  }

  Future<ChatSyncResult> run({
    InternetAddress? host,
    ChatInvite? join,
    required void Function(String) onInvite,
  }) async {
    return _channel.run(
      host: host,
      join: join,
      onInvite: onInvite,
      exchange: runConnected,
    );
  }

  /// One bounded round over a channel which has already authenticated.
  Future<ChatSyncResult> runConnected() async {
    _report._watch.start();
    try {
      _channel.resetBudget();
      return await _run();
    } finally {
      // Local commits and validated page receipts survive a missing final
      // confirmation. Keep actual byte counters even after cancellation.
      if (!_report.confirmed && _activeChat != null) {
        _report._note(_activeChat!, SyncNote.interrupted);
      }
      result.sentBytes = _files?.sent ?? 0;
      result.receivedBytes = _files?.received ?? 0;
      _report._finish(result);
      if (result.changed.isNotEmpty || result.foldersChanged) {
        await onChanged?.call(result.changed);
      }
    }
  }

  Future<ChatSyncResult> _run() async {
    authenticated = true;
    _show(ChatSyncPhase.scanning);
    _generation = await repository.lanGeneration();
    if (expectedGeneration != null && expectedGeneration != _generation) {
      throw StateError('Database replaced');
    }
    final hello = await _channel.swap('hello', {
      'version': protocolVersion,
      'id': _generation,
      'files': includeFiles,
      'quotaErrors': true,
      'mergeRows': true,
      'deferRows': true,
      'folders': true,
      if (settings != null) 'settings': LanSettingsSync.version,
      if (settings != null && scope?.isEmpty == true) 'settingsOnly': true,
    });
    _peer = hello['id'] as String;
    _mergeRows = hello['mergeRows'] == true;
    _deferRows = hello['deferRows'] == true;
    if (hello['version'] != protocolVersion ||
        expectedPeer != null && _peer != expectedPeer ||
        !RegExp(r'^[a-f0-9-]{36}$').hasMatch(_peer) ||
        _peer == _generation) {
      throw const FormatException();
    }
    _files = includeFiles && hello['files'] == true
        ? LanAttachments(root, cache, _channel, repository, _fileProgress)
        : null;
    final sync = settings;
    if (sync != null) {
      if (hello['settings'] == LanSettingsSync.version) {
        await sync.exchange(
          repository: repository,
          generation: _generation,
          peer: _peer,
          channel: _channel,
          result: _report.settings,
          automatic: expectedGeneration != null,
        );
        if (scope?.isEmpty == true && hello['settingsOnly'] == true) {
          return _confirm();
        }
      } else {
        _report.settings.unsupported = true;
      }
    }
    final headers = await _index(quotaErrors: hello['quotaErrors'] == true);
    _done = 0;
    _total = 0;
    _show(ChatSyncPhase.comparing);
    // Wait for both scans before transmitting manifests. On a large library
    // the faster peer could otherwise exhaust the socket's write window.
    await _channel.swap('ready', const {}, wait: _prepareTimeout);
    // A peer may have taken minutes to scan. Replace any newly archived
    // manifests with an opaque skip, also understood by older v2 clients.
    for (final id in await repository.staleLanChats(
      _local.values.map((item) => item.chat),
    )) {
      _pause(id, SyncNote.changed);
    }
    for (final id in await repository.lanArchivedIds(scope)) {
      _pause(id, SyncNote.archived);
    }
    if (_paused.isNotEmpty) {
      headers.removeWhere((row) => _paused.contains(row['id']));
      for (final id in _paused) {
        _local.remove(id);
        _blocked.add(id);
        headers.add({'id': id, 'skip': true, 'paused': true});
      }
    }
    final other = await _exchangeList('chats', headers);
    final remote = <String, LanMap>{};
    for (final item in other) {
      final id = item['id'] as String;
      if (!validLanId(id) ||
          remote.containsKey(id) ||
          (scope != null && !scope!.contains(id))) {
        throw const FormatException();
      }
      remote[id] = item;
    }
    final ids = {..._local.keys, ...remote.keys, ..._blocked}.toList()..sort();
    _total = ids.length;
    for (final id in ids) {
      _channel.check();
      _show(ChatSyncPhase.comparing);
      final peer = remote[id];
      final local = _local[id];
      if (_paused.contains(id) ||
          (peer?['skip'] == true && peer?['paused'] == true)) {
        // This is neither a deletion nor a conflict. Preserve the last
        // agreement and resume from it after the local archive is restored.
        if (!_paused.contains(id)) _report._note(id, SyncNote.peerPaused);
        _done++;
        continue;
      }
      _activeChat = id;
      // A recovery request applies only to the exact peer manifest shown
      // before confirmation. Changed, missing or busy copies stay blocked.
      final wanted = _requests[id];
      if (wanted != null && peer?['state'] == wanted.state) {
        await _syncChat(id, null, peer);
      } else if (local != null &&
          peer?['skip'] == true &&
          peer?['restore'] == local.header['state'] &&
          expectedGeneration != null) {
        await _syncChat(id, local, null);
      } else if (_blocked.contains(id) || peer?['skip'] == true) {
        if (expectedGeneration != null &&
            _blocked.contains(id) &&
            !_skippedLive.contains(id) &&
            peer?['state'] is String &&
            peer?['title'] is String &&
            (await repository.lanAgreement(_peer, id)).isNotEmpty) {
          final deleted = await repository.lanDeletedAt(id);
          if (deleted != null) {
            result.recoverable[id] = (
              id: id,
              title: peer!['title'] as String,
              state: peer['state'] as String,
              deletedAt: deleted,
            );
          }
        }
        if (_local.containsKey(id) ||
            peer?['state'] != null ||
            peer?['busy'] == true ||
            _skippedLive.contains(id)) {
          result.skipped++;
          if (_blocked.contains(id) && !_skippedLive.contains(id)) {
            _report._note(id, SyncNote.deleted);
          } else if (!_blocked.contains(id)) {
            _report._note(id, SyncNote.peerSkipped);
          }
        }
      } else {
        await _syncChat(id, _local[id], peer);
      }
      _activeChat = null;
      _done++;
    }
    if (hello['folders'] == true) {
      // A folder-only change wakes the foreground session via its UUID.
      // Definitions travel even if this round has no active conversations.
      final owners = <String, String>{};
      for (final id in ids) {
        final local = _local[id]?.header;
        final peer = remote[id];
        if (_paused.contains(id) ||
            peer?['paused'] == true ||
            result.conflicts.containsKey(id) ||
            (_blocked.contains(id) && !result.changed.contains(id)) ||
            (peer?['skip'] == true && peer?['restore'] != local?['state'])) {
          continue;
        }
        final owner = (local ?? peer)?['assistant'] as String?;
        if (owner == null ||
            (local != null &&
                peer?['state'] != null &&
                peer?['assistant'] != owner)) {
          continue;
        }
        owners[id] = owner;
      }
      final state = await repository.readFolders(chatIds: scope);
      final paused = await repository.lanArchivedIds(scope);
      final incoming = await _exchangeList('folders', [
        for (final f in state.definitions.values) f.toJson(),
        for (final link in state.links.values)
          if (owners[link.id] == link.assistant && !paused.contains(link.id))
            link.toJson(),
      ]);
      if (incoming.isNotEmpty) {
        result.foldersChanged = await repository.mergeLanFolders(
          incoming.map(FolderEntry.fromJson),
          owners,
          onCommitted: (entry) {
            if (entry.link) {
              _report._chat(entry.id).folderChanged = true;
            } else {
              _report.folderDefinitions++;
            }
          },
          generation: _generation,
          receiving: expectedGeneration != null,
        );
      }
    }
    return _confirm();
  }

  Future<ChatSyncResult> _confirm() async {
    _show(ChatSyncPhase.confirming);
    final receipt = await _channel.swap('done', {
      'count': _done,
    }, wait: _prepareTimeout);
    if (receipt['count'] != _done) throw const FormatException();
    _report.confirmed = true;
    return result;
  }

  final _skippedLive = <String>{};
  final _requests = <String, LanRecovery>{};
  Future<List<LanMap>> _index({required bool quotaErrors}) async {
    final headers = <LanMap>[];
    final filter = scope;
    final contextIds = await repository.lanContextIds(filter);
    final busy = await repository.lanBusyChats(filter);
    final chats = filter == null
        ? await repository.getAllConversationSummaries()
        : await repository.lanChatSummaries(filter);
    _total = chats.length;
    final live = {for (final c in chats) c.id};
    if (filter != null) {
      _blocked.addAll(
        await repository.blockedLanChats(_peer, filter.difference(live)),
      );
    } else {
      _blocked.addAll(
        (await repository.previouslySyncedChats(_peer)).difference(live),
      );
      for (final deleted in await repository.readTombstones(
        scope: ChatDatabaseRepository.tombstoneScopeConversation,
      )) {
        if (!live.contains(deleted.entityId)) _blocked.add(deleted.entityId);
      }
    }
    for (final chat in chats) {
      _channel.check();
      _show(ChatSyncPhase.scanning);
      _done++;
      final id = chat.id;
      if (!validLanId(id)) throw const FormatException();
      if (chat.archivedAtMillis != null) {
        _pause(id, SyncNote.archived);
        continue;
      }
      if (busy.contains(id) || chat.extras.containsKey('subagent')) {
        _block(id, busy.contains(id) ? SyncNote.busy : SyncNote.subtask);
        continue;
      }
      final previous = await repository.lanAgreement(_peer, id);
      final local = _LocalChat(chat, previous);
      final ids = await repository.getMessageIds(id);
      for (var i = 0; i < ids.length; i += 64) {
        _channel.check();
        final batch = ids.sublist(i, min(i + 64, ids.length));
        final messages = await repository.getMessagesByIds(batch);
        if (messages.length != batch.length) {
          // A local deletion raced the scan. No incomplete manifest may
          // leave this device, but independent conversations can proceed.
          _block(id, SyncNote.changed);
          break;
        }
        for (final m in messages) {
          if (m.conversationId != id) throw StateError('Chat changed');
          // Test 02 rejects unknown part kinds mid-page. Defer only this
          // chat until the other device understands 1.3.11 quota notices.
          if (!quotaErrors && m.parts.any((p) => p is ProviderQuotaErrorPart)) {
            _block(id, SyncNote.peerVersion);
            break;
          }
          var fileBlocked = false;
          final wire = await projectMessage(
            m,
            _files,
            onFileBlocked: () => fileBlocked = true,
          );
          final encoded = wire == null ? null : utf8.encode(jsonEncode(wire));
          if (wire == null ||
              encoded == null ||
              encoded.length > LanChannel.maxFrame - 4096) {
            _block(
              id,
              fileBlocked
                  ? (_files == null
                        ? SyncNote.filesDisabled
                        : SyncNote.fileUnavailable)
                  : wire != null
                  ? SyncNote.oversized
                  : m.isStreaming
                  ? SyncNote.busy
                  : SyncNote.unsupported,
            );
            break;
          }
          local.fingerprints[m.id] = localFingerprint(m);
          local.rows.add({
            'id': m.id,
            'hash': lanEncodedHash(encoded),
            if (_mergeRows) 'body': lanBodyHash(wire),
            if (_mergeRows) 'time': m.timestamp.microsecondsSinceEpoch,
            if (_files?.needsRepair(wire) == true) 'missing': true,
            'group': m.groupId,
            'version': m.version,
            if (previous.containsKey('m:${m.id}'))
              'base': previous['m:${m.id}'],
          });
        }
        if (_blocked.contains(id)) break;
      }
      if (_blocked.contains(id)) continue;
      final history = contextIds.contains(id) || chat.truncateIndex >= 0
          ? await repository.readContextOperations(id)
          : const <ContextOperation>[];
      final context = _contextIndex(history);
      if (!_validContext(history, local.rows, files: _files != null) ||
          !_boundedContext(context)) {
        _block(
          id,
          _files == null && history.any(_contextNeedsFiles)
              ? SyncNote.filesDisabled
              : SyncNote.contextInvalid,
        );
        continue;
      }
      local.header = {
        'id': id,
        'context': context,
        'contextBase': previous[_contextKey],
        'title': chat.title,
        'assistant': chat.assistantId,
        'base': previous['@'],
        'created': chat.createdAt.microsecondsSinceEpoch,
        'updated': chat.updatedAt.microsecondsSinceEpoch,
        'selections': chat.versionSelections,
        'removed': [
          for (final key in previous.keys)
            if (key.startsWith('m:') &&
                !local.fingerprints.containsKey(key.substring(2)))
              key.substring(2),
        ],
        'state': lanHash([
          chat.title,
          chat.assistantId,
          _indexDigest(context),
          for (final row in local.rows)
            [row['id'], row['hash'], row['missing']],
        ]),
      };
      if (utf8.encode(jsonEncode(local.header)).length >
          LanChannel.maxFrame - 4096) {
        _block(id, SyncNote.oversized);
        continue;
      }
      _local[id] = local;
      headers.add(local.header);
    }
    for (final id in _blocked) {
      if (live.contains(id)) _skippedLive.add(id);
      final request = restore;
      if (expectedGeneration != null &&
          request != null &&
          request.id == id &&
          !live.contains(id) &&
          await repository.lanDeletedAt(id) == request.deletedAt &&
          (await repository.lanAgreement(_peer, id)).isNotEmpty) {
        _requests[id] = request;
      }
      headers.add({
        'id': id,
        'skip': true,
        'busy': live.contains(id),
        if (_requests.containsKey(id)) 'restore': _requests[id]!.state,
      });
    }
    return headers;
  }

  Future<List<LanMap>> _exchangeList(String type, List<LanMap> mine) async {
    Future<void> send() async {
      for (final page in _pages(mine, 1024 * 1024)) {
        await _channel.send(type, {'rows': page});
      }
      await _channel.send(type, {'rows': []});
    }

    if (_channel.serving) await send();
    final remote = <LanMap>[];
    while (true) {
      final packet = await _channel.read(type, wait: _prepareTimeout);
      final page = (packet['rows'] as List).cast<LanMap>();
      if (page.isEmpty) break;
      if (remote.length + page.length > 500000) throw const FormatException();
      remote.addAll(page);
    }
    if (!_channel.serving) await send();
    return remote;
  }

  Iterable<List<LanMap>> _pages(List<LanMap> rows, int budget) sync* {
    var page = <LanMap>[];
    var bytes = 0;
    for (final row in rows) {
      final size = utf8.encode(jsonEncode(row)).length + 1;
      if (page.isNotEmpty && (bytes + size > budget || page.length >= 128)) {
        yield page;
        page = [];
        bytes = 0;
      }
      page.add(row);
      bytes += size;
    }
    if (page.isNotEmpty) yield page;
  }

  Future<void> _syncChat(String id, _LocalChat? local, LanMap? peer) async {
    final old = local?.previous ?? <String, String>{};
    final rows = local?.rows ?? <LanMap>[];
    if (local != null &&
        peer != null &&
        local.header['state'] == peer['state']) {
      final agree = {
        '@': lanHash(local.chat.title),
        _contextKey: _indexDigest(local.header['context'] as List<LanMap>),
        for (final row in rows)
          'm:${row['id']}': (row['body'] ?? row['hash']) as String,
      };
      if (!mapEquals(old, agree)) {
        await repository.rememberLanAgreement(
          _generation,
          _peer,
          id,
          agree,
          ifStillActive: local.chat,
        );
      }
      return;
    }
    // Another long chat might have taken minutes since the manifest was
    // sent. Negotiate a pause in the existing revision exchange, without
    // adding a round trip per chat or sending the inactive chat's rows.
    final defer =
        local != null && !await repository.lanChatStillActive(local.chat);
    if (defer && !_deferRows) throw StateError('Chat no longer active');
    final theirs = await _exchangeList(
      'revisions',
      defer
          ? [
              {'defer': true},
            ]
          : rows,
    );
    if (defer ||
        (_deferRows && theirs.length == 1 && theirs.single['defer'] == true)) {
      _pause(id, defer ? SyncNote.changed : SyncNote.peerPaused);
      return;
    }
    var blocked = SyncNote.historyMismatch;
    final plan = ChatPlan.compare(
      onBlocked: (issue) {
        blocked = switch (issue) {
          ChatPlanBlock.history => SyncNote.historyMismatch,
          ChatPlanBlock.revision => SyncNote.revisionMismatch,
          ChatPlanBlock.olderPeer => SyncNote.peerVersion,
          ChatPlanBlock.file => SyncNote.fileUnavailable,
          ChatPlanBlock.deletion => SyncNote.deletionProtected,
        };
      },
      local: local?.header,
      remote: peer,
      mine: rows,
      theirs: theirs,
      previous: old,
      mergeRows: _mergeRows,
    );
    void isolate(SyncNote reason) {
      _report._note(id, reason);
      result.skipped++;
      result.conflicts[id] = local?.chat.title ?? peer!['title'] as String;
    }

    if (plan == null) {
      isolate(blocked);
      return;
    }
    final mine = (local?.header['context'] as List? ?? const []).cast<LanMap>();
    final other = (peer?['context'] as List? ?? const []).cast<LanMap>();
    if (!_boundedContext(other)) throw const FormatException();
    if (!_mergeRows && (mine.isNotEmpty || other.isNotEmpty)) {
      // A compression must not be applied over a different source revision.
      // Defer this chat if a conflicting edit or selection is unresolved.
      final selections = local?.chat.versionSelections ?? const <String, int>{};
      final remoteSelections = Map<String, int>.from(
        (peer?['selections'] as Map?) ?? {},
      );
      if (plan.messageConflict ||
          selections.entries.any(
            (e) =>
                remoteSelections.containsKey(e.key) &&
                remoteSelections[e.key] != e.value,
          )) {
        isolate(SyncNote.peerVersion);
        return;
      }
    }
    var action = _historyAction(
      mine,
      other,
      old[_contextKey],
      peer?['contextBase'] as String?,
    );
    if (_mergeRows && (mine.isNotEmpty || other.isNotEmpty)) {
      action = await _protectHistory(id, plan, action, rows, theirs, old, mine);
    } else if (action == _HistoryAction.conflict) {
      isolate(SyncNote.contextHeld);
      return;
    }
    if (!_mergeRows && action != _HistoryAction.same) {
      final source = action == _HistoryAction.send ? rows : theirs;
      final replacements = action == _HistoryAction.send
          ? plan.receive
          : plan.send;
      final changed = {
        for (final row in source)
          if (replacements.containsKey(row['id']) &&
              !plan.repair.contains(row['id']))
            row['id'] as String,
      };
      if (changed.isNotEmpty) {
        final unsafe =
            action == _HistoryAction.send &&
            _coversChangedSource(
              await repository.readContextOperations(id),
              source,
              changed,
            );
        final check = await _channel.swap('sources', {'id': id, 'ok': !unsafe});
        if (check['id'] != id) throw const FormatException();
        if (unsafe || check['ok'] != true) {
          isolate(SyncNote.contextHeld);
          return;
        }
      }
    }
    // A global revision ID can already belong to another conversation
    // after a restore/fork. Decide together before writing even page one.
    if (plan.receive.isNotEmpty ||
        plan.send.isNotEmpty ||
        _deferRows &&
            (action != _HistoryAction.same || local == null || peer == null)) {
      final foreign = await repository.hasForeignLanMessages(
        id,
        plan.receive.keys,
      );
      final busy =
          _deferRows &&
          local != null &&
          !await repository.lanChatStillActive(local.chat);
      final check = await _channel.swap('owners', {
        'id': id,
        'ok': !foreign,
        if (busy) 'defer': true,
      });
      if (check['id'] != id) throw const FormatException();
      if (_deferRows && (busy || check['defer'] == true)) {
        _pause(id, busy ? SyncNote.changed : SyncNote.peerPaused);
        return;
      }
      if (foreign || check['ok'] != true) {
        isolate(SyncNote.revisionMismatch);
        return;
      }
    }
    if (local != null && (action != _HistoryAction.same || peer == null)) {
      await repository.requireActiveLanChat(id);
    }
    final incomingHistory = action == _HistoryAction.conflict
        ? null
        : await _transferHistory(id, action, mine, other, theirs);
    final owner = (local?.header ?? peer!)['assistant'] as String?;
    if ((local == null || peer == null) &&
        owner != null &&
        !await _ensureNewOwner(owner, sending: local != null)) {
      isolate(SyncNote.assistantUnavailable);
      return;
    }
    if (action != _HistoryAction.conflict) {
      plan.agreement[_contextKey] = _indexDigest(
        action == _HistoryAction.receive ? other : mine,
      );
    } else if (old[_contextKey] case final base?) {
      plan.agreement[_contextKey] = base;
    }
    late final detail = _report._chat(id);
    if (action == _HistoryAction.conflict) {
      detail.notes.add(SyncNote.contextHeld);
    }
    if (plan.missingFiles) detail.notes.add(SyncNote.fileUnavailable);
    if (plan.protectsDeletion) detail.notes.add(SyncNote.deletionProtected);
    if (plan.revisionHeld) detail.notes.add(SyncNote.revisionHeld);
    if (_mergeRows && (plan.conflict || action == _HistoryAction.conflict)) {
      result.partial[id] = plan.title;
    } else if (plan.conflict) {
      result.skipped++;
      result.conflicts[id] = plan.title;
    }
    final expected =
        local?.chat ??
        Conversation(
          id: id,
          title: plan.title,
          assistantId: owner,
          createdAt: DateTime.fromMicrosecondsSinceEpoch(
            peer!['created'] as int,
          ),
          updatedAt: DateTime.fromMicrosecondsSinceEpoch(
            peer['updated'] as int,
          ),
        );
    final modified = DateTime.fromMicrosecondsSinceEpoch(
      max(
        expected.updatedAt.microsecondsSinceEpoch,
        peer?['updated'] as int? ?? 0,
      ),
    );
    final selections = _mergeRows
        ? plan.selections
        : Map<String, int>.from((peer?['selections'] as Map?) ?? {});
    final renamedHere = local != null && local.chat.title != plan.title;
    final renamedThere =
        peer != null &&
        peer['title'] != plan.title &&
        !plan.preservesTitles &&
        !plan.conflict;
    late final incomingCounter = _SyncCounter(rows, plan, detail.received);
    late final outgoingCounter = _SyncCounter(theirs, plan, detail.sent);
    var create = local == null;
    Future<void> apply(List<ChatMessage> messages) async {
      _channel.check();
      _show(ChatSyncPhase.saving);
      await repository.applyLanPage(
        receiving: expectedGeneration != null,
        restoreDeletedAt: create ? _requests[id]?.deletedAt : null,
        restorePeer: _peer,
        generation: _generation,
        expected: expected,
        create: create,
        messages: [
          for (final m in messages)
            if (_mergeRows && m.version != plan.versions[m.id])
              m.copyWith(version: plan.versions[m.id])
            else
              m,
        ],
        replaced: {
          for (final m in messages)
            if (local?.fingerprints[m.id] != null)
              m.id: local!.fingerprints[m.id]!,
        },
        fingerprint: localFingerprint,
        updatedAt: modified,
        title: plan.title,
        selections: selections,
      );
      if (create) detail.createdHere = true;
      if (renamedHere) detail.titleChangedHere = true;
      for (final m in messages) {
        if (incomingCounter.add(m.id, m.groupId)) {
          detail.versionSample ??= m.id;
        }
      }
      create = false;
      expected.title = plan.title;
      expected.updatedAt = modified;
      result.changed.add(id);
      result.received += messages.length;
    }

    // Order by the shared plan so either peer can initiate the same protocol.
    final sending = plan.order.where(plan.send.containsKey).toList();
    final incoming = plan.order.where(plan.receive.containsKey).toList();
    try {
      if (_channel.serving && sending.isNotEmpty) {
        await _send(id, sending, plan, outgoingCounter);
      }
      if (incoming.isNotEmpty) {
        await _receive(id, incoming, plan, apply);
      }
      if (!_channel.serving && sending.isNotEmpty) {
        await _send(id, sending, plan, outgoingCounter);
      }
    } on _DeferredChat catch (e) {
      _pause(id, e.note);
      result.partial.remove(id);
      return;
    }
    if (create || expected.title != plan.title) await apply([]);
    if (!listEquals([for (final r in rows) r['id']], plan.order)) {
      await repository.orderLanMessages(
        _generation,
        id,
        plan.order,
        receiving: expectedGeneration != null,
      );
      detail.orderChanged = rows.length == plan.order.length;
      result.changed.add(id);
    }
    if (incomingHistory != null) {
      _channel.check();
      _show(ChatSyncPhase.saving);
      await repository.applyLanContext(
        generation: _generation,
        id: id,
        previous: _indexDigest(mine),
        operations: incomingHistory,
        digest: _contextDigest,
        unchanged: {
          for (final entry
              in local?.fingerprints.entries ??
                  const <MapEntry<String, String>>[])
            if (!plan.receive.containsKey(entry.key) ||
                plan.repair.contains(entry.key))
              entry.key: entry.value,
        },
        fingerprint: localFingerprint,
        order: plan.order,
        receiving: expectedGeneration != null,
      );
      detail.receivedHistory = true;
      result.changed.add(id);
    }
    final receipt = await _channel.swap('applied', {
      'id': id,
    }, wait: _prepareTimeout);
    if (receipt['id'] != id) throw const FormatException();
    if (peer == null) detail.createdThere = true;
    if (renamedThere) detail.titleChangedThere = true;
    if (action == _HistoryAction.send) detail.sentHistory = true;
    if (plan.preservesTitles ||
        (!_mergeRows && plan.conflict && local?.chat.title != peer?['title'])) {
      detail.notes.add(SyncNote.localTitle);
    }
    if (local != null &&
        peer != null &&
        local.chat.assistantId != peer['assistant']) {
      detail.notes.add(SyncNote.localOwner);
    }
    if (plan.preservesSelection) {
      detail.notes.add(SyncNote.localSelection);
      detail.versionSample ??=
          rows
                  .where(
                    (row) => plan.selectionDifferences.contains(
                      row['group'] ?? row['id'],
                    ),
                  )
                  .firstOrNull?['id']
              as String?;
    }
    if (!mapEquals(old, plan.agreement)) {
      await repository.rememberLanAgreement(
        _generation,
        _peer,
        id,
        plan.agreement,
        ifStillActive: expected,
      );
    }
  }

  Future<Never> _deferPage(String frame, String id) async {
    if (!_deferRows) throw LanChatChanged();
    await _channel.send(frame, {'defer': id});
    throw const _DeferredChat(SyncNote.changed);
  }

  Future<void> _send(
    String id,
    List<String> sending,
    ChatPlan plan,
    _SyncCounter counter,
  ) async {
    for (var i = 0; i < sending.length; i += 64) {
      _show(ChatSyncPhase.sending);
      final batch = sending.sublist(i, min(sending.length, i + 64));
      final messages = await repository.getMessagesByIds(batch);
      if (messages.length != batch.length) await _deferPage('page', id);
      final projected = <LanMap>[];
      for (final m in messages) {
        final wire = await projectMessage(m, _files);
        if (wire == null ||
            m.conversationId != id ||
            lanHash(wire) != plan.send[m.id]) {
          await _deferPage('page', id);
        }
        projected.add(wire);
      }
      for (final page in _pages(
        projected,
        min(pageBytes, LanChannel.maxFrame - 4096),
      )) {
        if (!await repository.lanChatStillActive(_local[id]!.chat)) {
          await _deferPage('page', id);
        }
        final detail = _report._chat(id);
        detail.awaitingAck = page.length;
        await _channel.send('page', {'rows': page});
        await _files?.send(page);
        final ack = await _channel.read('ack', wait: _prepareTimeout);
        if (_deferRows && ack['defer'] == id) {
          detail.awaitingAck = 0;
          throw const _DeferredChat();
        }
        if (ack['last'] != page.last['id']) throw const FormatException();
        detail.awaitingAck = 0;
        for (final row in page) {
          final revision = row['id'] as String;
          if (counter.add(revision, row['groupId'] as String?)) {
            detail.versionSample ??= revision;
          }
        }
        result.sent += page.length;
      }
    }
  }

  Future<void> _receive(
    String id,
    List<String> incoming,
    ChatPlan plan,
    Future<void> Function(List<ChatMessage>) apply,
  ) async {
    var i = 0;
    while (i < incoming.length) {
      _show(ChatSyncPhase.receiving);
      final data = await _channel.read('page', wait: _prepareTimeout);
      if (_deferRows && data['defer'] == id) throw const _DeferredChat();
      final page = (data['rows'] as List).cast<LanMap>();
      if (page.isEmpty ||
          page.length > 64 ||
          i + page.length > incoming.length) {
        throw const FormatException();
      }
      for (final wire in page) {
        final revision = incoming[i++];
        if (wire['id'] != revision ||
            wire['conversationId'] != id ||
            lanHash(wire) != plan.receive[revision]) {
          throw const FormatException();
        }
      }
      await _files?.receive(page);
      final messages = [
        for (final wire in page)
          if (!plan.repair.contains(wire['id'])) decodeLanMessage(wire, _files),
      ];
      try {
        if (messages.isNotEmpty) await apply(messages);
      } on LanChatChanged {
        await _deferPage('ack', id);
      }
      if (messages.length != page.length) {
        _report._chat(id).received.repairs += page.length - messages.length;
        result.changed.add(id);
      }
      result.pages++;
      _show(ChatSyncPhase.receiving);
      await _channel.send('ack', {'last': page.last['id']});
    }
  }
}
