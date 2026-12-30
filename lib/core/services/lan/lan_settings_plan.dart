import 'dart:convert';

import '../../database/backup_content_filter.dart';
import '../../database/business_data.dart';
import '../../models/backup_scope.dart';
import '../../database/business_settings_router.dart';
import '../../providers/settings_provider.dart'
    show ProviderConfig, SettingsProvider;
import '../backup/backup_settings_validator.dart';
import 'chat_plan.dart';
import 'lan_channel.dart';

const _provider = 'provider_configs_v1';
const _providerOrder = 'providers_order_v1';
const _assistant = 'assistants_v1';
const _skill = 'skills_v1';
const _asr = 'asr_services_v1';
const _selectedAsr = 'asr_selected_service_id_v1';
const _search = 'search_services_v1';
const _selectedSearch = 'search_selected_v1';
const _variables = 'environment_variables_v1';
// Proxy endpoint and credentials live in separate SQLite preferences. Treat
// them as one addressable account for sync, including when only the password changes.
const _proxyHost = 'global_proxy_host_v1';
const _proxyRoute = {
  _proxyHost,
  'global_proxy_type_v1',
  'global_proxy_port_v1',
};
const _proxyKeys = {
  ..._proxyRoute,
  'global_proxy_username_v1',
  'global_proxy_password_v1',
};
const _extraRows = {_asr: 'id', _variables: 'name'};

bool _rowKey(String key) =>
    _kinds.containsKey(key) || _extraRows.containsKey(key);
const _workspace = 'workspaces_v1';
const _mcp = 'mcp_servers_v1';

final _kinds = {
  for (final kind in BusinessEntityKind.values) kind.sourceKey: kind,
};

// These are local grants, not portable account credentials. In particular a
// missing skillIds means "all installed skills", so new rows need an explicit
// empty set. Never let an incoming workspace ID point to a local folder.
const _assistantLocal = <String, Object?>{
  'defaultWorkspaceId': null,
  'defaultWorkspaceSetup': 'suggest',
  'localToolIds': <String>[],
  'skillIds': <String>[],
  'healthDataTypeIds': <String>[],
  'generalSubagentEnabled': false,
  'delegationEnabled': false,
  'delegateAssistantIds': <String>[],
  'mcpServerIds': <String>[],
  'allowConversationMcp': false,
};

const _keyedPreferences = {
  'provider_group_map_v1',
  'provider_group_collapsed_v1',
  'assistant_tag_map_v1',
  'assistant_tag_collapsed_v1',
  'reasoning_choice_by_model_v1',
  'world_books_active_ids_by_assistant_v1',
  'instruction_injections_active_ids_by_assistant_v1',
};

const _modelMaps = {'modelOverrides', 'learnedContextWindows'};
const _memberships = {'models', 'disabledModels'};
const _modelRequestFields = {'headers', 'body', 'keyGroupId'};
const _orderedPreferences = {'pinned_models_v1'};

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  return value is List ? value.map(_canonical).toList() : value;
}

String _digest(Object? value) => lanHash([_canonical(value)]);

List<String> _strings(Object? value) =>
    value == null ? const [] : (value as List).cast<String>();

/// One addressable backup preference, row, or ordered list of row IDs.
/// Neither its path nor its value is persisted in the per-peer history.
final class _Item {
  // Do this with the snapshot decoder, off the UI isolate for large inputs.
  _Item(this.key, this.value, [this.id]) : hash = _digest(value);
  final String key;
  final Object value;
  final String? id;
  bool get isOrder => id == null && _rowKey(key);
  bool get isList => isOrder || _orderedPreferences.contains(key);
  bool get isProvider => key == _provider && id != null;
  bool get isMap =>
      isProvider ||
      key == _proxyHost ||
      key == _assistant && id != null ||
      _keyedPreferences.contains(key);
  List<String> get path => [key, if (id != null) id!];
  late final String address = lanHash(path);
  final String hash;

  _Item withValue(Object next) => _Item(key, next, id);
  LanMap get wire => {'path': path, 'value': value};

