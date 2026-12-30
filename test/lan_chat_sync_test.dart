import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:provider/provider.dart';
import 'package:Kelivo/features/backup/lan_report_view.dart';
import 'package:Kelivo/l10n/app_localizations.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:Kelivo/core/services/chat/chat_service.dart';
import 'package:Kelivo/features/home/controllers/chat_controller.dart';
import 'package:Kelivo/core/database/backup_portability.dart';
import 'package:Kelivo/core/database/app_database.dart';
import 'package:Kelivo/core/database/chat_database_repository.dart';
import 'package:Kelivo/core/models/chat_message.dart';
import 'package:Kelivo/core/models/assistant.dart';
import 'package:Kelivo/core/providers/assistant_provider.dart';
import 'package:Kelivo/core/models/conversation.dart';
import 'package:Kelivo/core/models/context_operation.dart';
import 'package:Kelivo/core/models/message_part.dart';
import 'package:Kelivo/core/services/backup/lan_sync.dart';
import 'package:Kelivo/core/services/lan/lan_channel.dart';
import 'package:Kelivo/core/services/lan/lan_chat_sync.dart';
import 'package:Kelivo/utils/sandbox_path_resolver.dart';
import 'support/claude_test_api.dart' show FakePathProviderPlatform;
import 'support/business_test_harness.dart';

class _ReceiptChat extends ChatService {
  @override
  Conversation? getListedConversation(String id) =>
      id == 'chat' ? Conversation(id: id, title: '77') : null;
}

