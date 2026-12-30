import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show compute, listEquals;

import 'business_data.dart';
import 'business_repository.dart';
import 'business_settings_router.dart';

typedef _SyntheticEntityIdentity = ({
  String rowId,
  bool hadPayloadId,
  Object? payloadId,
});

typedef _EntityIdentities =
    Map<BusinessEntityKind, Map<String, _SyntheticEntityIdentity>>;

/// An in-memory key-value view over business data in SQLite.
///
/// Callers share and inject one instance so synchronous reads observe the same
/// snapshot. Writes are serialized and update the in-memory view only after the
/// repository operation succeeds.
final class BusinessPreferences {
  BusinessPreferences(this._repository);

  static const _providersOrderKey = 'providers_order_v1';

  final BusinessRepository _repository;
  final _localWrites = StreamController<Set<String>>.broadcast();
  final _editVersions = <String, int>{};

  // A provider can queue an edit based on the old UI while the incoming
  // write is awaiting SQLite. Detect that intent even before its own turn
  // in the serialized queue. The next round merges the newly saved value.
  void _willEdit(String key) {
    if (key == _providersOrderKey) key = BusinessEntityKind.provider.sourceKey;
    _editVersions[key] = (_editVersions[key] ?? 0) + 1;
  }

  /// Only locally initiated, durable writes wake the paired session. Remote
  /// writes update the same cache without producing a feedback loop.
  Stream<Set<String>> get localWrites => _localWrites.stream;
  bool sharesDatabaseIdentity(Object db) =>
      _repository.sharesDatabaseIdentity(db);

  Future<BusinessSnapshot> snapshotForSync() async {
    await load();
    await flushPendingWrites();
    return _repository.readSnapshot();
  }

  Future<bool> applySync({
    required BusinessSnapshot before,
    required BusinessSnapshot after,
    required Set<String> changed,
    required Future<bool> Function() stillCurrent,
    Future<void> Function(Future<void> Function() write)? transaction,
  }) => runExclusiveMutation(
    () => _serialize(() async {
      final kinds = <BusinessEntityKind>{};
      final keys = <String>{};
      for (final key in changed) {
        final kind = _entityKindForKey(key);
        if (kind != null) {
          kinds.add(kind);
        } else {
          _validatePreferenceKey(key);
          keys.add(key);
        }
      }
      final versions = {for (final key in changed) key: _editVersions[key]};
      bool unchanged() => versions.entries.every(
        (entry) => _editVersions[entry.key] == entry.value,
      );
      // Prepare all fallible decoding before the durable commit. Publish
      // synchronously afterward so readers never observe a partial cache.
      final projection = kinds.isEmpty
          ? null
          : await _prepareRuntime(after, kinds);
      // Take the SQLite transaction only after this mutation reaches the
      // front of both queues. The live session's transaction also suppresses
      // its own temporary extension triggers.
      var ok = false;
      Future<void> save() async {
        ok = await _repository.writeSyncChanges(
          before: before,
          after: after,
          kinds: kinds,
          keys: keys,
          stillCurrent: () async =>
              unchanged() && await stillCurrent() && unchanged(),
        );
      }

      if (transaction == null) {
        await save();
      } else {
        await transaction(save);
      }
      if (!ok) return false;
      if (projection != null) _publishRuntime(projection, kinds);
      for (final key in keys) {
        final value = after.preferences[key];
        if (value == null) {
          _values.remove(key);
        } else {
          _values[key] = _copyForStorage(value);
        }
      }
      return true;
    }),
  );
  Map<String, Object> _values = <String, Object>{};
  final _EntityIdentities _syntheticIdentities = {};
  Future<void>? _loadFuture;
  Future<void> _writeTail = Future<void>.value();
  Future<void>? _mutationTail;
  bool _isLoaded = false;
  bool _writesBlockedForRestore = false;
  bool _closed = false;
  Future<void>? _closeFuture;

  bool get isLoaded => _isLoaded;

  Future<void> load() {
    if (_isLoaded) return Future<void>.value();
    final inFlight = _loadFuture;
    if (inFlight != null) return inFlight;

    final future = _loadFromRepository();
    _loadFuture = future;
    return future;
  }

