import 'dart:async';
import 'dart:io';

import '../../database/chat_database_repository.dart';
import '../../providers/assistant_provider.dart';
import '../backup/backup_activity.dart';
import 'chat_plan.dart';
import 'lan_channel.dart';
import 'lan_chat_sync.dart';
import 'lan_settings.dart';

/// Persist this record only in the platform credential vault. Data generations
/// are independent of the transport credential and must also match on resume.
final class AutoPair {
  const AutoPair(this.link, this.local, this.peer, this.files);
  final LanLink link;
  final String local;
  final String peer;
  final bool files;

  LanMap toStorage() => {
    'link': link.toStorage(),
    'local': local,
    'peer': peer,
    'files': files,
  };

  factory AutoPair.fromStorage(LanMap data) => AutoPair(
    LanLink.fromStorage(data['link'] as LanMap),
    data['local'] as String,
    data['peer'] as String,
    data['files'] as bool,
  );
}

final class LanDatabaseChanged implements Exception {
  const LanDatabaseChanged();
}

/// A live pair multiplexes ordered rounds on one TLS connection. Both sides
/// can wake the other; no unsolicited control frames interleave with pages.
final class AutoLanSession {
  AutoLanSession({
    required this.repository,
    required this.root,
    required this.cache,
    required this.onPaired,
    required this.onReady,
    required this.onRound,
    this.onInterrupted,
    required this.onChanged,
    this.assistants,
    this.settings,
    required this.onBusy,
    this.tryBegin = BackupActivity.tryBeginLanSync,
    this.release = BackupActivity.endLanSync,
    this.debounce = const Duration(milliseconds: 850),
    this.heartbeat = const Duration(seconds: 25),
    this.reconcileInterval = const Duration(minutes: 30),
    this.progress,
  });

  final ChatDatabaseRepository repository;
  final Directory root;
  final Directory cache;
  final Future<void> Function(AutoPair pair) onPaired;
  final FutureOr<void> Function() onReady;
  final void Function(ChatSyncResult result) onRound;
  final void Function(LanRoundReport report)? onInterrupted;
  LanChatSync? _active;
  int get transferredBytes => _active?.transferredBytes ?? 0;
  Duration get elapsed => _active?.result.report.elapsed ?? Duration.zero;
  final Future<void> Function(Set<String>) onChanged;
  final AssistantProvider? assistants;
  final LanSettingsSync? settings;
  bool _canSyncSettings = false;
  bool _settingsDirty = false;
  final void Function() onBusy;
  final ChatSyncProgress? progress;
  final bool Function() tryBegin;
  final void Function() release;
  final Duration debounce;
  final Duration heartbeat;
  final Duration reconcileInterval;
  final _channel = LanChannel();
  final _sinceFull = Stopwatch();
  Completer<void> _wake = Completer<void>();
  Timer? _delay;
  bool _full = true;
  bool _closed = false;
  LanRecovery? _restore;

  void _signal() {
    if (!_wake.isCompleted) _wake.complete();
  }

  void syncNow({LanRecovery? restore}) {
    _restore = restore;
    _full = true;
    _signal();
  }

  void close() {
    _closed = true;
    _delay?.cancel();
    _signal();
    _channel.close();
  }

  Future<void> run({
    InternetAddress? host,
    ChatInvite? join,
    AutoPair? resume,
    required bool files,
    required void Function(String) onInvite,
  }) async {
    late AutoPair pair;
    await _channel.run(
      host: host,
      join: join,
      reconnect: resume?.link,
      onInvite: onInvite,
      onLinked: (link) async {
        final generation = resume?.local ?? await repository.lanGeneration();
        if (!await repository.hasLanGeneration(generation)) {
          throw const LanDatabaseChanged();
        }
        final hello = await _channel.swap('identity', {
          'version': LanChatSync.protocolVersion,
          if (settings != null) 'settings': LanSettingsSync.version,
          'id': generation,
          'files': resume?.files ?? files,
          'resume': resume != null,
        });
        _canSyncSettings =
            settings != null && hello['settings'] == LanSettingsSync.version;
        final peer = hello['id'] as String;
        if (hello['version'] != LanChatSync.protocolVersion ||
            hello['resume'] != (resume != null) ||
            !RegExp(r'^[a-f0-9-]{36}$').hasMatch(peer) ||
            peer == generation) {
          throw const FormatException();
        }
        if (resume != null && peer != resume.peer) {
          throw const LanDatabaseChanged();
        }
        if (resume != null && hello['files'] != resume.files) {
          throw const FormatException();
        }
        pair =
            resume ??
            AutoPair(link, generation, peer, files && hello['files'] == true);
        _channel.check();
        if (resume == null) await onPaired(pair);
        _channel.check();
        await _channel.swap('linked', const {});
      },
      exchange: () async {
        _channel.check();
        await repository.trackLanChanges(true);
        StreamSubscription<void>? commits;
        StreamSubscription<void>? prefs;
        void schedule() {
          // A fixed window also handles a continuous stream of short writes.
          if (_closed || _delay?.isActive == true) return;
          _delay = Timer(debounce, _signal);
        }

        try {
          _channel.check();
          commits = repository.lanCommits.listen(
            (_) => schedule(),
            onError: (Object _) => close(),
          );
          if (_canSyncSettings) {
            prefs = settings!.localChanges.listen((_) {
              _settingsDirty = true;
              schedule();
            }, onError: (Object _) => close());
          }
          await onReady();
          while (!_closed) {
            await _pulse(pair);
          }
        } finally {
          _delay?.cancel();
          await prefs?.cancel();
          await commits?.cancel();
          await repository.trackLanChanges(false);
        }
      },
    );
  }