  factory _Item.read(LanMap data) {
    final path = _strings(data['path']);
    if (path.isEmpty ||
        path.length > 2 ||
        path.first.isEmpty ||
        path.any((s) => s.length > 4096) ||
        BackupSettingsValidator.shouldIgnore(path.first) ||
        path.first == _providerOrder ||
        _proxyKeys.contains(path.first) && path.first != _proxyHost ||
        path.length == 2 && (!_rowKey(path.first) || path.last.isEmpty)) {
      throw const FormatException();
    }
    final item = _Item(
      path.first,
      data['value'] as Object,
      path.length == 2 ? path.last : null,
    );
    if (item.isList) {
      final ids = _strings(item.value);
      if (ids.toSet().length != ids.length) throw const FormatException();
    } else if (item.id != null || item.isMap) {
      if (item.value is! LanMap) throw const FormatException();
      final row = item.value as LanMap;
      if (item.key == _proxyHost &&
          row.entries.any(
            (e) => !_proxyKeys.contains(e.key) || e.value is! String,
          )) {
        throw const FormatException();
      }
      if (_extraRows.containsKey(item.key) &&
              row[_extraRows[item.key]] != item.id ||
          item.key == _assistant && row.keys.any(_assistantLocal.containsKey) ||
          item.key == _workspace &&
              (row['kind'] == 'linked' ||
                  row.containsKey('shellNeedsApproval') ||
                  row.containsKey('disabledTools') ||
                  row.containsKey('hostPath') ||
                  row.containsKey('lastUsedAt'))) {
        throw const FormatException();
      }
    } else if (item.key == _selectedSearch) {
      if (item.value is! String && item.value is! int) {
        throw const FormatException();
      }
    } else {
      BackupSettingsValidator.validateValue(item.key, item.value);
    }
    return item;
  }

  // The empty string identifies the whole record. Child addresses are
  // hashes so model IDs, preference names and secrets never enter metadata.
  Map<String, String> fingerprints() {
    final result = {'': hash};
    void members(String field, Object? list) {
      for (final member in _strings(list)) {
        result[lanHash([field, member])] = '1';
      }
    }

    if (isList) members('', value);
    if (isMap) {
      final map = value as LanMap;
      for (final entry in map.entries) {
        final field = entry.key;
        result[lanHash([field])] = _digest(entry.value);
        if (isProvider && _memberships.contains(field)) {
          members(field, entry.value);
        } else if (isProvider &&
            _modelMaps.contains(field) &&
            entry.value is Map) {
          for (final part in (entry.value as Map).entries) {
            result[lanHash([field, part.key])] = _digest(part.value);
            if (field == 'modelOverrides' && part.value is Map) {
              for (final setting in (part.value as Map).entries) {
                result[lanHash([field, part.key, setting.key])] = _digest(
                  setting.value,
                );
              }
            }
          }
        }
      }
    }
    return result;
  }
}

typedef _History = Map<String, Map<String, String>>;

/// A session exchanges compact changed addresses first. Unchanged providers,
/// memories and prompts never cross the socket in response to a theme edit.
final class LanSettingsSnapshot {
  LanSettingsSnapshot(this.source, String? saved)
    : portable = BackupSettingsValidator.exportPortable(source) {
    if (saved != null) {
      try {
        final data = jsonDecode(saved) as LanMap;
        final hashes = (data['items'] as LanMap).map(
          (k, v) => MapEntry(k, Map<String, String>.from(v as Map)),
        );
        agreement = data['agreement'] as String?;
        _previous.addAll(hashes);
      } catch (_) {
        // Treat unreadable sync metadata as first contact. The actual
        // contents remain authoritative and cannot be deleted by inference.
        agreement = null;
      }
    }
    _collect();
  }

  final BusinessSnapshot source;
  final BusinessSettingsExport portable;
  String? agreement;
  final _History _previous = {};
  final _items = <String, _Item>{};

  void _add(_Item item) {
    if (_items.containsKey(item.address)) throw const FormatException();
    _items[item.address] = item;
  }