  Future<void> _loadFromRepository() async {
    try {
      final snapshot = await _repository.readSnapshot();
      await _applyRuntimeSnapshot(snapshot);
      _isLoaded = true;
    } finally {
      _loadFuture = null;
    }
  }

  /// Drains accepted writes, runs one live restore, and keeps this process
  /// read-only after a successful commit. Restore callers already require a
  /// cold restart, so late background writes must not overwrite restored data.
  Future<T> runWithRestoreWriteFence<T>(
    Future<T> Function() operation, {
    bool Function()? canResumeOnError,
  }) async {
    if (_writesBlockedForRestore) {
      throw StateError('business_preferences_restore_fence');
    }
    _writesBlockedForRestore = true;
    await _writeTail;
    try {
      return await operation();
    } catch (_) {
      // A receipt may already be durable when publication reports a late IO
      // error. Accept writes again only when the caller proves no cutover is due.
      if (canResumeOnError?.call() ?? true) _writesBlockedForRestore = false;
      rethrow;
    }
  }

  /// Awaits every write accepted so far. Desktop exit hooks flush through this
  /// so the serialized queue reaches SQLite before the process exits.
  Future<void> flushPendingWrites() async {
    await _mutationTail;
    await _writeTail;
  }

  /// Drain accepted mutations before closing the shared database. Late timers
  /// and callbacks may still run while the desktop engine is terminating.
  Future<void> close() => _closeFuture ??= Future<void>.microtask(() async {
    await _mutationTail;
    _closed = true;
    await _writeTail;
    unawaited(_localWrites.close());
  });

  /// Shared by assistant-related stores and assistant duplication. Lock the
  /// whole read-modify-write operation, not just its final SQLite write.
  Future<T> runExclusiveMutation<T>(Future<T> Function() operation) async {
    if (_closeFuture != null) throw StateError('business_preferences_closed');
    final result = (_mutationTail ?? Future<void>.value()).then(
      (_) => operation(),
    );
    final tail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _mutationTail = tail;
    try {
      return await result;
    } finally {
      if (identical(_mutationTail, tail)) _mutationTail = null;
    }
  }

  Object? get(String key) => _copyForRead(_values[key]);

  bool containsKey(String key) => _values.containsKey(key);

  Set<String> getKeys() => Set<String>.unmodifiable(_values.keys);

  bool? getBool(String key) => _values[key] as bool?;

  int? getInt(String key) => _values[key] as int?;

  double? getDouble(String key) => (_values[key] as num?)?.toDouble();

  String? getString(String key) => _values[key] as String?;

  List<String>? getStringList(String key) {
    final value = _values[key];
    if (value == null) return null;
    return List<String>.of((value as List).cast<String>());
  }

  Future<bool> setBool(String key, bool value) => _setValue(key, value);

  Future<bool> setInt(String key, int value) => _setValue(key, value);

  Future<bool> setDouble(String key, double value) => _setValue(key, value);

  Future<bool> setString(String key, String value) => _setValue(key, value);

  Future<bool> setStringList(String key, List<String> value) =>
      _setValue(key, List<String>.unmodifiable(value));

  Future<bool> remove(String key) async {
    _willEdit(key);
    await load();
    return _serialize(() async {
      final existed = _values.containsKey(key);
      final kind = _entityKindForKey(key);
      if (kind != null) {
        final next = Map<String, Object>.from(_values)..remove(key);
        final routed = await _routeUpdate(next, const {});
        await _repository.synchronizeEntities(kind, routed.entities[kind]!);
        await _applyRuntimeSnapshot(routed, only: {kind});
      } else {
        _validatePreferenceKey(key);
        await _repository.removePreference(key);
        _values.remove(key);
      }
      if (existed && _localWrites.hasListener) _localWrites.add({key});
      return true;
    });
  }

  Future<bool> _setValue(String key, Object value) => setMany({key: value});

