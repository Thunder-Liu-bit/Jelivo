import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:uuid/uuid.dart';

import '../../database/backup_content_filter.dart';
import '../../database/business_data.dart';
import '../../models/backup_scope.dart';
import '../../database/business_preferences.dart';
import '../../database/chat_database_repository.dart';
import '../backup/backup_settings_validator.dart';
import 'lan_channel.dart';
import 'lan_settings_plan.dart';

enum LanSettingsIssue {
  unavailable,
  invalid,
  tooLarge,
  changed,
  write,
  refresh,
  receipt,
}

/// Counts and categories only. Never attach a rejected value, field name, or exception to a
/// report: backup settings can contain credentials in any nested field.
final class LanSettingsResult {
  int sent = 0;
  int received = 0;
  int held = 0;
  final transferred = <BackupCategory>{};
  final retained = <BackupCategory>{};
  bool checked = false;
  bool unsupported = false;
  LanSettingsIssue? issue;
  bool get deferred => issue != null;
  bool get retry => issue == LanSettingsIssue.changed;
  bool get changed => sent + received > 0;
  bool get attention => unsupported || deferred || held > 0;
  bool get hasActivity => changed || attention;
}

/// Both incremental modes use the same authenticated transport and the
/// application's live preference cache. No backup archive is written to disk.
final class LanSettingsSync {
  LanSettingsSync(this.preferences, {this.ready, this.onChanged});
  final BusinessPreferences preferences;
  final Future<void> Function()? ready;
  final Future<void> Function(Set<String> keys)? onChanged;
  static const version = 1;
  static const _wait = Duration(minutes: 5);
  final _pendingRefresh = <String>{};

  Stream<void> get localChanges => preferences.localWrites
      .where(
        (keys) => keys.any((k) => !BackupSettingsValidator.shouldIgnore(k)),
      )
      .map((_) {});

  Future<void> _refresh() async {
    if (_pendingRefresh.isEmpty) return;
    await onChanged?.call(Set.unmodifiable(_pendingRefresh));
    _pendingRefresh.clear();
  }

  Future<void> exchange({
    required ChatDatabaseRepository repository,
    required String generation,
    required String peer,
    required LanChannel channel,
    required LanSettingsResult result,
    required bool automatic,
  }) async {
    LanSettingsSnapshot? snapshot;
    String? previous;
    var large = false;
    try {
      if (repository.ownsPreferences(preferences)) {
        await ready?.call();
        previous = await repository.lanSettingsHistory(peer);
        final source = await preferences.snapshotForSync();
        large = _large(source);
        snapshot = large
            ? await compute(_prepare, (source, previous))
            : LanSettingsSnapshot(source, previous);
      }
    } catch (_) {
      // Exchange a negative receipt at a known boundary so a bad setting
      // cannot stop the rest of this chat round.
    }
    // Distinct local histories can legitimately contain different values.
    // Only trust them as a pair if both sides saved the same confirmation.
    final token = channel.serving ? const Uuid().v4() : null;
    final remote = await channel.swap('settingsReady', {
      'ok': snapshot != null,
      'agreement': snapshot?.agreement,
      'refresh': _pendingRefresh.isNotEmpty,
      'large': large,
      if (token != null) 'next': token,
    }, wait: _wait);
    if (snapshot == null || remote['ok'] != true) {
      result.issue = LanSettingsIssue.unavailable;
      return;
    }
    final first =
        snapshot.agreement == null || remote['agreement'] != snapshot.agreement;
    final next = token ?? (remote['next'] as String);
    if (!RegExp(r'^[a-f0-9-]{36}$').hasMatch(next)) {
      throw const FormatException();
    }
    final localIndex = snapshot.index(first);
    final index = await _packet(
      channel,
      result,
      'settingsIndex',
      () => localIndex,
    );
    if (index == null) return;
    if (!first &&
        index.isEmpty &&
        localIndex.isEmpty &&
        _pendingRefresh.isEmpty &&
        remote['refresh'] != true) {
      result.checked = true;
      return;
    }
    final offered = index.cast<String, String?>();
    final requested = await _packet(
      channel,
      result,
      'settingsNeed',
      () => {for (final id in snapshot!.need(offered)) id: true},
    );
    if (requested == null) return;
    final incoming = await _packet(channel, result, 'settingsValues', () {
      if (requested.keys.any((key) => !localIndex.containsKey(key))) {
        throw const FormatException();
      }
      return snapshot!.values(requested.keys.toSet(), first);
    }, worker: large && requested.isNotEmpty);
    if (incoming == null) return;
    LanSettingsPlan? plan;
    final removed = snapshot.removedAssistants(offered);
    late final Set<String> protected;
    try {
      protected = await repository.retainedLanOwners(removed);
      final args = (snapshot, offered, incoming, first, protected, next);
      plan = large || remote['large'] == true
          ? await compute(_merge, args)
          : _merge(args);
    } catch (_) {
      // Validation failed. Do not partially apply the other side's settings.
    }
    final accepted = await channel.swap('settingsPlan', {
      'ok': plan != null,
    }, wait: _wait);
    if (plan == null || accepted['ok'] != true) {
      result.issue = LanSettingsIssue.invalid;
      return;
    }
    channel.check();
    bool applied = false;
    bool stale = false;
    try {
      if (plan.changed.isNotEmpty) {
        final ok = await preferences.applySync(
          before: snapshot.source,
          after: plan.after,
          changed: plan.changed,
          transaction: automatic ? repository.lanSettingsTransaction : null,
          stillCurrent: () async {
            channel.check();
            if (removed.isNotEmpty &&
                (await repository.retainedLanOwners(
                  removed.difference(protected),
                )).isNotEmpty) {
              return false;
            }
            return repository.hasLanGeneration(generation);
          },
        );
        stale = !ok;
        if (ok) {
          result.received = plan.received;
          result.transferred.addAll(
            plan.changed.map(BackupContentFilter.categoryForKey),
          );
          _pendingRefresh.addAll(plan.changed);
        }
      }
      if (!stale) await _refresh();
      applied = !stale && await repository.hasLanGeneration(generation);
    } catch (_) {
      // A failed refresh is retried from durable state in the next round.
    }
    result.held = plan.held;
    result.retained.addAll(plan.heldCategories);
    final ack = await channel.swap('settingsApplied', {
      'ok': applied,
      'stale': stale,
      'refresh': _pendingRefresh.isNotEmpty,
      'received': result.received,
      'held': result.held,
      'categories': [for (final kind in result.transferred) kind.name],
      'retained': [for (final kind in result.retained) kind.name],
    }, wait: _wait);
    final count = ack['received'] as int;
    if (count < 0 || count > requested.length) throw const FormatException();
    result.sent = count;
    final held = ack['held'] as int;
    if (held < 0 || held > requested.length) throw const FormatException();
    result.held = max(result.held, held);
    for (final category in BackupCategory.values) {
      if ((ack['categories'] as List).contains(category.name)) {
        result.transferred.add(category);
      }
      if ((ack['retained'] as List).contains(category.name)) {
        result.retained.add(category);
      }
    }
    if (!applied || ack['ok'] != true) {
      result.issue = stale || ack['stale'] == true
          ? LanSettingsIssue.changed
          : _pendingRefresh.isNotEmpty || ack['refresh'] == true
          ? LanSettingsIssue.refresh
          : LanSettingsIssue.write;
      return;
    }
    var saved = false;
    try {
      if (previous != plan.history) {
        await repository.rememberLanSettings(generation, peer, plan.history);
      }
      saved = true;
    } catch (_) {}
    final done = await channel.swap('settingsSaved', {
      'ok': saved,
    }, wait: _wait);
    if (!saved || done['ok'] != true) result.issue = LanSettingsIssue.receipt;
    result.checked = !result.deferred;
  }

