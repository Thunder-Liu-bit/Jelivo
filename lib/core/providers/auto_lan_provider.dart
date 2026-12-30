import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../../utils/app_directories.dart';
import '../database/chat_database_repository.dart';
import '../services/backup/backup_activity.dart';
import '../services/chat/chat_service.dart';
import '../services/lan/auto_lan_session.dart';
import '../services/lan/lan_channel.dart';
import '../services/lan/lan_chat_sync.dart';
import '../services/lan/lan_settings.dart';
import 'assistant_provider.dart';

enum AutoLanState {
  loading,
  unpaired,
  pairing,
  connecting,
  online,
  syncing,
  busy,
  offline,
  paused,
  onceFailed,
  failed,
  storageError,
  reset,
}

/// A single record, stored separately from app preferences and portable backups.
class AutoLanVault {
  const AutoLanVault();
  static const _key = 'jelivo.lan.foreground.v1';
  static const _store = FlutterSecureStorage();

  Future<String?> read() => _store.read(key: _key);
  Future<void> save(String? value) => value == null
      ? _store.delete(key: _key)
      : _store.write(key: _key, value: value);
}

/// Owns the socket independently of the settings dialog. No listening socket
/// or outgoing connection is opened until both peers opt in to automatic sync.
final class AutoLanProvider extends ChangeNotifier with WidgetsBindingObserver {
  AutoLanProvider(
    this._chat, {
    this.assistants,
    this.settings,
    this.vault = const AutoLanVault(),
    bool Function()? busy,
    this.contentRoot,
    this.cacheRoot,
  }) : _otherBusy = busy;

  final ChatService _chat;
  final AssistantProvider? assistants;
  final LanSettingsSync? settings;
  final AutoLanVault vault;
  final bool Function()? _otherBusy;
  final Directory? contentRoot;
  final Directory? cacheRoot;
  AutoPair? _pair;
  AutoLanSession? _session;
  Future<void>? _running;
  Timer? _retry;
  int _attempt = 0;
  int _revision = 0;
  bool _enabled = false;
  bool _foreground = true;
  bool _disposed = false;
  bool _editing = false;
  AutoLanState _state = AutoLanState.loading;
  String? _invite;
  final _history = LanReportHistory();
  List<LanRoundReport> get recentRounds => _history.rounds;
  LanRoundReport? get lastReport => _history.latest;
  int get transferredBytes => _session?.transferredBytes ?? 0;
  Duration get elapsed => _session?.elapsed ?? Duration.zero;

  void _clearReports() {
    _history.clear();
    _last = null;
    _lastTime = null;
  }

  ChatSyncResult? _last;
  DateTime? _lastTime;
  ChatSyncPhase _phase = ChatSyncPhase.scanning;
  int _done = 0;
  int _total = 0;

  AutoLanState get state => _state;
  String? get invite => _invite;
  bool get paired => _pair != null;
  bool get enabled => _enabled;
  bool get includeFiles => _pair?.files ?? false;
  bool get editing => _editing;
  bool get runningOnce =>
      paired &&
      !_enabled &&
      switch (_state) {
        AutoLanState.connecting ||
        AutoLanState.online ||
        AutoLanState.busy ||
        AutoLanState.syncing => true,
        _ => false,
      };
  ChatSyncResult? get last => _last;
  DateTime? get lastTime => _lastTime;
  ChatSyncPhase get phase => _phase;
  int get done => _done;
  int get total => _total;

  void _show(AutoLanState state) {
    if (_disposed) return;
    _state = state;
    notifyListeners();
  }