  void _collect() {
    final proxy = {
      for (final key in _proxyKeys)
        if (portable.settings[key] case final value?) key: value,
    };
    if (proxy.isNotEmpty) _add(_Item(_proxyHost, proxy));
    for (final entry in portable.settings.entries) {
      final key = entry.key;
      if (key == _providerOrder || _proxyKeys.contains(key)) continue;
      final raw = entry.value;
      if (key == _provider) {
        _add(_Item(key, portable.settings[_providerOrder]!));
        for (final row in (jsonDecode(raw as String) as LanMap).entries) {
          _add(_Item(key, row.value as LanMap, row.key));
        }
      } else if (_extraRows.containsKey(key)) {
        final records = (jsonDecode(raw as String) as List).cast<LanMap>();
        final ids = <String>[];
        for (final row in records) {
          final id = row[_extraRows[key]] as String;
          ids.add(id);
          _add(_Item(key, row, id));
        }
        _add(_Item(key, ids));
      } else if (key == _selectedSearch && raw is int) {
        // The stored index only has meaning in this device's service order.
        final ids = portable.entityRowIds[_search]!;
        _add(_Item(key, ids.elementAtOrNull(raw) ?? raw));
      } else if (_kinds.containsKey(key)) {
        final ids = portable.entityRowIds[key]!;
        _add(_Item(key, ids));
        final rows = (jsonDecode(raw as String) as List).cast<LanMap>();
        for (var i = 0; i < rows.length; i++) {
          final row = rows[i];
          if (key == _assistant) {
            row.removeWhere((k, v) => _assistantLocal.containsKey(k));
          } else if (key == _workspace) {
            row.remove('shellNeedsApproval');
            row.remove('disabledTools');
          }
          _add(_Item(key, row, ids[i]));
        }
      } else if (_keyedPreferences.contains(key)) {
        final decoded = jsonDecode(raw as String);
        _add(_Item(key, decoded as LanMap));
      } else {
        _add(_Item(key, raw));
      }
    }
  }

  /// A missing baseline on either device forces first-contact rules. A
  /// missing row is then an addition, never evidence of a deletion.
  Map<String, String?> index(bool first) => {
    for (final entry in _items.entries)
      if (first || _previous[entry.key]?[''] != entry.value.hash)
        entry.key: entry.value.hash,
    if (!first)
      for (final key in _previous.keys)
        if (!_items.containsKey(key)) key: null,
  };

  LanMap values(Set<String> addresses, bool first) => {
    for (final address in addresses)
      address: {
        if (_items[address] case final item?) ...item.wire,
        if (!first && _previous.containsKey(address)) 'old': _previous[address],
      },
  };

  String get history => _history(agreement);

  String _history(String? token) => jsonEncode({
    'agreement': token,
    'items': {
      for (final entry in _items.entries)
        entry.key: _previous[entry.key]?[''] == entry.value.hash
            ? _previous[entry.key]!
            : entry.value.fingerprints(),
    },
  });

  Set<String> need(Map<String, String?> offers) => {
    for (final entry in offers.entries)
      if (_items[entry.key]?.hash != entry.value) entry.key,
  };

  Set<String> removedAssistants(Map<String, String?> offers) => {
    for (final entry in offers.entries)
      if (entry.value == null &&
          _items[entry.key]?.key == _assistant &&
          _items[entry.key]?.id != null)
        _items[entry.key]!.id!,
  };

