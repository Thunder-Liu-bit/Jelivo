import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:Kelivo/core/database/backup_portability.dart';
import 'package:Kelivo/core/database/business_preferences.dart';
import 'package:Kelivo/core/database/business_repository.dart';
import 'package:Kelivo/core/providers/auto_lan_provider.dart';
import 'package:Kelivo/core/services/backup/backup_activity.dart';
import 'package:Kelivo/core/services/chat/chat_service.dart';
import 'package:Kelivo/core/database/app_database.dart';
import 'package:Kelivo/core/database/chat_database_repository.dart';
import 'package:Kelivo/core/models/chat_message.dart';
import 'package:Kelivo/core/models/conversation.dart';
import 'package:Kelivo/core/models/context_operation.dart';
import 'package:Kelivo/core/models/message_part.dart';
import 'package:Kelivo/core/services/backup/lan_sync.dart';
import 'package:Kelivo/core/services/lan/auto_lan_session.dart';
import 'package:Kelivo/core/services/lan/lan_channel.dart';
import 'package:Kelivo/core/services/lan/lan_chat_sync.dart';
import 'package:Kelivo/core/services/lan/lan_settings.dart';
import 'support/claude_test_api.dart' show FakePathProviderPlatform;

class _TestVault extends AutoLanVault {
  String? value;
  bool inaccessible = false;

  @override
  Future<String?> read() async {
    if (inaccessible) throw StateError('Unavailable');
    return value;
  }