  Future<void> _waitForWork() async {
    // Only the idle state reads a pulse. Whichever side has work sends first.
    final incoming = _channel.read(
      'pulse',
      wait: heartbeat + const Duration(seconds: 25),
    );
    final timer = Timer(heartbeat, _signal);
    try {
      await Future.any<void>([incoming.then<void>((_) {}), _wake.future]);
      _channel.check();
      _wake = Completer<void>();
      await _channel.send('pulse');
      await incoming;
    } finally {
      timer.cancel();
    }
  }

  Future<void> _pulse(AutoPair pair) async {
    if (_sinceFull.isRunning) await _waitForWork();
    _channel.check();
    final valid = await repository.hasLanGeneration(pair.local);
    final changes = valid ? await repository.takeLanChanges() : <String>{};
    final extensions = changes.remove(LanChatRepository.settingsChanged);
    if (changes.isNotEmpty && changes.length <= 200 && !_full) {
      changes.removeAll(await repository.lanBusyChats(changes));
    }
    final full =
        _full ||
        changes.length > 200 ||
        _sinceFull.elapsed >= reconcileInterval;
    _full = false;
    final localSettings = _settingsDirty || extensions;
    _settingsDirty = false;
    final other = await _channel.swap('pending', {
      'valid': valid,
      'full': full,
      if (_canSyncSettings) 'settings': localSettings,
      'ids': full ? const <String>[] : changes.toList(),
    });
    if (!valid || other['valid'] != true) {
      throw const LanDatabaseChanged();
    }
    final ids = (other['ids'] as List).cast<String>();
    if (ids.length > 200 || ids.any((id) => !validLanId(id))) {
      throw const FormatException();
    }
    changes.addAll(ids);
    final reconcile = full || other['full'] == true;
    final syncSettings =
        reconcile ||
        _canSyncSettings && (localSettings || other['settings'] == true);
    if (!syncSettings && changes.isEmpty) return;

    final acquired = tryBegin();
    try {
      final remote = await _channel.swap('available', {'ok': acquired});
      if (!acquired || remote['ok'] != true) {
        onBusy();
        _full = true;
        _sinceFull.start();
        _delay?.cancel();
        _wake = Completer<void>();
        _delay = Timer(const Duration(seconds: 3), _signal);
        return;
      }
      _channel.check();
      final request = reconcile ? _restore : null;
      if (request != null) _restore = null;
      // A tap can be queued while a previous round is still confirming.
      // If that round withdrew the offer (e.g. the peer archived the chat),
      // the old approval must not restore it when it becomes visible again.
      final round = LanChatSync(
        restore: request != null && _recoverable[request.id] == request
            ? request
            : null,
        repository: repository,
        root: root,
        cache: cache,
        includeFiles: pair.files,
        channel: _channel,
        expectedGeneration: pair.local,
        expectedPeer: pair.peer,
        scope: reconcile ? null : changes,
        progress: progress,
        onChanged: onChanged,
        assistants: assistants,
        settings: syncSettings ? settings : null,
      );
      _active = round;
      final ChatSyncResult result;
      try {
        result = await round.runConnected();
      } catch (_) {
        onInterrupted?.call(round.result.report);
        rethrow;
      } finally {
        _active = null;
      }
      if (reconcile) {
        _recoverable.clear();
        _conflicts.clear();
        _partial.clear();
      } else {
        _recoverable.removeWhere((id, _) => changes.contains(id));
        _conflicts.removeWhere((id, _) => changes.contains(id));
        _partial.removeWhere((id, _) => changes.contains(id));
      }
      _recoverable.addAll(result.recoverable);
      _conflicts.addAll(result.conflicts);
      _partial.addAll(result.partial);
      result.partial.addAll(_partial);
      result.recoverable.addAll(_recoverable);
      result.conflicts.addAll(_conflicts);
      if (reconcile) {
        _sinceFull
          ..reset()
          ..start();
      }
      if (result.report.settings.retry) {
        _settingsDirty = true;
        if (_delay?.isActive != true) _delay = Timer(debounce, _signal);
      }
      onRound(result);
    } finally {
      if (acquired) release();
    }
  }

  final _recoverable = <String, LanRecovery>{};
  final _conflicts = <String, String>{};
  final _partial = <String, String>{};
}