  /// The other side offers only its own edits. An omitted address is never a
  /// deletion. A null hash is a removal from a previously confirmed baseline.
  LanSettingsPlan merge(
    Map<String, String?> offers,
    LanMap incoming,
    bool first, {
    Set<String> protectedOwners = const {},
    String? confirmation,
  }) {
    final requested = need(offers);
    if (incoming.length != requested.length ||
        !requested.containsAll(incoming.keys)) {
      throw const FormatException();
    }
    final next = {..._items};
    final changed = <String>{};
    var received = 0;
    var held = 0;
    final heldCategories = <BackupCategory>{};
    for (final address in requested) {
      final data = incoming[address] as LanMap;
      final local = _items[address];
      final remote = data.containsKey('path') ? _Item.read(data) : null;
      final mine = first ? null : _previous[address];
      final theirs = first
          ? null
          : (data['old'] as Map?)?.cast<String, String>();
      if (remote?.hash != offers[address] ||
          remote != null && remote.address != address ||
          remote == null &&
              (theirs == null ||
                  local == null ||
                  local.isOrder && _kinds.containsKey(local.key))) {
        throw const FormatException();
      }
      if (remote == null &&
          (local?.key == _assistant && protectedOwners.contains(local?.id) ||
              local?.key == _skill ||
              local?.key == _workspace)) {
        // Chat deletion is local. Do not orphan a retained (even archived)
        // conversation when its assistant was deleted on the other device.
        held++;
        // Skills are re-indexed from disk on launch. A peer missing the
        // actual files must never make the origin lose its skill settings.
        // A managed workspace can also still contain local files.
        heldCategories.add(BackupContentFilter.categoryForKey(local!.key));
        continue;
      }
      final merge = _Merge(mine, theirs);
      final result = merge.resolve(local, remote);
      if (merge.held) {
        held++;
        heldCategories.add(
          BackupContentFilter.categoryForKey((local ?? remote)!.key),
        );
      }
      if (local?.hash == result?.hash) continue;
      final item = (local ?? remote)!;
      if (result == null) {
        next.remove(address);
      } else {
        next[address] = result;
      }
      received++;
      changed.add(item.key);
    }
    if (changed.isEmpty) {
      return LanSettingsPlan(
        source,
        changed,
        0,
        held,
        heldCategories,
        _history(confirmation),
      );
    }
    final after = _route(next, changed);
    final projected = LanSettingsSnapshot(after, null);
    projected._previous.addAll(_previous);
    return LanSettingsPlan(
      after,
      changed,
      received,
      held,
      heldCategories,
      projected._history(confirmation),
    );
  }

  BusinessSnapshot _route(Map<String, _Item> next, Set<String> changed) {
    final values = {...portable.settings};
    final ids = {...portable.entityRowIds};
    final rows = <String, Map<String, Object>>{};
    final orders = <String, List<String>>{};
    if (changed.contains(_proxyHost)) changed.addAll(_proxyKeys);
    for (final key in changed) {
      values.remove(key);
    }
    for (final item in next.values) {
      final key = item.key;
      if (!changed.contains(key)) continue;
      if (key == _proxyHost) {
        values.addAll((item.value as Map).cast<String, Object>());
      } else if (item.isOrder) {
        orders[key] = _strings(item.value);
      } else if (item.id != null) {
        (rows[key] ??= {})[item.id!] = item.value;
      } else {
        values[key] = item.isMap ? jsonEncode(item.value) : item.value;
      }
    }
    for (final key in changed.where(_rowKey)) {
      final current = rows[key] ?? const {};
      final ordered = {...?orders[key], ...current.keys};
      if (key == _provider) {
        values[_providerOrder] = ordered.toList();
        values[key] = jsonEncode(current);
        for (final row in current.values) {
          ProviderConfig.fromJson(row as LanMap);
        }
      } else {
        final kept = ordered.where(current.containsKey).toList();
        if (_kinds.containsKey(key)) ids[key] = kept;
        if (kept.isNotEmpty ||
            _kinds.containsKey(key) ||
            next.containsKey(lanHash([key]))) {
          values[key] = jsonEncode([for (final id in kept) current[id]]);
        }
      }
    }
    if (changed.contains(_search) || changed.contains(_selectedSearch)) {
      final selection = next[lanHash([_selectedSearch])]?.value;
      if (selection is String) {
        final position = ids[_search]!.indexOf(selection);
        values[_selectedSearch] = position < 0 ? 0 : position;
        if (values[_selectedSearch] != source.preferences[_selectedSearch]) {
          changed.add(_selectedSearch);
        }
      }
    }
    BackupSettingsValidator.normalizeAndValidate(values);
    final updated = BusinessSettingsRouter.normalizeAndRoute(
      values,
      entityRowIds: ids,
    );
    final entities = {...source.entities};
    final preferences = {...source.preferences};
    for (final key in changed) {
      final kind = _kinds[key];
      if (kind == null) {
        final value = updated.preferences[key];
        if (value == null) {
          preferences.remove(key);
        } else {
          preferences[key] = value;
        }
        continue;
      }
      final local = {for (final row in source.entities[kind]!) row.id: row};
      entities[kind] = [
        for (final row in updated.entities[kind]!)
          _restoreDeviceFields(key, row, local[row.id]),
      ];
      if (key == _workspace) {
        final linked = [
          for (final row in local.values)
            if (jsonDecode(row.payload)['kind'] == 'linked') row,
        ];
        final linkedIds = linked.map((r) => r.id).toSet();
        if (entities[kind]!.any((r) => linkedIds.contains(r.id))) {
          throw const FormatException();
        }
        entities[kind] = [
          ...linked,
          ...entities[kind]!,
        ].indexed.map((e) => e.$2.copyWith(sortOrder: e.$1)).toList();
      }
    }
    if (changed.contains(_asr) || changed.contains(_selectedAsr)) {
      _keepLocalSpeech(preferences, changed);
    }
    return BusinessSnapshot(entities: entities, preferences: preferences);
  }