  @override
  Future<void> save(String? data) async {
    if (inaccessible) throw StateError('Unavailable');
    value = data;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late List<Directory> roots;
  late List<AppDatabase> storage;
  late List<ChatDatabaseRepository> db;
  final stamp = DateTime.utc(2026, 1, 1);
  Future<void> seed(int side, String id) => db[side].putConversation(
    Conversation(id: id, title: id, createdAt: stamp, updatedAt: stamp),
  );
  Future<void> append(int side, String id) => db[side].putMessage(
    ChatMessage(
      id: id,
      role: 'user',
      conversationId: 'chat',
      timestamp: stamp,
      content: id,
    ),
  );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('kelivo_lan_live_');
    roots = [
      for (final name in ['host', 'client'])
        await Directory('${temp.path}/$name').create(),
    ];
    storage = [
      for (final root in roots)
        AppDatabase.open(file: File('${root.path}/kelivo.db')),
    ];
    db = [for (final s in storage) ChatDatabaseRepository(s)];
    for (final r in db) {
      await r.ensureReady();
    }
  });
  tearDown(() async {
    for (final r in db) {
      await r.close();
    }
    await temp.delete(recursive: true);
  });

  test('only committed changes enter the active connection queue', () async {
    final repo = db.first;
    await repo.trackLanChanges(true);
    await expectLater(
      storage.first.transaction(() async {
        await seed(0, 'chat');
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect(await repo.takeLanChanges(), isEmpty);
    await seed(0, 'chat');
    await append(0, 'a');
    await append(0, 'b');
    expect(await repo.takeLanChanges(), {'chat'});
    expect(await repo.takeLanChanges(), isEmpty);
    await repo.deleteConversation('chat');
    expect(await repo.takeLanChanges(), {'chat'});
    await repo.trackLanChanges(false);
    await seed(0, 'next');
    await repo.trackLanChanges(true);
    expect(await repo.takeLanChanges(), isEmpty);
    await repo.trackLanChanges(false);
  });

  test('unavailable or malformed vault requires explicit recovery', () async {
    final vault = _TestVault()..inaccessible = true;
    for (final inaccessible in [true, false]) {
      vault.inaccessible = inaccessible;
      vault.value = '{}';
      final provider = AutoLanProvider(
        ChatService(existingRepository: db.first, safeLaunch: true),
        vault: vault,
      );
      addTearDown(provider.dispose);
      await provider.initialize();
      expect(provider.state, AutoLanState.storageError);
      provider.pair(code: 'invalid', files: false);
      expect(provider.state, AutoLanState.storageError);
      if (inaccessible) {
        await provider.forget();
        expect(provider.state, AutoLanState.storageError);
        vault.inaccessible = false;
      }
      await provider.forget();
      expect(provider.state, AutoLanState.unpaired);
      expect(vault.value, isNull);
    }
  });

  test(
    'failure to store either credential prevents both sides from starting',
    () async {
      final addresses = (await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )).expand((n) => n.addresses).where(isLanAddress);
      if (addresses.isEmpty) {
        markTestSkipped('No private IPv4 interface');
        return;
      }
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = FakePathProviderPlatform(
        roots.first.path,
      );
      addTearDown(() => PathProviderPlatform.instance = old);
      final owners = <AutoLanProvider>[];
      final vaults = [_TestVault(), _TestVault()];
      for (var i = 0; i < 2; i++) {
        final service = ChatService(
          existingRepository: db[i],
          safeLaunch: true,
        );
        await service.init();
        addTearDown(service.close);
        final owner = AutoLanProvider(
          service,
          vault: vaults[i],
          contentRoot: roots[i],
          cacheRoot: Directory('${roots[i].path}/cache'),
        );
        await owner.initialize();
        owner.didChangeAppLifecycleState(AppLifecycleState.resumed);
        owners.add(owner);
        addTearDown(owner.dispose);
      }
      Future<void> waitUntil(bool Function() condition) async {
        for (var i = 0; i < 400; i++) {
          if (condition()) return;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        fail('pairing stalled at ${owners.map((o) => o.state)}');
      }

      await seed(0, 'chat');
      owners.first.pair(host: addresses.first, files: false);
      await waitUntil(() => owners.first.invite != null);
      owners.first.cancelPairing();
      expect(owners.first.state, AutoLanState.unpaired);
      expect(owners.first.invite, isNull);
      owners.first.pair(host: addresses.first, files: false);
      await waitUntil(() => owners.first.invite != null);
      vaults.last.inaccessible = true;
      owners.last.pair(code: owners.first.invite, files: false);
      await waitUntil(
        () =>
            owners.first.state == AutoLanState.failed &&
            owners.last.state == AutoLanState.storageError,
      );
      for (final owner in owners) {
        expect(owner.paired, isFalse);
        expect(owner.enabled, isFalse);
        expect(owner.last, isNull);
      }
      expect(vaults.first.value, isNull);
      expect(await db.last.getConversation('chat'), isNull);
    },
  );

  test(
    'foreground owner pauses, survives restart, catches up and refuses a different database',
    () async {
      final addresses = (await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )).expand((n) => n.addresses).where(isLanAddress);
      if (addresses.isEmpty) {
        markTestSkipped('No private IPv4 interface');
        return;
      }
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = FakePathProviderPlatform(
        roots.first.path,
      );
      addTearDown(() => PathProviderPlatform.instance = old);
      final service = ChatService(
        existingRepository: db.first,
        safeLaunch: true,
      );
      await service.init();
      addTearDown(service.close);
      final vault = _TestVault();
      final preferences = BusinessPreferences(
        BusinessRepository(storage.first),
      );
      addTearDown(preferences.close);
      Future<AutoLanProvider> start({bool withSettings = false}) async {
        final owner = AutoLanProvider(
          service,
          vault: vault,
          settings: withSettings ? LanSettingsSync(preferences) : null,
          contentRoot: roots.first,
          cacheRoot: Directory('${roots.first.path}/cache'),
        );
        await owner.initialize();
        owner.didChangeAppLifecycleState(AppLifecycleState.resumed);
        return owner;
      }

      var owner = await start();
      AutoPair? host;
      AutoLanSession? remote;
      Future<void>? running;
      final reports = <ChatSyncResult>[];
      final invite = Completer<String>();
      void listen() {
        final session = remote = AutoLanSession(
          repository: db.last,
          root: roots.last,
          cache: Directory('${roots.last.path}/cache'),
          tryBegin: () => true,
          release: () {},
          onPaired: (pair) async {
            host = pair;
          },
          onChanged: (_) async {},
          onReady: () {},
          onBusy: () {},
          onRound: reports.add,
        );
        running = session
            .run(
              host: host == null ? addresses.first : null,
              resume: host,
              files: true,
              onInvite: invite.complete,
            )
            .catchError((Object e) {
              if (e is! SocketException && e is! StateError) throw e;
            });
      }

      Future<void> waitUntil(bool Function() condition) async {
        for (var i = 0; i < 500; i++) {
          if (condition()) return;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        fail('owner stalled at ${owner.state} with ${reports.length} rounds');
      }

      addTearDown(() async {
        remote?.close();
        await owner.forget();
        owner.dispose();
        await running;
      });
      await seed(1, 'chat');
      await append(1, 'start');
      expect(owner.state, AutoLanState.unpaired);
      listen();
      final code = await invite.future.timeout(const Duration(seconds: 5));
      owner.pair(code: code, files: true);
      await waitUntil(() => reports.isNotEmpty && owner.last != null);
      expect(owner.last!.received, 1);
      expect(jsonDecode(vault.value!)['enabled'], isTrue);
      expect(owner.includeFiles, isTrue);
      expect(owner.invite, isNull);
      expect(vault.value!.contains(code.split(':').last), isFalse);
      owner.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(owner.state, AutoLanState.online);
      owner.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await running!.timeout(const Duration(seconds: 5));
      expect(owner.state, AutoLanState.paused);
      expect(owner.enabled, isTrue);
      await append(1, 'hidden');
      listen();
      owner.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await waitUntil(
        () => reports.length == 2 && owner.state == AutoLanState.online,
      );
      expect(await db.first.getMessage('hidden'), isNotNull);
      await owner.setEnabled(false);
      await running;
      expect(jsonDecode(vault.value!)['enabled'], isFalse);
      expect(BackupActivity.isActive, isFalse);
      expect(owner.paired, isTrue);
      owner.dispose();
      // A Test 01 pair did not authorize sharing assistant profiles.
      final legacy = jsonDecode(vault.value!) as LanMap;
      // Test 06 used protocol v2 but didn't offer settings. Retain its
      // credential without connecting in the background on first upgrade.
      legacy['enabled'] = true;
      vault.value = jsonEncode(legacy);
      owner = await start(withSettings: true);
      expect(owner.paired, isTrue);
      expect(owner.enabled, isFalse);
      expect(owner.state, AutoLanState.paused);
      owner.dispose();
      legacy.remove('protocol');
      vault.value = jsonEncode(legacy);
      owner = await start(withSettings: true);
      expect(owner.state, AutoLanState.paused);
      expect(owner.enabled, isFalse);
      await append(1, 'paused');
      listen();
      await owner.setEnabled(true);
      await waitUntil(() => reports.length == 3 && owner.last != null);
      expect(jsonDecode(vault.value!)['settings'], LanSettingsSync.version);
      expect(owner.last!.report.settings.unsupported, isTrue);
      expect(await db.first.getMessage('paused'), isNotNull);
      // Neither a lifecycle event nor a button tap should be needed when a
      // peer comes back after losing its socket.
      remote!.close();
      await running;
      await waitUntil(() => owner.state == AutoLanState.offline);
      await append(1, 'disconnected');
      listen();
      await waitUntil(
        () =>
            reports.length >= 4 &&
            owner.state == AutoLanState.online &&
            owner.last!.received == 1,
      );
      expect(await db.first.getMessage('disconnected'), isNotNull);
      final previousRound = owner.last;
      final visibleReceipt = owner.lastReport;
      expect(visibleReceipt, isNotNull);
      owner.syncNow();
      await waitUntil(() => owner.last != previousRound);
      expect(owner.last!.received, 0);
      expect(owner.last!.sent, 0);
      expect(owner.lastReport, same(visibleReceipt));
      await owner.setEnabled(false);
      await running;
      await append(1, 'one-shot');
      final beforeManual = owner.last;
      listen();
      owner.syncNow();
      expect(owner.runningOnce, isTrue);
      await waitUntil(
        () => owner.last != beforeManual && owner.state == AutoLanState.paused,
      );
      await running!.timeout(const Duration(seconds: 5));
      expect(owner.last!.received, 1);
      expect(await db.first.getMessage('one-shot'), isNotNull);
      expect(owner.enabled, isFalse);
      expect(jsonDecode(vault.value!)['enabled'], isFalse);
      owner.syncNow();
      owner.cancelOnce();
      expect(owner.state, AutoLanState.paused);
      await BackupPortability.sanitizeDatabase(storage.first);
      await owner.setEnabled(true);
      await waitUntil(() => owner.state == AutoLanState.reset);
      expect(owner.recentRounds, isEmpty);
      expect(owner.enabled, isFalse);
      await owner.forget();
      expect(owner.paired, isFalse);
      expect(owner.last, isNull);
      expect(vault.value, isNull);
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test(
    'persistent encrypted pairing exchanges either side, coalesces writes and catches up after reconnect',
    () async {
      final addresses = (await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )).expand((n) => n.addresses).where(isLanAddress);
      if (addresses.isEmpty) {
        markTestSkipped('No private IPv4 interface');
        return;
      }
      final ip = addresses.first;
      final saved = <int, String>{};
      final sessions = <AutoLanSession>[];
      final pending = <Future<void>>[];
      final reports = [<ChatSyncResult>[], <ChatSyncResult>[]];
      final stages = [<int>[], <int>[]];
      final errors = <Object>[];
      final gates = [true, true];
      final inUse = [false, false];
      var stopping = false;
      void Function()? whenConfirming;
      Future<void> stop() async {
        stopping = true;
        for (final session in sessions) {
          session.close();
        }
        await Future.wait(pending).timeout(const Duration(seconds: 6));
        sessions.clear();
        pending.clear();
      }

      addTearDown(stop);
      Future<void> until(bool Function() condition) async {
        final requestedAt = StackTrace.current;
        for (var n = 0; n < 400; n++) {
          if (errors.isNotEmpty) {
            final first = errors.first;
            if (first is AsyncError) {
              Error.throwWithStackTrace(first.error, first.stackTrace);
            }
            throw first;
          }
          if (condition()) return;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        Error.throwWithStackTrace(
          TestFailure('sync condition did not complete'),
          requestedAt,
        );
      }

      Future<void> connect({bool fastCheck = false}) async {
        stopping = false;
        final resume = saved.isNotEmpty;
        final invite = Completer<String>();
        for (var n = 0; n < 2; n++) {
          final i = n;
          final live = AutoLanSession(
            repository: db[i],
            root: roots[i],
            cache: Directory('${roots[i].path}/cache'),
            tryBegin: () {
              if (!gates[i]) return false;
              expect(inUse[i], isFalse);
              inUse[i] = true;
              return true;
            },
            release: () {
              inUse[i] = false;
            },
            onPaired: (pair) async {
              expect(resume, isFalse);
              saved[i] = jsonEncode(pair.toStorage());
            },
            onChanged: (_) async {},
            onReady: () {},
            onBusy: () {},
            onRound: reports[i].add,
            progress: (phase, done, total) {
              if (phase == ChatSyncPhase.confirming) {
                stages[i].add(total);
                if (i == 0) {
                  final callback = whenConfirming;
                  whenConfirming = null;
                  callback?.call();
                }
              }
            },
            debounce: const Duration(milliseconds: 40),
            heartbeat: fastCheck
                ? const Duration(milliseconds: 70)
                : const Duration(seconds: 2),
            reconcileInterval: fastCheck
                ? const Duration(milliseconds: 550)
                : const Duration(minutes: 30),
          );
          sessions.add(live);
          ChatInvite? join;
          if (!resume && i == 1) {
            final code = await invite.future.timeout(
              const Duration(seconds: 5),
            );
            expect(() => ChatInvite.parse(code), throwsFormatException);
            join = ChatInvite.parse(code, automatic: true);
          }
          pending.add(
            live
                .run(
                  files: i == 0,
                  host: !resume && i == 0 ? ip : null,
                  join: join,
                  resume: resume
                      ? AutoPair.fromStorage(jsonDecode(saved[i]!) as LanMap)
                      : null,
                  onInvite: invite.complete,
                )
                .catchError((Object e, StackTrace trace) {
                  if (!stopping) {
                    errors.add(AsyncError(e, trace));
                  }
                }),
          );
        }
      }

      await seed(0, 'chat');
      await seed(0, 'unchanged');
      await append(0, 'first');
      await connect();
      await until(() => reports.every((r) => r.isNotEmpty));
      expect(saved.length, 2);
      expect(
        AutoPair.fromStorage(jsonDecode(saved[0]!) as LanMap).files,
        isFalse,
      );
      expect(await db[1].getMessageIds('chat'), ['first']);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final before = reports[0].length;
      expect(before, 1, reason: 'receiving must not echo changes back');
      final empty = await db.first.editFolder('owner', 'Empty');
      await until(() => reports[1].any((r) => r.foldersChanged));
      expect((await db.last.readFolders()).definitions[empty]?.value, 'Empty');
      await db.last.editFolder('owner', 'Renamed', id: empty);
      await until(() => reports[0].any((r) => r.foldersChanged));
      expect(
        (await db.first.readFolders()).definitions[empty]?.value,
        'Renamed',
      );
      // Make both writes visible together. Two independent commits may span
      // the 40 ms test window on a busy machine and legitimately arrive in
      // separate rounds, even when no messages are lost.
      await db[1].genUiStates.transaction(() async {
        await append(1, 'second');
        await append(1, 'third');
      });
      await until(() => reports[0].skip(before).any((r) => r.received == 2));
      expect(await db[0].getMessageIds('chat'), ['first', 'second', 'third']);
      expect(stages[0].last, 1);
      final partial = ChatMessage(
        id: 'stream',
        conversationId: 'chat',
        role: 'assistant',
        content: 'partial',
        timestamp: stamp,
        isStreaming: true,
      );
      await db[0].putMessage(partial);
      expect(await db[0].lanBusyChats({'unchanged'}), isEmpty);
      expect(await db[0].lanBusyChats({'chat', 'unchanged'}), {'chat'});
      await Future<void>.delayed(const Duration(milliseconds: 180));
      expect(await db[1].getMessage('stream'), isNull);
      final streaming = reports[1].length;
      await db[0].updateMessage(
        partial.copyWith(isStreaming: false, parts: [const TextPart('final')]),
      );
      await until(() => reports[1].skip(streaming).any((r) => r.received == 1));
      expect((await db[1].getMessage('stream'))!.content, 'final');
      await db[0].updateConversationTitle(
        'chat',
        'new title',
        stamp.add(const Duration(seconds: 4)),
      );
      await until(
        () => reports[1].any(
          (r) => r.received == 0 && r.changed.contains('chat'),
        ),
      );
      expect((await db[1].getConversation('chat'))!.title, 'new title');
      final beforeContext = reports[1].length;
      await db.first.putMessage(
        ChatMessage(
          id: 'independent',
          role: 'user',
          conversationId: 'unchanged',
          content: 'independent',
          timestamp: stamp,
        ),
      );
      await until(() => reports.last.length > beforeContext);
      final steady = reports.last.length;
      final snapshot = await db[0].readContextSnapshot('unchanged');
      await db[0].appendContextOperation(
        'unchanged',
        ContextOperation(
          id: 'only-context',
          kind: ContextOperationKind.compress,
          anchorGroupId: 'independent',
          appliedAfterGroupId: 'independent',
          sourceGroups: const ['independent'],
          dependencies: const [],
          summary: 'foreground summary',
          originalSummary: 'foreground summary',
          createdAt: stamp,
        ),
        expectedFingerprint: snapshot.fingerprint,
      );
      await until(() => reports[1].length > steady);
      expect(reports[1].last.changed, {'unchanged'});
      expect(reports[1].last.received, 0);
      expect(
        (await db.last.readContextOperations('unchanged')).single.summary,
        'foreground summary',
      );
      expect(stages.last.last, 1);
      sessions.last.syncNow();
      await until(() => reports[1].length > steady + 1);
      expect(reports[1].last.changed, isEmpty);
      expect((await db.last.readContextOperations('unchanged')).length, 1);
      // A local archive pauses this chat in scoped and full rounds. Restoring
      // it must wake the pair without another message or manual sync.
      final archived = reports.first.length;
      await db.last.setConversationArchive({
        'unchanged',
      }, stamp.millisecondsSinceEpoch);
      await until(() => reports.every((rounds) => rounds.length > archived));
      final paused = reports.first.length;
      await db.first.updateConversationTitle(
        'unchanged',
        'while hidden',
        stamp,
      );
      await until(() => reports.every((rounds) => rounds.length > paused));
      final full = reports.first.length;
      sessions.first.syncNow();
      await until(() => reports.every((rounds) => rounds.length > full));
      for (final side in reports) {
        expect(side.last.skipped, 0);
        expect(side.last.recoverable, isEmpty);
        expect(side.last.conflicts, isEmpty);
      }
      expect(
        (await db.last.getConversation('unchanged'))!.title,
        isNot('while hidden'),
      );
      await db.last.setConversationArchive({'unchanged'}, null);
      await until(() => reports.last.last.changed.contains('unchanged'));
      expect(
        (await db.last.getConversation('unchanged'))!.title,
        'while hidden',
      );
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final settled = reports[0].length;
      await Future<void>.delayed(const Duration(milliseconds: 240));
      expect(reports[0].length, settled);
      gates[1] = false;
      await append(0, 'deferred');
      await Future<void>.delayed(const Duration(milliseconds: 180));
      expect(await db[1].getMessage('deferred'), isNull);
      gates[1] = true;
      sessions[0].syncNow();
      await until(() => reports[1].skip(settled).any((r) => r.received == 1));
      // Concurrent edits and independent additions must survive the same round.
      final prior = reports[1].length;
      await Future.wait([
        for (final i in [0, 1])
          () async {
            final message = await db[i].getMessage('first');
            await db[i].updateMessage(
              message!.copyWith(parts: [TextPart('edit-$i')]),
            );
            await append(i, 'addition-$i');
          }(),
      ]);
      await until(
        () => reports.every(
          (r) => r
              .skip(prior)
              .any((v) => v.partial.containsKey('chat') && v.received == 1),
        ),
      );
      for (final i in [0, 1]) {
        expect((await db[i].getMessage('first'))!.content, 'edit-$i');
        expect((await db[i].getMessageIds('chat')).skip(5), [
          'addition-0',
          'addition-1',
        ]);
      }
      await stop();
      expect(inUse, [false, false]);
      await append(0, 'offline');
      final oldCount = reports[1].length;
      await connect(fastCheck: true);
      await until(() => reports[1].length > oldCount);
      expect((await db[1].getMessage('offline'))!.content, 'offline');
      expect(stages[1].last, 2);
      // Deliberately lose the queued ID and compare against full reconciliation.
      final priorCheck = reports[1].length;
      await db.first.genUiStates.transaction(() async {
        await append(0, 'unqueued');
        expect(await db[0].takeLanChanges(), contains('chat'));
      });
      await until(
        () => reports[1].skip(priorCheck).any((r) => r.received == 1),
      );
      expect(await db[1].getMessage('unqueued'), isNotNull);
      expect(stages[1].last, 2);
      await db[0].deleteConversation('unchanged');
      final deleted = reports[1].length;
      sessions[1].syncNow();
      await until(() => reports[1].length > deleted);
      expect(await db[0].getConversation('unchanged'), isNull);
      expect(await db[1].getConversation('unchanged'), isNotNull);
      await until(() => reports[0].last.recoverable.containsKey('unchanged'));
      final stale = reports[0].last.recoverable['unchanged']!;
      await db.last.setConversationArchive({
        'unchanged',
      }, stamp.millisecondsSinceEpoch);
      sessions.first.syncNow(restore: stale);
      await until(
        () => !reports.first.last.recoverable.containsKey('unchanged'),
      );
      expect(await db.first.getConversation('unchanged'), isNull);
      await db.last.setConversationArchive({'unchanged'}, null);
      await until(
        () => reports.first.last.recoverable.containsKey('unchanged'),
      );
      await db.last.updateConversationTitle(
        'unchanged',
        'updated',
        stamp.add(const Duration(days: 1)),
      );
      sessions.first.syncNow(restore: stale);
      await until(
        () => reports[0].last.recoverable['unchanged']?.title == 'updated',
      );
      expect(await db.first.getConversation('unchanged'), isNull);
      expect(reports.first.last.partial, contains('chat'));
      sessions.first.syncNow(
        restore: reports[0].last.recoverable['unchanged']!,
      );
      await until(() => reports.first.last.changed.contains('unchanged'));
      expect((await db.first.getConversation('unchanged'))!.title, 'updated');
      expect(await db.first.lanDeletedAt('unchanged'), isNull);
      expect(reports.first.last.recoverable, isEmpty);
      // Repeat with a non-empty chat to exercise page ACKs and re-ordering.
      await db.last.deleteConversation('chat');
      sessions.last.syncNow();
      await until(() => reports.last.last.recoverable.containsKey('chat'));
      sessions.last.syncNow(restore: reports.last.last.recoverable['chat']!);
      await until(() => reports.last.last.changed.contains('chat'));
      expect(
        await db.last.getMessageIds('chat'),
        await db.first.getMessageIds('chat'),
      );
      expect((await db.last.getMessage('first'))!.content, 'edit-0');
      await stop();

      // A user can approve a recovery while a round that invalidates the
      // offer is already in flight. The old approval must expire even if
      // the peer makes the same copy visible again before the next scan.
      final count = reports.first.length;
      await connect();
      await until(() => reports.first.length > count);
      await db.first.deleteConversation('unchanged');
      await until(
        () => reports.first.last.recoverable.containsKey('unchanged'),
      );
      final offer = reports.first.last.recoverable['unchanged']!;
      await db.last.setConversationArchive({
        'unchanged',
      }, stamp.millisecondsSinceEpoch);
      whenConfirming = () {
        gates[1] = false;
        sessions.first.syncNow(restore: offer);
      };
      sessions.last.syncNow();
      await until(
        () =>
            whenConfirming == null &&
            !reports.first.last.recoverable.containsKey('unchanged'),
      );
      await db.last.setConversationArchive({'unchanged'}, null);
      gates[1] = true;
      final archivedRounds = reports.first.length;
      sessions.last.syncNow();
      await until(() => reports.first.length > archivedRounds);
      expect(
        await db.first.getConversation('unchanged'),
        isNull,
        reason: 'a withdrawn offer needs a new confirmation',
      );
      expect(reports.first.last.recoverable, contains('unchanged'));
      sessions.first.syncNow(
        restore: reports.first.last.recoverable['unchanged']!,
      );
      await until(() => reports.first.last.changed.contains('unchanged'));
      expect(await db.first.getConversation('unchanged'), isNotNull);
      await stop();
      expect(errors, isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