  static bool _large(BusinessSnapshot source) => needsBusinessJsonWorker([
    for (final list in source.entities.values)
      for (final row in list) row.payload.length,
    for (final value in source.preferences.values)
      if (value is String) value.length,
  ]);

  static LanSettingsSnapshot _prepare((BusinessSnapshot, String?) args) =>
      LanSettingsSnapshot(args.$1, args.$2);

  static LanSettingsPlan _merge(
    (
      LanSettingsSnapshot,
      Map<String, String?>,
      LanMap,
      bool,
      Set<String>,
      String,
    )
    args,
  ) => args.$1.merge(
    args.$2,
    args.$3,
    args.$4,
    protectedOwners: args.$5,
    confirmation: args.$6,
  );

  // Avoid the single-frame limit for large profiles and memory collections,
  // while bounding the in-memory cost independently of the chat file quota.
  static const _maxPacket = 64 * 1024 * 1024;
  static Future<LanMap?> _packet(
    LanChannel channel,
    LanSettingsResult result,
    String kind,
    LanMap Function() build, {
    bool worker = false,
  }) async {
    Uint8List? bytes;
    var tooLarge = false;
    try {
      final encoded = worker
          ? await compute(_encode, build())
          : _encode(build());
      tooLarge = encoded.length > _maxPacket;
      if (!tooLarge) bytes = encoded;
    } catch (_) {}
    final other = await channel.swap(kind, {
      'size': bytes?.length ?? 0,
      if (tooLarge) 'oversize': true,
    }, wait: _wait);
    final size = other['size'] as int;
    if (size < 0 || size > _maxPacket) throw const FormatException();
    if (bytes == null || size == 0) {
      result.issue = tooLarge || other['oversize'] == true
          ? LanSettingsIssue.tooLarge
          : LanSettingsIssue.invalid;
      return null;
    }
    Future<void> send() async {
      for (var i = 0; i < bytes!.length; i += LanChannel.maxFrame) {
        await channel.bytes(
          Uint8List.sublistView(
            bytes,
            i,
            min(i + LanChannel.maxFrame, bytes.length),
          ),
        );
      }
    }

    if (channel.serving) await send();
    final data = BytesBuilder(copy: false);
    while (data.length < size) {
      data.add(
        await channel.receive(
          limit: min(LanChannel.maxFrame, size - data.length),
        ),
      );
    }
    if (!channel.serving) await send();
    final bytesIn = data.takeBytes();
    return size >= businessJsonWorkerThreshold
        ? await compute(_decode, bytesIn)
        : _decode(bytesIn);
  }

  static Uint8List _encode(LanMap source) => utf8.encode(jsonEncode(source));
  static LanMap _decode(Uint8List source) =>
      jsonDecode(utf8.decode(source)) as LanMap;
}