  void _keepLocalSpeech(Map<String, Object> result, Set<String> changed) {
    List<LanMap> services(Object? raw) =>
        (jsonDecode((raw as String?) ?? '[]') as List).cast<LanMap>();
    final localCloud = services(
      portable.settings[_asr],
    ).map((row) => row['id']).toSet();
    final device = services(
      source.preferences[_asr],
    ).where((row) => !localCloud.contains(row['id'])).toList();
    if (changed.contains(_asr)) {
      final cloud = <String, Object?>{_asr: result[_asr] ?? '[]'};
      BackupSettingsValidator.retainCloudAsrForExport(cloud);
      final incoming = services(cloud[_asr]);
      if (incoming.length != services(result[_asr]).length) {
        throw const FormatException();
      }
      final ids = device.map((r) => r['id']).toSet();
      if (incoming.any((r) => ids.contains(r['id']))) {
        throw const FormatException();
      }
      if (device.isNotEmpty) {
        result[_asr] = jsonEncode([...device, ...incoming]);
      }
    }
    final active = source.preferences[_selectedAsr];
    if (active != null && device.any((row) => row['id'] == active)) {
      result[_selectedAsr] = active;
      changed.remove(_selectedAsr);
    }
  }
}

BusinessEntityValue _restoreDeviceFields(
  String key,
  BusinessEntityValue row,
  BusinessEntityValue? old,
) {
  if (key != _assistant && key != _workspace && key != _mcp) return row;
  final payload = jsonDecode(row.payload) as LanMap;
  final before = old == null ? null : jsonDecode(old.payload) as LanMap;
  if (key == _assistant) {
    for (final entry in _assistantLocal.entries) {
      if (before != null) {
        if (before.containsKey(entry.key)) {
          payload[entry.key] = before[entry.key];
        }
      } else if (entry.value != null) {
        payload[entry.key] = entry.value;
      }
    }
  } else if (key == _workspace) {
    payload['shellNeedsApproval'] = before?['shellNeedsApproval'] ?? true;
    if (before?['disabledTools'] != null) {
      payload['disabledTools'] = before!['disabledTools'];
    }
    if (before?['lastUsedAt'] != null) {
      payload['lastUsedAt'] = before!['lastUsedAt'];
    }
  } else if (payload['transport'] == 'stdio') {
    // A command configuration is portable, a grant to launch it is local.
    payload['enabled'] =
        before?['enabled'] == true &&
        before?['transport'] == 'stdio' &&
        const [
          'command',
          'args',
          'env',
          'workingDirectory',
          'workspaceId',
          'workspaceBinding',
        ].every((k) => _digest(before?[k]) == _digest(payload[k]));
  }
  return row.copyWith(payload: jsonEncode(payload));
}

final class LanSettingsPlan {
  const LanSettingsPlan(
    this.after,
    this.changed,
    this.received,
    this.held,
    this.heldCategories,
    this.history,
  );
  final BusinessSnapshot after;
  final Set<String> changed;
  final int received;
  final int held;
  final Set<BackupCategory> heldCategories;
  final String history;
}