  Future<void> initialize() async {
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground =
        lifecycle == null ||
        lifecycle == AppLifecycleState.resumed ||
        lifecycle == AppLifecycleState.inactive;
    try {
      final value = await vault.read();
      if (_disposed) return;
      if (value == null) {
        _show(AutoLanState.unpaired);
        return;
      }
      final data = jsonDecode(value) as LanMap;
      _pair = AutoPair.fromStorage(data);
      // Keep the saved pairing across upgrades. Older versions only shared
      // chats and selected assistant profiles. Let the user see the expanded
      // scope before automatically sharing provider and backup credentials.
      _enabled =
          data['enabled'] == true &&
          data['protocol'] == LanChatSync.protocolVersion &&
          (settings == null || data['settings'] == LanSettingsSync.version);
      if (_enabled && _foreground) {
        _connect();
      } else {
        _show(AutoLanState.paused);
      }
    } catch (_) {
      _show(AutoLanState.storageError);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Windows reports inactive while another window has keyboard focus.
    if (state == AppLifecycleState.inactive) return;
    final active = state == AppLifecycleState.resumed;
    if (_foreground == active || _disposed) return;
    _foreground = active;
    if (_editing || _state == AutoLanState.loading) return;
    if (!active) {
      _stop();
      if (_enabled || runningOnce || _state == AutoLanState.pairing) {
        _show(paired ? AutoLanState.paused : AutoLanState.unpaired);
      }
    } else if (_enabled && paired) {
      _connect();
    }
  }

  Future<void> _persist(AutoPair pair, bool enabled) => vault.save(
    jsonEncode({
      ...pair.toStorage(),
      'enabled': enabled,
      'protocol': LanChatSync.protocolVersion,
      if (settings != null) 'settings': LanSettingsSync.version,
    }),
  );

  void pair({InternetAddress? host, String? code, required bool files}) {
    if (_disposed ||
        _editing ||
        paired ||
        !_foreground ||
        (_state != AutoLanState.unpaired && _state != AutoLanState.failed)) {
      return;
    }
    try {
      final join = host == null
          ? ChatInvite.parse(code ?? '', automatic: true)
          : null;
      _connect(host: host, join: join, files: files);
    } on FormatException {
      _show(AutoLanState.failed);
    }
  }

  void cancelPairing() {
    if (paired || _editing || _state != AutoLanState.pairing) return;
    _stop();
    _show(AutoLanState.unpaired);
  }

  void restoreChat(LanRecovery item) {
    if (_state != AutoLanState.online ||
        !_enabled ||
        !_foreground ||
        _last?.recoverable[item.id] != item) {
      return;
    }
    _session?.syncNow(restore: item);
  }

  void syncNow() {
    if (!paired || !_foreground || _editing || runningOnce) return;
    if (_state == AutoLanState.offline ||
        _state == AutoLanState.paused ||
        _state == AutoLanState.onceFailed) {
      _connect();
    } else if (_enabled) {
      _session?.syncNow();
    }
  }

  void cancelOnce() {
    if (!runningOnce) return;
    _stop();
    _show(AutoLanState.paused);
  }

  void _stop() {
    _revision++;
    _retry?.cancel();
    _session?.close();
    _session = null;
    _invite = null;
  }

  Future<void> setEnabled(bool enabled) => _change(enabled);
  Future<void> forget() => _change(null);

  Future<void> _change(bool? enabled) async {
    if (_disposed || _editing || _state == AutoLanState.loading) return;
    final pair = _pair;
    if (pair == null && enabled != null) return;
    _editing = true;
    _stop();
    _enabled = false;
    _show(AutoLanState.paused);
    try {
      await _running;
      if (enabled == null) {
        await vault.save(null);
        _pair = null;
        _clearReports();
      } else {
        await _persist(pair!, enabled);
        _enabled = enabled;
      }
    } catch (_) {
      _editing = false;
      _show(AutoLanState.storageError);
      return;
    }
    _editing = false;
    if (_enabled && _foreground) {
      _connect();
    } else {
      _show(paired ? AutoLanState.paused : AutoLanState.unpaired);
    }
  }

  void _connect({InternetAddress? host, ChatInvite? join, bool files = false}) {
    if (_disposed || !_foreground) return;
    _stop();
    final revision = _revision;
    final previous = _running;
    _show(paired ? AutoLanState.connecting : AutoLanState.pairing);
    _running = _execute(revision, previous, host, join, files);
  }

  Future<void> _execute(
    int revision,
    Future<void>? previous,
    InternetAddress? host,
    ChatInvite? join,
    bool files,
  ) async {
    bool current() => !_disposed && revision == _revision;
    await previous;
    if (!current()) return;
    AutoPair? pending;
    try {
      if (!_chat.initialized) await _chat.init();
      final repo = _chat.chatRepositoryOrNull!;
      final pair = _pair;
      if (pair != null && !await repo.hasLanGeneration(pair.local)) {
        throw const LanDatabaseChanged();
      }
      final root = contentRoot ?? await AppDirectories.getContentDirectory();
      final cache = cacheRoot ?? await getTemporaryDirectory();
      if (!current()) return;
      final session = _session = AutoLanSession(
        settings: settings,
        repository: repo,
        root: root,
        cache: cache,
        tryBegin: () =>
            _otherBusy?.call() != true && BackupActivity.tryBeginLanSync(),
        onPaired: (linked) async {
          if (!current()) throw StateError('Cancelled');
          _invite = null;
          _show(AutoLanState.pairing);
          try {
            // A crash while the other peer is still saving must never leave
            // an automatically enabled, unconfirmed invitation on disk.
            await _persist(linked, false);
            pending = linked;
          } catch (_) {
            if (current()) {
              _stop();
              _show(AutoLanState.storageError);
            }
            rethrow;
          }
        },
        onReady: () async {
          if (!current()) return;
          if (pending != null) {
            try {
              await _persist(pending!, true);
            } catch (_) {
              if (current()) {
                _stop();
                _show(AutoLanState.storageError);
              }
              rethrow;
            }
            if (!current()) return;
            _clearReports();
            _pair = pending;
            pending = null;
            _enabled = true;
          }
          _show(AutoLanState.online);
        },
        onBusy: () {
          if (current()) _show(AutoLanState.busy);
        },
        progress: (phase, done, total) {
          if (!current()) return;
          if (_state == AutoLanState.syncing &&
              _phase == phase &&
              _done == done &&
              _total == total) {
            return;
          }
          _phase = phase;
          _done = done;
          _total = total;
          _show(AutoLanState.syncing);
        },
        onInterrupted: (report) {
          // Pausing or hiding stops the session before its last database
          // transaction has finished. Keep its receipt for this pair only.
          if (_disposed || _pair == null || (pair != null && pair != _pair)) {
            return;
          }
          _history.add(report);
          notifyListeners();
        },
        onRound: (report) {
          if (!current()) return;
          _history.add(report.report);
          _attempt = 0;
          _lastTime = DateTime.now();
          _last = report;
          if (_enabled) {
            _show(AutoLanState.online);
          } else {
            // Explicit one-shot sync never changes the persisted pause flag.
            _stop();
            _show(AutoLanState.paused);
          }
        },
        assistants: assistants,
        onChanged: _chat.refreshLanChats,
      );
      await session.run(
        host: host,
        join: join,
        resume: pair,
        files: files,
        onInvite: (value) {
          if (!current()) return;
          _invite = value;
          _show(AutoLanState.pairing);
        },
      );
    } on LanDatabaseChanged {
      if (!current()) return;
      _enabled = false;
      _clearReports();
      _show(AutoLanState.reset);
      return;
    } catch (_) {
      // Socket and storage errors may contain paths and credentials.
    } finally {
      // Don't leave an unconfirmed peer enabled if either device cancelled
      // or failed to save. A subsequent connection awaits this cleanup.
      if (pending != null) {
        try {
          await vault.save(null);
        } catch (_) {
          if (current()) {
            _stop();
            _show(AutoLanState.storageError);
          }
        }
      }
      if (current()) {
        _session?.close();
        _session = null;
        _invite = null;
      }
    }
    if (!current()) return;
    if (!paired || !_enabled) {
      _show(paired ? AutoLanState.onceFailed : AutoLanState.failed);
      return;
    }
    _show(AutoLanState.offline);
    final seconds = 1 << _attempt.clamp(0, 5);
    _attempt++;
    _retry = Timer(
      Duration(milliseconds: seconds * 1000 + Random().nextInt(500)),
      () {
        if (current() && _foreground && _enabled) _connect();
      },
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _clearReports();
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }
}