void main() {
  test(
    'new invitations neither accept KLAN1 nor route to public addresses',
    () {
      expect(
        () => ChatInvite.parse('KLAN1:192.168.1.2:9527:old'),
        throwsFormatException,
      );
      expect(
        () => ChatInvite.parse('KLAN2:8.8.8.8:9527:${'a' * 64}:${'b' * 43}='),
        throwsFormatException,
      );
    },
  );
  late Directory temp;
  late List<Directory> roots;
  late List<ChatDatabaseRepository> db;
  late InternetAddress ip;
  List<AssistantProvider>? assistants;
  final anchor = DateTime.utc(2026, 1, 1);
  Future<void> start() async {
    assistants = null;
    temp = await Directory.systemTemp.createTemp('kelivo_incremental_');
    roots = [
      for (final name in ['a', 'b'])
        await Directory('${temp.path}/$name').create(),
    ];
    db = [
      for (final root in roots)
        ChatDatabaseRepository.open(file: File('${root.path}/kelivo.db')),
    ];
    addTearDown(() async {
      for (final repo in db) {
        await repo.close();
      }
      await temp.delete(recursive: true);
    });
    for (final repo in db) {
      await repo.ensureReady();
    }
  }

  Future<void> message(
    int side,
    String id, {
    String? text,
    bool image = false,
  }) async {
    await db[side].putMessage(
      ChatMessage(
        conversationId: 'chat',
        id: id,
        role: 'user',
        timestamp: anchor,
        parts: [
          TextPart(text ?? id),
          if (image) const ImagePart(uri: 'kelivo-file:///upload/test.jpg'),
        ],
      ),
    );
  }

  Future<void> seed(int side) async {
    await db[side].putConversation(
      Conversation(
        id: 'chat',
        title: 'original',
        createdAt: anchor,
        updatedAt: anchor,
      ),
    );
  }

  Future<List<ChatSyncResult>> sync({
    bool interrupt = false,
    bool stopFile = false,
    bool reverse = false,
    bool files = true,
    int pageBytes = 1024 * 1024,
    bool badPin = false,
    bool badToken = false,
    bool dropConfirmation = false,
    List<ChatSyncResult>? capture,
    ChatService? receiver,
    void Function()? afterScan,
    void Function()? afterManifest,
    void Function(int, ChatSyncPhase)? onPhase,
  }) async {
    final invite = Completer<String>();
    final sessions = <LanChatSync>[];
    for (var i = 0; i < 2; i++) {
      sessions.add(
        LanChatSync(
          assistants: assistants?[i],
          repository: db[i],
          root: roots[i],
          cache: Directory('${roots[i].path}/cache'),
          includeFiles: i == 0 || files,
          pageBytes: pageBytes,
          onChanged: i == 1 ? receiver?.refreshLanChats : null,
          progress: (phase, done, total) {
            onPhase?.call(i, phase);
            if (i == 0 &&
                phase == ChatSyncPhase.comparing &&
                done == 0 &&
                total == 0) {
              afterScan?.call();
            } else if (i == 0 &&
                phase == ChatSyncPhase.comparing &&
                done == 0 &&
                total > 0) {
              afterManifest?.call();
            }
            if (dropConfirmation &&
                i == 1 &&
                phase == ChatSyncPhase.confirming) {
              sessions[i].close();
            }
            if (stopFile && i == 1 && sessions[i].transferredBytes >= 262144) {
              sessions[i].close();
            }
            if (interrupt && i == 1 && sessions[i].result.pages == 1) {
              sessions[i].close();
            }
          },
        ),
      );
    }
    capture?.addAll(sessions.map((s) => s.result));
    final host = reverse ? 1 : 0;
    final client = 1 - host;
    final serving = sessions[host].run(host: ip, onInvite: invite.complete);
    Future<ChatSyncResult> connect() async {
      final parts = (await invite.future.timeout(
        const Duration(seconds: 10),
      )).split(':');
      if (badPin) parts[3] = '0' * 64;
      if (badToken) parts[4] = '${'A' * 43}=';
      final join = ChatInvite.parse(parts.join(':'));
      return sessions[client].run(
        join: join,
        onInvite: (_) => fail('Unexpected invite'),
      );
    }

    try {
      final results = await Future.wait([
        serving,
        connect(),
      ], eagerError: capture == null).timeout(const Duration(seconds: 25));
      return reverse ? results.reversed.toList() : results;
    } finally {
      for (final session in sessions) {
        session.close();
      }
    }
  }

  void lanTest(String name, Future<void> Function() body) {
    test(name, () async {
      final addresses = (await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )).expand((i) => i.addresses).where(isLanAddress);
      if (addresses.isEmpty) {
        markTestSkipped('No private IPv4 interface');
        return;
      }
      ip = addresses.first;
      await start();
      await body();
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  lanTest(
    'append and rename converge without resending a 32 MiB file',
    () async {
      await seed(0);
      final file = File('${roots[0].path}/upload/test.jpg');
      await file.parent.create();
      await file.writeAsBytes(Uint8List(32 * 1024 * 1024));
      await message(0, 'one', image: true);
      final first = await sync();
      expect(first[0].sentBytes, 32 * 1024 * 1024);
      final received = await db[1].getMessage('one');
      final image = received!.parts.whereType<ImagePart>().single;
      final saved = await SandboxPathResolver.managedFile(
        image.uri,
        contentRoot: roots[1].path,
      );
      expect(await saved!.length(), 32 * 1024 * 1024);
      await message(0, 'two');
      await db[1].updateConversationTitle(
        'chat',
        'renamed',
        anchor.add(const Duration(minutes: 1)),
      );
      final delta = await sync(reverse: true);
      expect(delta[0].sent, 1);
      expect(delta[1].received, 1);
      expect(delta[0].sentBytes + delta[1].sentBytes, 0);
      for (final repo in db) {
        expect(
          (await repo.getAllConversationSummaries()).single.title,
          'renamed',
        );
        expect(await repo.getMessageIds('chat'), ['one', 'two']);
      }
      final idle = await sync();
      for (final report in idle) {
        expect(report.changed, isEmpty);
        expect(
          report.sent +
              report.received +
              report.sentBytes +
              report.receivedBytes,
          0,
        );
      }
    },
  );
  lanTest(
    'lost first page ACK resumes after reopening the receiving DB',
    () async {
      await seed(0);
      for (final id in ['a', 'b', 'c']) {
        await message(0, id);
      }
      final attempts = <ChatSyncResult>[];
      await expectLater(
        sync(interrupt: true, pageBytes: 1, capture: attempts),
        throwsA(anything),
      );
      expect(attempts.first.report.interrupted, isTrue);
      expect(attempts.first.report.sent, 0);
      expect(attempts.first.report['chat']!.awaitingAck, 1);
      expect(attempts.last.report['chat']!.received.messages, 1);
      expect(await db[1].getMessageIds('chat'), ['a']);
      await db[1].close();
      db[1] = ChatDatabaseRepository.open(
        file: File('${roots[1].path}/kelivo.db'),
      );
      await db[1].ensureReady();
      final retry = await sync(pageBytes: 1, reverse: true);
      expect(retry[0].sent, 2);
      expect(await db[1].getMessageIds('chat'), ['a', 'b', 'c']);
    },
  );
  lanTest(
    'symmetric appends and edits, no silent conflict overwrite',
    () async {
      await seed(0);
      await message(0, 'base');
      await sync();
      await message(0, 'zzz');
      await message(1, 'aaa');
      await sync();
      for (final repo in db) {
        expect(await repo.getMessageIds('chat'), ['base', 'aaa', 'zzz']);
      }
      Future<void> edit(int side, String text) async {
        final old = await db[side].getMessage('base');
        await db[side].updateMessage(old!.copyWith(parts: [TextPart(text)]));
      }

      await edit(1, 'new');
      await sync();
      expect((await db[0].getMessage('base'))!.content, 'new');
      await edit(0, 'left');
      await edit(1, 'right');
      final report = await sync();
      expect(report[0].partial, contains('chat'));
      expect((await db[0].getMessage('base'))!.content, 'left');
      expect((await db[1].getMessage('base'))!.content, 'right');
    },
  );
  ContextOperation summary(
    String id,
    String group, {
    List<String> dependencies = const [],
    String? body,
  }) => ContextOperation(
    id: id,
    kind: ContextOperationKind.compress,
    createdAt: DateTime.utc(2026, 12, id == 'old' ? 22 : 27),
    anchorGroupId: group,
    appliedAfterGroupId: group,
    sourceGroups: [group],
    dependencies: dependencies,
    summary: body ?? id,
    originalSummary: body ?? id,
    compressionDetails: {
      'sourceRevisionIds': [group],
      'envelope': 'history-v1',
    },
  );

  Future<void> compress(
    int side,
    ContextOperation op, {
    String id = 'chat',
  }) async {
    final snapshot = await db[side].readContextSnapshot(id);
    await db[side].appendContextOperation(
      id,
      op,
      expectedFingerprint: snapshot.fingerprint,
    );
  }

  lanTest(
    'an archived chat stays private until restored on both sides',
    () async {
      await seed(0);
      await message(0, 'a');
      await compress(0, summary('old', 'a'));
      final stamp = anchor.millisecondsSinceEpoch;
      expect(await db.first.setConversationArchive({'chat'}, stamp), isTrue);
      for (final result in await sync()) {
        expect(result.skipped, 0);
        expect(result.changed, isEmpty);
        expect(result.recoverable, isEmpty);
      }
      expect(await db.last.getConversation('chat'), isNull);
      expect(await db.last.readContextOperations('chat'), isEmpty);
      await db.first.setConversationArchive({'chat'}, null);
      await sync();
      final peer = await db.first.lanGeneration();
      final agreement = await db.last.lanAgreement(peer, 'chat');
      await db.last.setConversationArchive({'chat'}, stamp);
      await message(0, 'b');
      await compress(0, summary('new', 'b', dependencies: ['old']));
      await db.first.updateConversationTitle('chat', 'renamed', anchor);
      for (final result in await sync(reverse: true)) {
        expect(result.skipped, 0);
        expect(result.conflicts, isEmpty);
        expect(result.changed, isEmpty);
      }
      expect(
        (await db.first.getConversation('chat'))!.archivedAtMillis,
        isNull,
      );
      final archived = (await db.last.getConversation('chat'))!;
      expect(archived.archivedAtMillis, stamp);
      expect(archived.title, 'original');
      expect(archived.messageIds, ['a']);
      expect(
        (await db.last.readContextOperations('chat')).single.summary,
        'old',
      );
      expect(await db.last.lanAgreement(peer, 'chat'), agreement);
      await db.last.setConversationArchive({'chat'}, null);
      expect((await sync()).last.received, 1);
      expect((await db.last.getConversation('chat'))!.title, 'renamed');
      expect(await db.last.getMessageIds('chat'), ['a', 'b']);
      expect(
        (await db.last.readContextOperations('chat')).map((op) => op.summary),
        ['old', 'new'],
      );
      expect((await sync()).last.changed, isEmpty);
      await db.last.setConversationArchive({'chat'}, stamp);
      await db.last.deleteConversation(
        'chat',
        archive: (
          timestamp: stamp,
          childIds: const [],
          checkBeforeCommit: () {},
        ),
      );
      await sync();
      expect(await db.last.getConversation('chat'), isNull);
      expect(await db.first.getMessageIds('chat'), ['a', 'b']);
    },
  );

  test(
    'archiving after the scan fences every LAN write without changing updatedAt',
    () async {
      await start();
      await seed(0);
      await message(0, 'a');
      await message(0, 'b');
      final repo = db.first;
      final generation = await repo.lanGeneration();
      final snapshot = (await repo.getConversation('chat'))!;
      await repo.setConversationArchive({
        'chat',
      }, anchor.millisecondsSinceEpoch);
      expect(
        (await repo.getConversation('chat'))!.updatedAt,
        snapshot.updatedAt,
      );
      await expectLater(
        repo.applyLanPage(
          generation: generation,
          expected: snapshot,
          create: false,
          messages: const [],
          replaced: const {},
          fingerprint: (_) => '',
          updatedAt: anchor,
          title: 'late',
          selections: const {},
        ),
        throwsStateError,
      );
      await expectLater(
        repo.orderLanMessages(generation, 'chat', ['b', 'a']),
        throwsStateError,
      );
      await expectLater(
        repo.applyLanContext(
          generation: generation,
          id: 'chat',
          previous: '',
          operations: [summary('late', 'a')],
          digest: (ops) => ops.isEmpty ? '' : 'late',
          unchanged: const {},
          fingerprint: (_) => '',
          order: ['a', 'b'],
          receiving: false,
        ),
        throwsStateError,
      );
      await expectLater(
        repo.rememberLanAgreement(generation, 'peer', 'chat', {'@': 'late'}),
        throwsStateError,
      );
      expect((await repo.getConversation('chat'))!.title, 'original');
      expect(await repo.getMessageIds('chat'), ['a', 'b']);
      expect(await repo.readContextOperations('chat'), isEmpty);
      expect(await repo.lanAgreement('peer', 'chat'), isEmpty);
    },
  );

  lanTest(
    'unchanged messages catch up compression history and actual model context',
    () async {
      await seed(0);
      for (final id in ['a', 'b', 'tail']) {
        await message(0, id);
      }
      await compress(0, summary('old', 'a'));
      await sync();
      expect(
        (await db.last.readContextOperations('chat')).single.summary,
        'old',
      );
      await compress(0, summary('new', 'b', dependencies: ['old']));
      final delta = await sync(reverse: true);
      expect(delta.last.received, 0);
      expect(delta.last.changed, {'chat'});
      expect(
        (await db.last.readContextOperations(
          'chat',
        )).map((op) => op.createdAt.day),
        [22, 27],
      );
      for (final repo in db) {
        final active = await repo.getEffectiveContextMessages(
          'chat',
          limit: 100,
        );
        expect(active.map((m) => m.id), ['context-summary:new', 'tail']);
        expect(active.first.content, contains('new'));
      }
      expect((await sync()).last.changed, isEmpty);
      final saved = await db.last.readContextOperations('chat');
      await db.last.changeContextOperation(
        'chat',
        'new',
        summary: 'revised',
        includeDependents: false,
        expectedState: ContextHistory.operationsFingerprint(saved),
      );
      await sync();
      expect(
        (await db.first.readContextOperations('chat')).last.summary,
        'revised',
      );
      await db.first.changeContextOperation(
        'chat',
        'old',
        includeDependents: true,
        expectedState: ContextHistory.operationsFingerprint(
          await db.first.readContextOperations('chat'),
        ),
      );
      await sync();
      expect(
        (await db.last.readContextOperations('chat')).every((op) => op.revoked),
        isTrue,
      );
    },
  );

  test(
    'portable backup remaps folder links without folding or filing unrelated local chats',
    () async {
      await start();
      await seed(0);
      await seed(1);
      await message(0, 'remote');
      await message(1, 'local');
      final original = (await db.first.getConversation('chat'))!
        ..assistantId = 'owner';
      await db.first.putConversation(original);
      final folder = await db.first.editFolder('owner', 'Work');
      await db.first.moveToFolder('owner', {'chat'}, folder);
      await db.first.saveFoldedFolders({folder});
      expect(await db.first.readFoldedFolders(), {folder});
      final snapshot = File('${temp.path}/backup.sqlite');
      await ChatDatabaseRepository.createConsistentSnapshot(
        sourceFile: File('${roots.first.path}/kelivo.db'),
        destinationFile: snapshot,
      );
      final result = await db.last.mergeBackupSnapshot(snapshot);
      final id = result.remappedConversationIds['chat']!;
      final state = await db.last.readFolders();
      expect(state.folderOf((await db.last.getConversation(id))!), folder);
      expect(state.links.containsKey('chat'), isFalse);
      expect(await db.last.readFoldedFolders(), isEmpty);
      await db.first.clearAllData();
      expect(await db.first.readFoldedFolders(), isEmpty);
      expect((await db.first.readFolders()).definitions, isEmpty);
    },
  );

  for (final afterManifest in [false, true]) {
    for (final archive in [false, true]) {
      lanTest(
        'a chat removed from the list after scanning never blocks its neighbor (archive=$archive, manifest=$afterManifest)',
        () async {
          await seed(0);
          await message(0, 'base');
          await sync();
          await message(0, 'late');
          await db.first.putConversation(
            Conversation(
              id: 'neighbor',
              title: 'Neighbor',
              createdAt: anchor,
              updatedAt: anchor,
            ),
          );
          await db.first.putMessage(
            ChatMessage(
              id: 'other',
              conversationId: 'neighbor',
              timestamp: anchor,
              role: 'user',
              content: 'independent',
            ),
          );
          late Future<void> change;
          void removeChat() {
            change = archive
                ? db.first
                      .setConversationArchive({
                        'chat',
                      }, anchor.millisecondsSinceEpoch)
                      .then((ok) => expect(ok, isTrue))
                : db.first.deleteConversation('chat');
          }

          final result = await sync(
            afterScan: afterManifest ? null : removeChat,
            afterManifest: afterManifest ? removeChat : null,
          );
          await change;
          expect(result.last.received, 1);
          expect(await db.last.getMessageIds('chat'), ['base']);
          expect(await db.last.getMessageIds('neighbor'), ['other']);
          expect(
            (await db.last.getConversation('chat'))!.archivedAtMillis,
            isNull,
          );
          expect(result.last.conflicts, isEmpty);
        },
      );
    }
  }
  lanTest(
    'a change of owner during the peer scan invalidates the old folder and profile',
    () async {
      await seed(0);
      await message(0, 'private');
      late Future<bool> moved;
      final results = await sync(
        afterScan: () {
          moved = db.first.moveConversationToAssistant(
            conversationId: 'chat',
            assistantId: 'new-owner',
            updatedAt: anchor,
          );
        },
      );
      expect(await moved, isTrue);
      expect(results.first.report['chat']!.notes, contains(SyncNote.changed));
      expect(results.last.report['chat']!.notes, contains(SyncNote.peerPaused));
      expect(results.last.received, 0);
      expect(await db.last.getConversation('chat'), isNull);
    },
  );

  for (final side in [0, 1]) {
    lanTest(
      'archive on side $side at a page boundary defers just that chat without acknowledging the page',
      () async {
        await seed(0);
        await message(0, 'base');
        await sync();
        final peer = await db.first.lanGeneration();
        final old = await db.last.lanAgreement(peer, 'chat');
        await message(0, 'late');
        await db.first.putConversation(
          Conversation(
            id: 'next',
            title: 'Next',
            createdAt: anchor,
            updatedAt: anchor,
          ),
        );
        await db.first.putMessage(
          ChatMessage(
            conversationId: 'next',
            id: 'other',
            role: 'user',
            content: 'next',
            timestamp: anchor,
          ),
        );
        Future<bool>? pending;
        final results = await sync(
          onPhase: (i, phase) {
            if (i == 0 && phase == ChatSyncPhase.sending) {
              pending ??= db[side].setConversationArchive({
                'chat',
              }, anchor.millisecondsSinceEpoch);
            }
          },
        );
        expect(await pending, isTrue);
        expect(await db.last.lanAgreement(peer, 'chat'), old);
        expect(await db.last.getMessageIds('chat'), ['base']);
        expect(await db.last.getMessageIds('next'), ['other']);
        expect(results.last.received, 1);
        expect(results.first.sent, 1);
        await db[side].setConversationArchive({'chat'}, null);
        await sync(reverse: true);
        expect(await db.last.getMessageIds('chat'), ['base', 'late']);
      },
    );
  }

  Future<List<AssistantProvider>> directories() async {
    final result = <AssistantProvider>[];
    for (var i = 0; i < 2; i++) {
      final h = await createBusinessTestHarness();
      final provider = AssistantProvider(preferences: h.preferences);
      await provider.loaded;
      addTearDown(provider.dispose);
      result.add(provider);
    }
    return assistants = result;
  }

  lanTest(
    'folders sync independently of content, archive, and local owner',
    () async {
      final owners = await directories();
      await owners.first.importLanAssistant(
        const Assistant(id: 'owner', name: 'A'),
      );
      final folder = await db.first.editFolder('owner', 'Project');
      final empty = await db.first.editFolder('other', 'Project');
      await expectLater(
        db.first.editFolder('owner', ' project '),
        throwsArgumentError,
      );
      await seed(0);
      final original = (await db.first.getConversation('chat'))!
        ..assistantId = 'owner';
      await db.first.putConversation(original);
      await message(0, 'base');
      await expectLater(
        db.first.moveToFolder('owner', {'chat'}, empty),
        throwsStateError,
      );
      await db.first.moveToFolder('owner', {'chat'}, folder);
      final result = await sync();
      expect(result.last.foldersChanged, isTrue);
      expect(result.last.report.folderDefinitions, 2);
      expect(result.last.report['chat']!.folderChanged, isTrue);
      final received = (await db.last.getConversation('chat'))!;
      final state = await db.last.readFolders();
      expect(state.folderOf(received), folder);
      expect(state.forAssistant('other').single.id, empty);
      expect(state.forAssistant('owner').single.id, folder);
      expect((await sync()).every((r) => !r.foldersChanged), isTrue);
      final stamp = anchor.millisecondsSinceEpoch;
      await db.last.setConversationArchive({'chat'}, stamp);
      await db.first.editFolder('owner', 'Renamed', id: folder);
      await db.first.moveToFolder('owner', {'chat'}, null);
      await sync(reverse: true);
      expect(
        (await db.last.readFolders()).definitions[folder]?.value,
        'Renamed',
      );
      expect((await db.last.readFolders()).folderOf(received), folder);
      expect((await db.last.getConversation('chat'))!.archivedAtMillis, stamp);
      expect(
        (await db.first.getConversation('chat'))!.archivedAtMillis,
        isNull,
      );
      await db.last.setConversationArchive({'chat'}, null);
      await sync();
      expect((await db.last.readFolders()).folderOf(received), isNull);
      await db.last.moveToFolder('owner', {'chat'}, folder);
      await sync(reverse: true);
      expect((await db.first.readFolders()).folderOf(original), folder);
      await db.first.editFolder('owner', null, id: folder);
      await db.last.editFolder('owner', 'Offline', id: folder);
      await sync();
      for (final repo in db) {
        expect((await repo.readFolders()).forAssistant('owner'), isEmpty);
        expect((await repo.readFolders()).folderOf(original), isNull);
        expect(await repo.getMessageIds('chat'), ['base']);
        expect(
          (await repo.getConversation('chat'))!.updatedAt,
          received.updatedAt,
        );
      }
      await db.first.deleteConversation('chat');
      expect((await db.first.readFolders()).links, isEmpty);
    },
  );

  lanTest(
    'filing resumes after both devices manually move a chat to the same assistant',
    () async {
      final owners = await directories();
      await owners.first.importLanAssistant(
        const Assistant(id: 'old', name: 'Old assistant'),
      );
      for (final owner in owners) {
        await owner.importLanAssistant(
          const Assistant(id: 'new', name: 'New assistant'),
        );
      }
      await seed(0);
      await db.first.putConversation(
        (await db.first.getConversation('chat'))!..assistantId = 'old',
      );
      await message(0, 'base');
      final from = await db.first.editFolder('old', 'Inbox');
      final to = await db.first.editFolder('new', 'Inbox');
      await db.first.moveToFolder('old', {'chat'}, from);
      await sync();
      Future<void> changeAssistant(int side) async {
        expect(
          await db[side].moveConversationToAssistant(
            conversationId: 'chat',
            assistantId: 'new',
            updatedAt: anchor.add(const Duration(minutes: 1)),
          ),
          isTrue,
        );
      }

      await changeAssistant(0);
      await db.first.moveToFolder('new', {'chat'}, to);
      await sync();
      final other = (await db.last.getConversation('chat'))!;
      expect(other.assistantId, 'old');
      expect((await db.last.readFolders()).folderOf(other), from);

      await changeAssistant(1);
      final moved = (await db.last.getConversation('chat'))!;
      expect((await db.last.readFolders()).folderOf(moved), isNull);
      await sync(reverse: true);
      expect((await db.last.readFolders()).folderOf(moved), to);
      expect((await sync()).every((r) => !r.foldersChanged), isTrue);
      await db.last.moveToFolder('new', {'chat'}, null);
      await sync();
      expect((await db.first.readFolders()).folderOf(moved), isNull);
    },
  );

  lanTest(
    'different local assistants never adopt another owner’s folder',
    () async {
      for (final i in [0, 1]) {
        await seed(i);
        await db[i].putConversation(
          (await db[i].getConversation('chat'))!..assistantId = 'owner$i',
        );
        await message(i, 'base');
        final id = await db[i].editFolder('owner$i', 'local$i');
        await db[i].moveToFolder('owner$i', {'chat'}, id);
      }
      await message(0, 'added');
      await sync();
      for (final i in [0, 1]) {
        expect((await db[i].readFolders()).links['chat']!.assistant, 'owner$i');
        expect(await db[i].getMessageIds('chat'), ['base', 'added']);
      }
    },
  );

  lanTest(
    'new chats preserve owner ID, copy missing profiles once and retain local settings',
    () async {
      final owners = await directories();
      const source = Assistant(
        id: 'owner',
        name: 'same name',
        systemPrompt: 'portable prompt',
        temperature: 0.35,
        chatModelId: 'test-model',
        customHeaders: [
          {'name': 'X-QA', 'value': 'example'},
        ],
        customBody: [
          {'key': 'mode', 'value': 'sample'},
        ],
        localToolIds: ['test-tool'],
        mcpServerIds: ['server'],
        skillIds: ['skill'],
        healthDataTypeIds: ['steps'],
        defaultWorkspaceId: 'private',
        avatar: 'C:/local/avatar.jpg',
      );
      await owners.first.importLanAssistant(source);
      final active = await owners.last.addAssistant(name: 'same name');
      await owners.last.setCurrentAssistant(active);
      await seed(0);
      final original = (await db.first.getConversation('chat'))!;
      await db.first.putConversation(original..assistantId = source.id);
      await message(0, 'base');
      expect((await sync()).last.skipped, 0);
      expect((await db.last.getConversation('chat'))!.assistantId, source.id);
      expect(owners.last.currentAssistantId, active);
      final copy = owners.last.getById(source.id)!;
      expect(copy.systemPrompt, source.systemPrompt);
      expect(copy.temperature, source.temperature);
      expect(copy.chatModelId, source.chatModelId);
      expect(copy.customHeaders, source.customHeaders);
      expect(copy.customBody, source.customBody);
      expect(copy.defaultWorkspaceId, isNull);
      expect(copy.localToolIds, isEmpty);
      expect(copy.healthDataTypeIds, isEmpty);
      expect(copy.skillIds, isEmpty);
      expect(copy.mcpServerIds, isEmpty);
      expect(copy.avatar, isNull);
      await owners.last.updateAssistant(copy.copyWith(name: 'local only'));
      final snap = await db.first.readContextSnapshot('chat');
      final child = await db.first.createCompressedConversation(
        'chat',
        summary('copy', 'base'),
        expectedFingerprint: snap.fingerprint,
        retained: const [],
      );
      await sync(reverse: true);
      expect((await db.last.getConversation(child.id))!.assistantId, source.id);
      expect(owners.last.getById(source.id)!.name, 'local only');
      final reopened = AssistantProvider(preferences: owners.last.preferences);
      await reopened.loaded;
      expect(reopened.getById(source.id)!.name, 'local only');
      reopened.dispose();
      expect((await sync()).last.changed, isEmpty);
    },
  );

  lanTest(
    'existing different or unbound owners stay local and require a matching history',
    () async {
      final owners = await directories();
      for (final i in [0, 1]) {
        await seed(i);
        await message(i, 'base');
      }
      Future<void> setOwner(int i, String id) async {
        await owners[i].importLanAssistant(Assistant(id: id, name: id));
        final chat = (await db[i].getConversation('chat'))!;
        await db[i].putConversation(chat..assistantId = id);
      }

      await setOwner(0, 'pc');
      await message(0, 'tail');
      await sync();
      expect((await db.last.getConversation('chat'))!.assistantId, isNull);
      expect(owners.last.getById('pc'), isNull);
      expect(await db.last.getMessageIds('chat'), ['base', 'tail']);
      await setOwner(1, 'phone');
      await compress(0, summary('sync-summary', 'base'));
      await sync(reverse: true);
      expect(
        (await db.last.readContextOperations('chat')).single.summary,
        'sync-summary',
      );
      await message(0, 'left-only');
      await message(1, 'right-only');
      for (final result in await sync()) {
        expect(result.conflicts, isEmpty);
        expect(result.received, 1);
      }
      expect((await db.first.getConversation('chat'))!.assistantId, 'pc');
      expect((await db.last.getConversation('chat'))!.assistantId, 'phone');
    },
  );

  lanTest('unknown source owner never creates a floating chat', () async {
    await directories();
    await seed(0);
    final chat = (await db.first.getConversation('chat'))!;
    await db.first.putConversation(chat..assistantId = 'absent');
    await message(0, 'one');
    expect((await sync()).last.skipped, 1);
    expect(await db.last.getConversation('chat'), isNull);
  });

  lanTest(
    'compact fork of 77 syncs its own summary, chosen revision, folder and image independently',
    () async {
      final owners = await directories();
      await owners.first.importLanAssistant(
        const Assistant(id: 'owner', name: 'A'),
      );
      await db.first.putConversation(
        Conversation(id: 'chat', title: '77', assistantId: 'owner'),
      );
      final folder = await db.first.editFolder('owner', 'Research');
      await db.first.moveToFolder('owner', {'chat'}, folder);
      final image = File('${roots.first.path}/upload/test.jpg');
      await image.parent.create();
      final bytes = Uint8List(2003)..fillRange(0, 2003, 82);
      await image.writeAsBytes(bytes);
      await message(0, 'earlier');
      await compress(0, summary('old', 'earlier', body: 'only this summary'));
      await message(0, 'question', image: true);
      await db.first.putMessage(
        ChatMessage(
          id: 'reply',
          role: 'assistant',
          content: 'first',
          conversationId: 'chat',
          timestamp: anchor,
        ),
      );
      await message(0, 'later');
      final second = (await db.first.appendMessageVersion(
        messageId: 'reply',
        content: 'second',
      ))!.message;
      await db.first.appendMessageVersion(messageId: 'reply', content: 'third');
      await compress(0, summary('new', 'later', dependencies: ['old']));
      await sync();
      final preview = (await db.first.summaryForkOption('chat', second.id))!;
      expect(preview.summary, 'only this summary');
      final branch = (await db.first.forkConversationWithVersions(
        sourceId: 'chat',
        targetRevisionId: second.id,
        assistantId: 'owner',
        summaryStamp: preview.stamp,
      ))!;
      await db.first.updateConversationTitle(
        branch.id,
        '77 fork',
        DateTime.now(),
      );
      await message(1, 'phone-only');
      final results = await sync(reverse: true, pageBytes: 1);
      final here = results.last.report[branch.id]!;
      expect(here.receivedHistory, isTrue);
      expect(here.folderChanged, isTrue);
      expect(here.received.messages, 3);
      expect(here.received.versions, 2);
      expect(results.first.report[branch.id]!.sent.versions, 2);
      expect(results.first.report[branch.id]!.versionSample, isNotNull);
      expect(results.first.sentBytes, 0);
      expect((await sync()).every((r) => r.sent + r.received == 0), isTrue);
      for (final i in [0, 1]) {
        final repo = db[i];
        final original = (await repo.getConversation('chat'))!;
        final child = (await repo.getConversation(branch.id))!;
        expect(original.title, '77');
        expect(original.messageIds, contains('phone-only'));
        expect(child.title, '77 fork');
        expect(child.assistantId, 'owner');
        expect(child.messageIds, hasLength(5));
        expect(
          child.messageIds.toSet().intersection(original.messageIds.toSet()),
          isEmpty,
        );
        expect((await repo.readFolders()).folderOf(child), folder);
        final copied = await repo.getMessagesByIds(child.messageIds);
        final choice = copied.singleWhere((m) => m.content == 'second');
        expect(choice.id, isNot(second.id));
        expect(child.versionSelections[choice.groupId], choice.version);
        await repo.deleteConversation('chat');
        final state = await repo.readContextSnapshot(branch.id);
        expect(state.operations.single.summary, 'only this summary');
        final active = ContextHistory.resolve(state.messages, state.operations);
        expect(active, hasLength(3));
        expect(active.last.id, choice.id);
        final uri = active[1].parts.whereType<ImagePart>().single.uri;
        final saved = await SandboxPathResolver.managedFile(
          uri,
          contentRoot: roots[i].path,
        );
        expect(await saved!.readAsBytes(), bytes);
      }
    },
  );

  lanTest(
    'compressed fork, retained messages and rename stay separate from source',
    () async {
      await seed(0);
      await message(0, 'source');
      await message(0, 'retained');
      final snap = await db.first.readContextSnapshot('chat');
      final child = await db.first.createCompressedConversation(
        'chat',
        summary('copy', 'source'),
        expectedFingerprint: snap.fingerprint,
        retained: [snap.messages.last],
      );
      await sync();
      await db.first.updateConversationTitle(
        child.id,
        'renamed fork',
        DateTime.now(),
      );
      await db.first.putMessage(
        ChatMessage(
          id: 'child-only',
          role: 'user',
          content: 'child-only',
          conversationId: child.id,
          timestamp: DateTime.now(),
        ),
      );
      await compress(
        0,
        summary('latest', 'child-only', dependencies: [child.messageIds.first]),
        id: child.id,
      );
      final reports = await sync(reverse: true);
      expect(reports.last.skipped, 0);
      expect((await db.last.getConversation(child.id))!.title, 'renamed fork');
      expect((await db.last.getConversation('chat'))!.title, 'original');
      expect(await db.last.getMessageIds('chat'), ['source', 'retained']);
      expect(await db.last.readContextOperations('chat'), isEmpty);
      expect(
        (await db.last.getMessage('child-only'))!.conversationId,
        child.id,
      );
      final copied = await db.last.readContextOperations(child.id);
      expect(
        copied.first.compressionDetails['carriedSourceConversationId'],
        'chat',
      );
      expect(copied.map((op) => op.summary), ['copy', 'latest']);
      expect(
        await db.last.getMessageIds(child.id),
        await db.first.getMessageIds(child.id),
      );
    },
  );

  lanTest(
    'unknown rename keeps both titles for a verified common prefix only',
    () async {
      for (final i in [0, 1]) {
        await seed(i);
        await message(i, 'base');
      }
      await db.first.updateConversationTitle('chat', 'PC', DateTime.now());
      await message(0, 'tail');
      await compress(0, summary('history', 'base'));
      final reports = await sync();
      expect(reports.last.skipped, 0);
      expect(reports.first.report['chat']!.sentHistory, isTrue);
      expect(reports.last.report['chat']!.receivedHistory, isTrue);
      expect(reports.last.report['chat']!.notes, contains(SyncNote.localTitle));
      expect((await db.last.getConversation('chat'))!.title, 'original');
      expect((await db.first.getConversation('chat'))!.title, 'PC');
      expect(
        (await db.last.readContextOperations('chat')).single.summary,
        'history',
      );
      expect(await db.last.getMessageIds('chat'), ['base', 'tail']);
      expect((await sync()).first.changed, isEmpty);
    },
  );

  lanTest(
    'unrelated histories with same conversation ID cannot write a single page',
    () async {
      for (final i in [0, 1]) {
        await seed(i);
        await message(i, 'row-$i');
      }
      await db.first.updateConversationTitle('chat', 'new', DateTime.now());
      for (final result in await sync()) {
        expect(result.conflicts.keys, ['chat']);
        expect(result.changed, isEmpty);
        expect(result.received, 0);
      }
      for (final i in [0, 1]) {
        expect(await db[i].getMessageIds('chat'), ['row-$i']);
      }
    },
  );

  lanTest(
    'two offline edits of one message become selectable versions, then allow new turns',
    () async {
      await seed(0);
      await message(0, 'root');
      await sync();
      for (final i in [0, 1]) {
        await db[i].appendMessageVersion(messageId: 'root', content: 'edit-$i');
        await message(i, 'new-$i');
      }
      for (final r in await sync(pageBytes: 1)) {
        final detail = r.report['chat']!;
        expect(detail.notes, contains(SyncNote.localSelection));
        expect(detail.received.messages, 1);
        expect(detail.received.versions, 1);
        expect(detail.sent.messages, 1);
        expect(detail.sent.versions, 1);
        expect(r.report.confirmed, isTrue);
        expect(r.received, 2);
        expect(r.conflicts, isEmpty);
      }
      for (final i in [0, 1]) {
        final chat = (await db[i].getConversation('chat'))!;
        final rows = await db[i].getMessagesByIds(chat.messageIds);
        final versions = rows.where((m) => (m.groupId ?? m.id) == 'root');
        expect(
          versions.map((m) => m.content),
          unorderedEquals(['root', 'edit-0', 'edit-1']),
        );
        expect(versions.map((m) => m.version), unorderedEquals([0, 1, 2]));
        expect(
          versions
              .singleWhere((m) => m.version == chat.versionSelections['root'])
              .content,
          'edit-$i',
        );
        expect(chat.messageIds, containsAll(['new-0', 'new-1']));
      }
      final idle = await sync(reverse: true);
      for (final result in idle) {
        expect(result.changed, isEmpty);
        expect(result.report.hasActivity, isFalse);
      }
      await message(1, 'next');
      expect((await sync()).first.received, 1);
      expect(
        await db.first.getMessageIds('chat'),
        await db.last.getMessageIds('chat'),
      );
    },
  );

  lanTest('two local deletions do not return or block the next turn', () async {
    await seed(0);
    for (final id in ['first', 'second', 'third']) {
      await message(0, id);
    }
    await sync();
    await db.first.deleteMessage('first');
    await db.last.deleteMessage('second');
    await message(0, 'new-a');
    await message(1, 'new-b');
    await sync();
    await sync(reverse: true);
    expect(await db.first.getMessageIds('chat'), [
      'second',
      'third',
      'new-a',
      'new-b',
    ]);
    expect(await db.last.getMessageIds('chat'), [
      'first',
      'third',
      'new-a',
      'new-b',
    ]);
  });

  lanTest(
    'one deletion does not hide a concurrent edit or newer messages in the same report',
    () async {
      await seed(0);
      await message(0, 'retired');
      await message(0, 'changed');
      await sync();
      await db.first.deleteMessage('retired');
      for (final side in [0, 1]) {
        final previous = (await db[side].getMessage('changed'))!;
        await db[side].updateMessage(
          previous.copyWith(parts: [TextPart('edit-$side')]),
        );
        await message(side, 'added-$side');
      }
      for (final result in await sync()) {
        final detail = result.report['chat']!;
        expect(
          detail.notes,
          containsAll([SyncNote.revisionHeld, SyncNote.deletionProtected]),
        );
        expect(result.report.changedCount, 1);
        expect(result.report.attentionCount, 1);
        expect(detail.received.messages, 1);
        expect(detail.sent.messages, 1);
      }
    },
  );

  lanTest(
    'idle rounds and recurring holds retain the last useful transfer until the history limit',
    () async {
      await seed(0);
      await message(0, 'first');
      final history = LanReportHistory();
      final transfer = (await sync()).last.report;
      history.add(transfer);
      history.add((await sync()).last.report);
      expect(history.rounds, [transfer]);
      await db.first.setConversationArchive({
        'chat',
      }, anchor.millisecondsSinceEpoch);
      for (var i = 0; i < 3; i++) {
        history.add((await sync()).last.report);
      }
      expect(history.rounds.length, 2);
      expect(history.rounds.last, same(transfer));
      expect(history.latest!['chat']!.notes, contains(SyncNote.peerPaused));
      await db.first.setConversationArchive({'chat'}, null);
      for (var i = 0; i < LanReportHistory.limit; i++) {
        await message(0, 'fresh-$i');
        history.add((await sync()).last.report);
      }
      expect(history.rounds, hasLength(LanReportHistory.limit));
      expect(history.rounds, isNot(contains(transfer)));
      history.clear();
      expect(history.latest, isNull);
    },
  );

  lanTest('competing operations never override the other history', () async {
    await seed(0);
    await message(0, 'shared');
    await sync();
    for (final i in [0, 1]) {
      await compress(i, summary('op-$i', 'shared'));
      await message(i, 'independent-$i');
    }
    for (final r in await sync()) {
      expect(r.partial, contains('chat'));
      expect(r.received, 1);
    }
    for (final i in [0, 1]) {
      expect((await db[i].readContextOperations('chat')).single.id, 'op-$i');
    }
  });

  lanTest(
    '431 rows, 1 active summary and 66 originals after reconnect with attachments',
    () async {
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = FakePathProviderPlatform(roots.last.path);
      addTearDown(() => PathProviderPlatform.instance = old);
      await seed(0);
      final image = File('${roots.first.path}/upload/test.jpg');
      await image.parent.create(recursive: true);
      await image.writeAsBytes(Uint8List(49152)..fillRange(0, 49152, 83));
      // Seed a long history through the normal transaction owner.
      await db.first.genUiStates.transaction(() async {
        for (var i = 0; i < 431; i++) {
          await message(0, 'id-$i', image: i == 21);
        }
      });
      await compress(0, summary('old', 'id-0'));
      await sync();
      final service = ChatService(
        existingRepository: db.last,
        safeLaunch: true,
      );
      await service.init();
      addTearDown(service.close);
      final controller = ChatController(chatService: service);
      addTearDown(controller.dispose);
      await controller.setCurrentConversationAndLoad(
        service.getConversation('chat'),
      );
      expect(
        (await service.loadContextMessageCounts('chat', limit: 1024)).messages,
        430,
      );
      final body = 'long summary ' * 14000;
      final groups = [for (var i = 1; i < 365; i++) 'id-$i'];
      await compress(
        0,
        ContextOperation(
          id: 'latest',
          kind: ContextOperationKind.compress,
          createdAt: DateTime.utc(2026, 12, 27),
          anchorGroupId: groups.last,
          appliedAfterGroupId: 'id-430',
          sourceGroups: groups,
          dependencies: const ['old'],
          summary: body,
          originalSummary: body,
          compressionDetails: {
            'sourceRevisionIds': groups,
            'envelope': 'history-v1',
          },
        ),
      );
      await db.first.updateConversationTitle(
        'chat',
        'renamed after compression',
        DateTime.now(),
      );
      String? visibleAtNotification;
      service.addListener(() {
        if (service.isPublishingLanChange('chat')) {
          visibleAtNotification = service
              .contextOperationsFor('chat')
              .lastOrNull
              ?.id;
        }
      });
      final report = await sync(receiver: service, reverse: true);
      expect(visibleAtNotification, 'latest');
      expect(report.last.receivedBytes, 0);
      expect(report.last.received, 0);
      expect(report.last.changed, {'chat'});
      final counts = await service.loadContextMessageCounts(
        'chat',
        limit: 1024,
      );
      expect(counts, (stored: 431, messages: 66, summaries: 1));
      expect((await service.loadContextOperations('chat')).last.summary, body);
      expect(
        (await db.last.getConversation('chat'))!.title,
        'renamed after compression',
      );
      final effective = await db.last.getEffectiveContextMessages(
        'chat',
        limit: 1024,
      );
      expect(effective.map((m) => m.id), [
        'context-summary:latest',
        for (var i = 365; i < 431; i++) 'id-$i',
      ]);
      expect((await sync(receiver: service)).last.changed, isEmpty);
    },
  );

  lanTest(
    'foreign message ID blocks all pages but unrelated chats still progress',
    () async {
      await seed(0);
      await message(0, 'first-page');
      await message(0, 'foreign');
      await db.last.putConversation(
        Conversation(
          id: 'other',
          title: 'original',
          createdAt: anchor,
          updatedAt: anchor,
        ),
      );
      await db.last.putMessage(
        ChatMessage(
          id: 'foreign',
          conversationId: 'other',
          role: 'user',
          timestamp: anchor,
          content: 'stay',
        ),
      );
      await db.first.putConversation(
        Conversation(
          id: 'ok',
          title: 'independent',
          createdAt: anchor,
          updatedAt: anchor,
        ),
      );
      final report = await sync(pageBytes: 1);
      expect(report.last.conflicts.keys, containsAll(['chat', 'other']));
      expect(await db.last.getConversation('chat'), isNull);
      expect(await db.last.getMessage('first-page'), isNull);
      expect((await db.last.getMessage('foreign'))!.conversationId, 'other');
      expect(await db.last.getConversation('ok'), isNotNull);
    },
  );

  lanTest(
    'legacy merge IDs remain local and new dependencies follow them',
    () async {
      for (final i in [0, 1]) {
        await seed(i);
        await message(i, 'a');
        await message(i, 'b');
        await compress(i, summary('copy-$i', 'a', body: 'identical'));
      }
      await compress(0, summary('later', 'b', dependencies: ['copy-0']));
      final round = await sync(reverse: true);
      expect(round.last.skipped, 0);
      final saved = await db.last.readContextOperations('chat');
      expect(saved.first.id, 'copy-1');
      expect(saved.last.dependencies, ['copy-1']);
      expect((await sync()).first.changed, isEmpty);
      await db.last.changeContextOperation(
        'chat',
        'copy-1',
        includeDependents: true,
        expectedState: ContextHistory.operationsFingerprint(saved),
      );
      await sync();
      final original = await db.first.readContextOperations('chat');
      expect(original.first.id, 'copy-0');
      expect(original.every((op) => op.revoked), isTrue);
    },
  );

  lanTest(
    'compression concurrent with edit of covered source is isolated',
    () async {
      await seed(0);
      await message(0, 'input');
      await sync();
      await compress(0, summary('stale', 'input'));
      final old = (await db.last.getMessage('input'))!;
      await db.last.updateMessage(
        old.copyWith(parts: const [TextPart('edited')]),
      );
      final results = await sync(reverse: true);
      for (final report in results) {
        expect(report.partial, contains('chat'));
        expect(report.changed, isEmpty);
      }
      expect(await db.last.readContextOperations('chat'), isEmpty);
      expect((await db.first.getMessage('input'))!.content, 'input');
      expect((await db.last.getMessage('input'))!.content, 'edited');
    },
  );

  lanTest('a local delete is neither propagated nor silently undone', () async {
    await seed(0);
    await message(0, 'base');
    await sync();
    await db[1].deleteConversation('chat');
    final report = await sync();
    expect(report.last.report['chat']!.notes, {SyncNote.deleted});
    expect(report.first.report['chat']!.notes, {SyncNote.peerSkipped});
    expect(report[0].skipped, 1);
    expect(await db[1].getConversation('chat'), isNull);
    expect(await db[0].getMessageIds('chat'), ['base']);
  });
  lanTest(
    'attachment consent, mid-file interruption and byte resume',
    () async {
      await seed(0);
      final file = File('${roots[0].path}/upload/test.jpg');
      await file.parent.create();
      const size = 3 * 1024 * 1024 + 13;
      await file.writeAsBytes(Uint8List(size)..fillRange(0, size, 42));
      await message(0, 'image', image: true);
      final excluded = await sync(files: false);
      expect(excluded.first.report['chat']!.notes, {SyncNote.filesDisabled});
      expect(excluded.last.report['chat']!.notes, {SyncNote.peerSkipped});
      expect(excluded.first.skipped, 1);
      expect(excluded.first.sentBytes, 0);
      expect(await db[1].getConversation('chat'), isNull);
      final ongoing = <ChatSyncResult>[];
      await expectLater(
        sync(stopFile: true, capture: ongoing),
        throwsA(anything),
      );
      for (final result in ongoing) {
        final receipt = result.report;
        expect(receipt.interrupted, isTrue);
        expect(receipt.changedCount, 0);
        expect(receipt.sent + receipt.received, 0);
        expect(receipt['chat']!.notes, contains(SyncNote.interrupted));
      }
      expect(ongoing.last.report['chat']!.receivedBytes, 262144);
      expect(await db[1].getConversation('chat'), isNull);
      final retry = await sync(reverse: true);
      expect(retry.first.sentBytes, size - 262144);
      expect(retry.last.receivedBytes, size - 262144);
      expect(retry.last.report['chat']!.receivedBytes, size - 262144);
      expect(retry.first.report['chat']!.sentBytes, size - 262144);
      final restored = await db[1].getMessage('image');
      expect(restored!.parts.whereType<ImagePart>(), hasLength(1));
      final uri = restored.parts.whereType<ImagePart>().single.uri;
      final saved = await SandboxPathResolver.managedFile(
        uri,
        contentRoot: roots[1].path,
      );
      // History travels in the opposite direction from the missing file.
      await compress(1, summary('compressed-image', 'image'));
      await saved!.delete();
      final repair = await sync();
      expect(repair.last.receivedBytes, size);
      expect(repair.last.received, 0);
      expect(repair.first.report.sent, 0);
      expect(repair.last.report.received, 0);
      expect(repair.first.report['chat']!.sent.repairs, 1);
      expect(repair.last.report['chat']!.received.repairs, 1);
      expect(
        (await db.first.readContextOperations('chat')).single.summary,
        'compressed-image',
      );
      expect(await saved.length(), size);
      expect((await sync()).first.sentBytes, 0);
    },
  );

  lanTest(
    'Test 02 peers never get unreadable quota notices or late archives',
    () async {
      await seed(0);
      const notice = ProviderQuotaErrorPart(providerName: 'test', raw: 'quota');
      await db.first.putMessage(
        ChatMessage(
          id: 'quota',
          conversationId: 'chat',
          role: 'assistant',
          timestamp: anchor,
          parts: const [notice],
        ),
      );
      expect((await db.first.getMessage('quota'))!.parts.single, notice);
      await db.first.putConversation(
        Conversation(id: 'hidden', title: 'private'),
      );
      final invite = Completer<String>();
      final server = LanChatSync(
        repository: db.first,
        root: roots.first,
        cache: Directory('${roots.first.path}/cache'),
        includeFiles: false,
      );
      final legacy = LanChannel();
      addTearDown(server.close);
      addTearDown(legacy.close);
      Future<void> connect() async {
        await legacy.run<void>(
          join: ChatInvite.parse(await invite.future),
          onInvite: (_) => fail('Unexpected invite'),
          exchange: () async {
            final capabilities = await legacy.swap('hello', {
              'version': 2,
              'id': await db.last.lanGeneration(),
              'files': false,
            });
            expect(capabilities['quotaErrors'], isTrue);
            await legacy.read('ready');
            // Both indexes are complete, but no titles have been sent yet.
            await db.first.setConversationArchive({
              'hidden',
            }, anchor.millisecondsSinceEpoch);
            await legacy.send('ready');
            final rows = (await legacy.read('chats'))['rows'] as List;
            expect(
              rows,
              unorderedEquals([
                {'id': 'chat', 'skip': true, 'busy': true},
                {'id': 'hidden', 'skip': true, 'paused': true},
              ]),
            );
            expect((await legacy.read('chats'))['rows'], isEmpty);
            await legacy.send('chats', {'rows': []});
            await legacy.swap('done', {'count': 2});
          },
        );
      }

      await Future.wait<void>([
        server
            .run(host: ip, onInvite: invite.complete)
            .then((r) => expect(r.skipped, 1)),
        connect(),
      ]);
      expect((await sync()).last.received, 1);
      expect((await db.last.getMessage('quota'))!.parts.single, notice);
      expect(await db.last.getConversation('hidden'), isNull);
    },
  );

  lanTest('database reset invalidates old delivery records', () async {
    await seed(0);
    await message(0, 'a');
    await sync();
    final gen = await db[1].lanGeneration();
    final peer = await db[0].lanGeneration();
    expect(await db[1].lanAgreement(peer, 'chat'), isNotEmpty);
    await db[1].clearAllData();
    expect(await db[1].lanGeneration(), isNot(gen));
    expect(await db[1].lanAgreement(peer, 'chat'), isEmpty);
    await expectLater(
      db[1].rememberLanAgreement(gen, peer, 'chat', {}),
      throwsStateError,
    );
  });

  test(
    'no device generation or per-peer receipts in portable databases',
    () async {
      await start();
      final database = AppDatabase.open(file: File('${temp.path}/portable.db'));
      addTearDown(database.close);
      final repo = ChatDatabaseRepository(database);
      final generation = await repo.lanGeneration();
      await repo.putConversation(Conversation(id: 'chat', title: 'portable'));
      await repo.rememberLanAgreement(generation, 'peer', 'chat', {
        '@': 'hash',
      });
      await BackupPortability.sanitizeDatabase(database);
      expect(await repo.lanAgreement('peer', 'chat'), isEmpty);
      expect(await repo.lanGeneration(), isNot(generation));
    },
  );

  lanTest('open chat refreshes after transfer without restarting', () async {
    final old = PathProviderPlatform.instance;
    PathProviderPlatform.instance = FakePathProviderPlatform(roots[1].path);
    addTearDown(() => PathProviderPlatform.instance = old);
    await seed(0);
    await message(0, 'before');
    await sync();
    final service = ChatService(existingRepository: db[1], safeLaunch: true);
    await service.init();
    addTearDown(service.close);
    final controller = ChatController(chatService: service);
    addTearDown(controller.dispose);
    await controller.setCurrentConversationAndLoad(
      service.getConversation('chat'),
    );
    expect(controller.messages.single.id, 'before');
    final changed = Completer<void>();
    controller.addListener(() {
      if (controller.messages.length == 2 && !changed.isCompleted) {
        changed.complete();
      }
    });
    await message(0, 'after');
    await sync(receiver: service);
    await changed.future.timeout(const Duration(seconds: 5));
    expect(controller.messages.map((m) => m.id), ['before', 'after']);
    String? marker;
    service.addListener(() {
      if (service.isPublishingLanChange('chat')) {
        marker = service.contextOperationsFor('chat').lastOrNull?.summary;
      }
    });
    await compress(0, summary('live', 'before'));
    final historyOnly = await sync(receiver: service);
    expect(historyOnly.last.received, 0);
    expect(marker, 'live');
    // The last page may finish just as the user hides the open chat.
    final hiding = service.archiveConversations(['chat']);
    await service.refreshLanChats({'chat'});
    expect(await hiding, 1);
    expect(controller.currentConversation, isNull);
    expect(service.getCompleteConversation('chat'), isNull);
    expect(service.getArchivedConversations().single.id, 'chat');
    expect(
      await service.restoreArchivedConversation(
        service.getArchivedConversations().single,
      ),
      1,
    );
    expect(service.getCompleteConversation('chat'), isNotNull);
    expect(controller.currentConversation, isNull);
  });

  testWidgets(
    'real round details fit a narrow phone and a desktop dialog',
    (tester) async {
      final receipt = await tester.runAsync(() async {
        final addresses = (await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        )).expand((i) => i.addresses).where(isLanAddress);
        if (addresses.isEmpty) return null;
        ip = addresses.first;
        await start();
        await seed(0);
        await message(0, 'user');
        await db.first.appendMessageVersion(
          messageId: 'user',
          content: 'new version',
        );
        return (await sync(pageBytes: 1)).last.report;
      });
      if (receipt == null) {
        markTestSkipped('No private IPv4 interface');
        return;
      }
      expect(receipt['chat']!.received.messages, 1);
      expect(receipt['chat']!.received.versions, 1);
      final mobile = defaultTargetPlatform == TargetPlatform.android;
      tester.view.physicalSize = mobile
          ? const Size(340, 610)
          : const Size(1024, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ChangeNotifierProvider<ChatService>(
          create: (_) => _ReceiptChat(),
          child: MaterialApp(
            locale: const Locale('zh'),
            theme: mobile ? ThemeData.light() : ThemeData.dark(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.4)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showLanReports(context, manual: receipt),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), mobile ? findsNothing : findsOneWidget);
      expect(find.text('77'), findsOneWidget);
      await tester.ensureVisible(find.text('77'));
      await tester.tap(find.text('77'));
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(tester.element(find.text('77')))!;
      expect(find.textContaining(l.lanReportVersions), findsOneWidget);
      expect(find.text(l.lanReportViewVersions), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  lanTest('a lost final receipt never resends committed rows', () async {
    await seed(0);
    await message(0, 'one');
    await sync();
    await message(0, 'two');
    await db[1].updateConversationTitle(
      'chat',
      'changed',
      anchor.add(const Duration(seconds: 1)),
    );
    final attempts = <ChatSyncResult>[];
    await expectLater(
      sync(dropConfirmation: true, capture: attempts),
      throwsA(anything),
    );
    expect(attempts.last.report.interrupted, isTrue);
    expect(attempts.first.report['chat']!.sent.messages, 1);
    expect(attempts.last.report['chat']!.received.messages, 1);
    expect(attempts.last.report['chat']!.awaitingAck, 0);
    final retry = await sync(reverse: true);
    for (final report in retry) {
      expect(report.sent + report.received, 0);
      expect(report.skipped, 0);
    }
    for (final repo in db) {
      expect((await repo.getAllConversations()).single.title, 'changed');
      expect(await repo.getMessageIds('chat'), ['one', 'two']);
    }
  });

  lanTest('a streaming revision holds its whole conversation back', () async {
    await seed(0);
    await message(0, 'one');
    final partial = ChatMessage(
      id: 'two',
      conversationId: 'chat',
      role: 'assistant',
      timestamp: anchor,
      content: 'partial',
      isStreaming: true,
    );
    await db[0].putMessage(partial);
    final held = await sync();
    expect(held.first.report['chat']!.notes, {SyncNote.busy});
    expect(held.last.report['chat']!.notes, {SyncNote.peerSkipped});
    expect(held[0].skipped, 1);
    expect(await db[1].getConversation('chat'), isNull);
    await db[0].updateMessage(
      partial.copyWith(isStreaming: false, parts: [const TextPart('final')]),
    );
    final done = await sync();
    expect(done[1].received, 2);
    expect((await db[1].getMessage('two'))!.content, 'final');
  });

  lanTest('wrong pairing token rejects the client', () async {
    await seed(0);
    await message(0, 'base');
    await expectLater(sync(badToken: true), throwsA(anything));
    expect(await db[1].getConversation('chat'), isNull);
  });

  lanTest('wrong certificate pin never starts an exchange', () async {
    await seed(0);
    await message(0, 'base');
    await expectLater(sync(badPin: true), throwsA(anything));
    expect(await db[1].getConversation('chat'), isNull);
  });
}