// Keep endpoint-specific credentials together when the two devices have
// different routes. A catalog edit must never move a key to a different host.
const _routeFields = {
  'baseUrl',
  'chatPath',
  'providerType',
  'vertexAI',
  'location',
  'projectId',
  'oauthProvider',
};
const _accountFields = {
  ..._routeFields,
  'apiKey',
  'apiKeys',
  'oauthCredentials',
  'multiKeyEnabled',
  'keyManagement',
  'keyGroups',
  'serviceAccountJson',
  'customHeaders',
  'customBody',
  'balanceApiPath',
  'balanceHeaders',
  'balanceBody',
};
const _providerProxyRoute = {'proxyType', 'proxyHost', 'proxyPort'};
const _providerProxy = {
  ..._providerProxyRoute,
  'proxyEnabled',
  'proxyUsername',
  'proxyPassword',
};

const _unconfiguredFields = {
  'apiKey',
  'customHeaders',
  'customBody',
  'apiKeys',
  'serviceAccountJson',
  'oauthCredentials',
  'keyGroups',
};
bool _empty(Object? v) =>
    v == null || v == '' || v is List && v.isEmpty || v is Map && v.isEmpty;

final class _Merge {
  _Merge(this.mine, this.theirs);
  final Map<String, String>? mine;
  final Map<String, String>? theirs;
  bool held = false;

  _Item? resolve(_Item? local, _Item? remote) {
    if (local == null || remote == null) {
      if (mine?[''] == local?.hash) return remote;
      held = true;
      return local;
    }
    if (local.isList) {
      return local.withValue(_list('', local.value, remote.value));
    }
    if (!local.isMap) {
      if (mine?[''] == local.hash) return remote;
      held = true;
      return local;
    }
    final a = local.value as LanMap;
    final b = remote.value as LanMap;
    final initial = mine == null && theirs == null;
    if (initial &&
        local.isProvider &&
        SettingsProvider.isBuiltInProvider(local.id!)) {
      // A clean install seeds real rows for empty accounts. Keeping its
      // default multi-key switch off would make the imported models unusable.
      // Compare the whole preset so even a single local customization wins.
      final preset = ProviderConfig.defaultsFor(local.id!);
      if (preset.models.isEmpty) {
        final empty = _digest(preset.toJson());
        if (local.hash == empty) return remote;
        if (remote.hash == empty) return local;
      }
    }
    final result = <String, dynamic>{...a};
    final fields = {...a.keys, ...b.keys};
    bool? account(Set<String> route, Set<String> group) {
      if (!route.any((field) => a[field] != b[field])) return null;
      // Change the complete route only when it was edited by one endpoint.
      // Edits to other settings still travel in the same round.
      bool edited(LanMap map, Map<String, String>? old) =>
          old == null ||
          group.any(
            (key) =>
                old[lanHash([key])] !=
                (map.containsKey(key) ? _digest(map[key]) : null),
          );
      final routeChanged =
          theirs != null &&
          route.any(
            (key) =>
                theirs![lanHash([key])] !=
                (b.containsKey(key) ? _digest(b[key]) : null),
          );
      final adopt = !edited(a, mine) && routeChanged;
      if (adopt) {
        result.removeWhere((key, _) => group.contains(key));
        for (final key in group) {
          if (b.containsKey(key)) result[key] = b[key];
        }
      } else if (edited(b, theirs)) {
        held = true;
      }
      fields.removeAll(group);
      return adopt;
    }

    bool? remoteRoute;
    if (local.isProvider) {
      remoteRoute = account(_routeFields, _accountFields);
      account(_providerProxyRoute, _providerProxy);
    } else if (local.key == _proxyHost) {
      account(_proxyRoute, _proxyKeys);
    }
    for (final key in fields) {
      if (local.isProvider &&
          initial &&
          _unconfiguredFields.contains(key) &&
          _empty(a[key]) != _empty(b[key])) {
        // New installations contain preset providers with blank keys and
        // empty header lists. These are not an alternative working account.
        if (_empty(a[key])) result[key] = b[key];
      } else if (local.isProvider && _memberships.contains(key)) {
        result[key] = _list(
          key,
          a[key],
          b[key],
          // A hidden model should stay hidden when copied to a new device.
          // If both already knew the model, enabled is an existing choice too.
          existing: initial && key == 'disabledModels'
              ? _strings(
                  a['models'],
                ).toSet().intersection(_strings(b['models']).toSet())
              : const {},
        );
      } else if (local.isProvider && _modelMaps.contains(key)) {
        final left = (a[key] as LanMap?) ?? const {};
        final right = (b[key] as LanMap?) ?? const {};
        final merged = <String, dynamic>{...left};
        for (final id in {...left.keys, ...right.keys}) {
          final oldModel = left[id];
          final newModel = right[id];
          if (key == 'modelOverrides' &&
              (oldModel is LanMap && newModel is LanMap ||
                  remoteRoute != null &&
                      (oldModel is LanMap || newModel is LanMap))) {
            final oldParams = oldModel is LanMap
                ? oldModel
                : const <String, dynamic>{};
            final newParams = newModel is LanMap
                ? newModel
                : const <String, dynamic>{};
            final params = <String, dynamic>{...oldParams};
            for (final param in {...oldParams.keys, ...newParams.keys}) {
              if (remoteRoute != null && _modelRequestFields.contains(param)) {
                // Model-level headers and custom body fields may carry
                // credentials just like their provider-level counterparts.
                if (remoteRoute) {
                  if (newParams.containsKey(param)) {
                    params[param] = newParams[param];
                  } else {
                    params.remove(param);
                  }
                } else if (_digest(oldParams[param]) !=
                        _digest(newParams[param]) &&
                    theirs?[lanHash([key, id, param])] !=
                        (newParams.containsKey(param)
                            ? _digest(newParams[param])
                            : null)) {
                  held = true;
                }
                continue;
              }
              _choose(params, oldParams, newParams, param, [key, id, param]);
            }
            if (params.isEmpty && (oldModel == null || newModel == null)) {
              merged.remove(id);
            } else {
              merged[id] = params;
            }
          } else {
            _choose(merged, left, right, id, [key, id]);
          }
        }
        if (merged.isEmpty &&
            !b.containsKey(key) &&
            theirs?[lanHash([key])] != null) {
          result.remove(key);
        } else {
          result[key] = merged;
        }
      } else {
        _choose(result, a, b, key, [key]);
      }
    }
    return local.withValue(result);
  }