  /// Publishes the cache only after every write has committed successfully.
  Future<bool> setMany(Map<String, Object> values) async {
    final updates = values.map(
      (key, value) => MapEntry(key, _copyForStorage(value)),
    );
    for (final key in updates.keys) {
      _willEdit(key);
    }
    await load();
    return _serialize(() async {
      final dirty = <String>{};
      final kinds = <BusinessEntityKind>{};
      final preferenceUpdates = <String, Object>{};
      for (final entry in updates.entries) {
        if (_localWrites.hasListener) {
          final old = _values[entry.key];
          final value = entry.value;
          final equal = old is List && value is List
              ? listEquals(old, value)
              : old == value;
          if (!equal) dirty.add(entry.key);
        }
        final kind = _entityKindForKey(entry.key);
        if (kind == null) {
          _validatePreferenceKey(entry.key);
          preferenceUpdates[entry.key] = entry.value;
        } else {
          kinds.add(kind);
        }
      }
      final routed = kinds.isEmpty
          ? null
          : await _routeUpdate({..._values, ...updates}, kinds);
      await _repository.writeBatch(
        entities: {for (final kind in kinds) kind: routed!.entities[kind]!},
        preferences: preferenceUpdates,
      );
      if (routed != null) await _applyRuntimeSnapshot(routed, only: kinds);
      _values.addAll(preferenceUpdates);
      if (dirty.isNotEmpty) {
        _localWrites.add(Set.unmodifiable(dirty));
      }
      return true;
    });
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    if (_closed) {
      return Future<T>.error(StateError('business_preferences_closed'));
    }
    if (_writesBlockedForRestore) {
      return Future<T>.error(StateError('business_preferences_restore_fence'));
    }
    final result = _writeTail.then((_) => operation());
    _writeTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  BusinessEntityKind? _entityKindForKey(String key) {
    if (key == _providersOrderKey) return BusinessEntityKind.provider;
    for (final kind in BusinessEntityKind.values) {
      if (kind.sourceKey == key) return kind;
    }
    return null;
  }

  // Keep SQLite writes serialized here. Only the pure JSON work crosses
  // isolates, and readers see the new cache only after the commit succeeds.
  Future<BusinessSnapshot> _routeUpdate(
    Map<String, Object> next,
    Set<BusinessEntityKind> kinds,
  ) async {
    final request = (next, kinds, _syntheticIdentities);
    final assistants = next[BusinessEntityKind.assistant.sourceKey];
    return assistants is String &&
            assistants.length >= businessJsonWorkerThreshold
        ? compute(_route, request)
        : _route(request);
  }

  static BusinessSnapshot _route(
    (Map<String, Object>, Set<BusinessEntityKind>, _EntityIdentities) request,
  ) {
    final (next, kinds, identities) = request;
    final normalized = BusinessSettingsRouter.normalizeAndRoute(next);
    if (identities.isEmpty) return normalized;
    return BusinessSnapshot(
      entities: {
        ...normalized.entities,
        for (final kind in kinds)
          if (identities.containsKey(kind))
            kind: _restoreSyntheticIdentities(
              identities[kind],
              next[kind.sourceKey]!,
              normalized.entities[kind]!,
            ),
      },
      preferences: normalized.preferences,
    );
  }

  Future<void> _applyRuntimeSnapshot(
    BusinessSnapshot snapshot, {
    Set<BusinessEntityKind>? only,
  }) async {
    final kinds = only ?? BusinessEntityKind.values.toSet();
    _publishRuntime(await _prepareRuntime(snapshot, kinds), only);
  }

  Future<(Map<String, Object>, _EntityIdentities)> _prepareRuntime(
    BusinessSnapshot snapshot,
    Set<BusinessEntityKind> kinds,
  ) async {
    final relevant = kinds.length == BusinessEntityKind.values.length
        ? snapshot
        : BusinessSnapshot(
            entities: {
              for (final kind in kinds) kind: snapshot.entities[kind]!,
            },
            preferences: const {},
          );
    final request = (relevant, kinds);
    final large = needsBusinessJsonWorker(
      relevant.entities.values.expand(
        (rows) => rows.map((row) => row.payload.length),
      ),
    );
    return large
        ? await compute(_projectRuntime, request)
        : _projectRuntime(request);
  }

  void _publishRuntime(
    (Map<String, Object>, _EntityIdentities) projection,
    Set<BusinessEntityKind>? only,
  ) {
    final (values, identities) = projection;
    final kinds = only ?? BusinessEntityKind.values.toSet();
    if (only == null) {
      _values = values;
    } else {
      for (final kind in kinds) {
        _values[kind.sourceKey] = values[kind.sourceKey]!;
        if (kind == BusinessEntityKind.provider) {
          _values[_providersOrderKey] = values[_providersOrderKey]!;
        }
      }
    }
    _syntheticIdentities.removeWhere((kind, _) => kinds.contains(kind));
    _syntheticIdentities.addAll(identities);
  }

  static (Map<String, Object>, _EntityIdentities) _projectRuntime(
    (BusinessSnapshot, Set<BusinessEntityKind>) request,
  ) {
    final (snapshot, kinds) = request;
    final values = BusinessSettingsRouter.exportRuntimeSnapshot(snapshot);
    return (
      values,
      {
        for (final kind in kinds)
          if (_readSyntheticIdentities(kind, snapshot, values[kind.sourceKey])
              case final ids?)
            kind: ids,
      },
    );
  }

  static List<BusinessEntityValue> _restoreSyntheticIdentities(
    Map<String, _SyntheticEntityIdentity>? identities,
    Object value,
    List<BusinessEntityValue> rows,
  ) {
    if (identities == null || identities.isEmpty || value is! String) {
      return rows;
    }
    final decoded = jsonDecode(value);
    if (decoded is! List || decoded.length != rows.length) return rows;
    return <BusinessEntityValue>[
      for (var index = 0; index < rows.length; index++)
        () {
          final item = decoded[index];
          if (item is! Map || !item.containsKey('id')) return rows[index];
          final identity = identities[_identityToken(item['id'])];
          if (identity == null) return rows[index];
          final payload = (jsonDecode(rows[index].payload) as Map).map(
            (key, fieldValue) => MapEntry(key.toString(), fieldValue),
          );
          if (identity.hadPayloadId) {
            payload['id'] = identity.payloadId;
          } else {
            payload.remove('id');
          }
          return rows[index].copyWith(
            id: identity.rowId,
            payload: jsonEncode(payload),
          );
        }(),
    ];
  }

  static Map<String, _SyntheticEntityIdentity>? _readSyntheticIdentities(
    BusinessEntityKind kind,
    BusinessSnapshot snapshot,
    Object? runtimeValue,
  ) {
    if (kind == BusinessEntityKind.provider || runtimeValue is! String) {
      return null;
    }
    final rows = List<BusinessEntityValue>.of(snapshot.entities[kind]!)
      ..sort(_compareRows);
    final runtimeItems = jsonDecode(runtimeValue);
    if (runtimeItems is! List || runtimeItems.length != rows.length) {
      return null;
    }
    final identities = <String, _SyntheticEntityIdentity>{};
    for (var index = 0; index < rows.length; index++) {
      final payload = (jsonDecode(rows[index].payload) as Map).map(
        (key, value) => MapEntry(key.toString(), value),
      );
      final rawId = payload['id'];
      if (rawId != null && rawId.toString().trim().isNotEmpty) continue;
      final runtimeItem = runtimeItems[index];
      if (runtimeItem is! Map || !runtimeItem.containsKey('id')) continue;
      identities[_identityToken(runtimeItem['id'])] = (
        rowId: rows[index].id,
        hadPayloadId: payload.containsKey('id'),
        payloadId: rawId,
      );
    }
    return identities.isEmpty ? null : identities;
  }

  static String _identityToken(Object? value) => jsonEncode(value);

  static int _compareRows(BusinessEntityValue left, BusinessEntityValue right) {
    final byOrder = left.sortOrder.compareTo(right.sortOrder);
    return byOrder != 0 ? byOrder : left.id.compareTo(right.id);
  }

  static void _validatePreferenceKey(String key) {
    final disposition = BusinessKeyRegistry.classify(key);
    if (disposition == BusinessKeyDisposition.localOnly ||
        disposition == BusinessKeyDisposition.discarded) {
      throw ArgumentError.value(key, 'key', 'Not a business preference');
    }
  }

  static Object _copyForStorage(Object value) {
    if (value is List) {
      return List<String>.unmodifiable(value.cast<String>());
    }
    return value;
  }

  static Object? _copyForRead(Object? value) {
    if (value is List) return List<String>.of(value.cast<String>());
    return value;
  }
}