  void _choose(
    LanMap result,
    LanMap a,
    LanMap b,
    String field,
    List<String> path,
  ) {
    final left = a.containsKey(field) ? _digest(a[field]) : null;
    final right = b.containsKey(field) ? _digest(b[field]) : null;
    if (left == right) return;
    final address = lanHash(path);
    if (right == theirs?[address]) return;
    if (left != mine?[address]) {
      held = true;
      return;
    }
    if (right == null) {
      result.remove(field);
    } else {
      result[field] = b[field];
    }
  }

  List<String> _list(
    String field,
    Object? local,
    Object? remote, {
    Set<String> existing = const {},
  }) {
    final left = _strings(local).toSet();
    final right = _strings(remote).toSet();
    final selected = <String>{};
    for (final id in {...left, ...right}) {
      final a = left.contains(id);
      final b = right.contains(id);
      if (a != b) {
        if (existing.contains(id)) {
          held = true;
          if (a) selected.add(id);
          continue;
        }
        final child = lanHash([field, id]);
        final aChanged = a != (mine?.containsKey(child) ?? false);
        final bChanged = b != (theirs?.containsKey(child) ?? false);
        if (aChanged && bChanged) held = true;
        if (bChanged && !aChanged) {
          if (b) selected.add(id);
          continue;
        }
      }
      if (a) selected.add(id);
    }
    final key = field.isEmpty ? '' : lanHash([field]);
    final useRemoteOrder =
        mine != null &&
        mine![key] == (local == null ? null : _digest(local)) &&
        theirs?[key] != (remote == null ? null : _digest(remote));
    if (!useRemoteOrder) return selected.toList();
    return <String>{...right.where(selected.contains), ...selected}.toList();
  }
}
