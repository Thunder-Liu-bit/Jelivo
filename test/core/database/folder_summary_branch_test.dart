import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:Kelivo/core/database/chat_database_repository.dart';
import 'package:Kelivo/core/services/chat/chat_service.dart';
import 'package:Kelivo/core/models/conversation.dart';
import 'package:Kelivo/core/models/conversation_location.dart';
import 'package:Kelivo/core/models/quote_ref.dart';
import 'package:Kelivo/core/models/conversation_folder.dart';
import 'package:Kelivo/core/models/context_operation.dart';
import 'package:Kelivo/core/models/chat_message.dart';
import 'package:Kelivo/core/models/composer_draft.dart';
import 'package:Kelivo/core/models/message_part.dart';

class _FakePathProviderPlatform extends PathProviderPlatform {
  _FakePathProviderPlatform(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getApplicationCachePath() async => '$path/cache';

  @override
  Future<String?> getTemporaryPath() async => '$path/tmp';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late PathProviderPlatform previousPathProvider;
  late ChatDatabaseRepository repository;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('jelivo_folder_branch_');
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProviderPlatform(directory.path);
    repository = ChatDatabaseRepository.open(
      file: File('${directory.path}/kelivo.db'),
    );
    await repository.ensureReady();
  });

  tearDown(() async {
    PathProviderPlatform.instance = previousPathProvider;
    await repository.close();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  Future<ChatService> open() async {
    final chat = ChatService(existingRepository: repository);
    await chat.init();
    return chat;
  }

  Future<ChatService> restart(ChatService chat) async {
    await chat.close();
    await repository.close();
    repository = ChatDatabaseRepository.open(
      file: File('${directory.path}/kelivo.db'),
    );
    await repository.ensureReady();
    return open();
  }

  test(
    'ordinary and folder drafts survive restart in independent slots',
    () async {
      var chat = await open();
      final work = await chat.editFolder('a', 'Work');
      final travel = await chat.editFolder('a', 'Travel');
      final plain = await chat.createDraftConversation(
        assistantId: 'a',
        reuseNewEntry: true,
      );
      void type(Conversation c, String text) {
        chat.composerDrafts!.setInput(c.id, ComposerDraftInput(text: text));
      }

      type(plain, 'plain');
      final a = (await chat.startFolderChat(FolderStart.create('a', work)))!;
      expect(
        (await chat.startFolderChat(FolderStart.create('a', work)))!.id,
        a.id,
      );
      type(a, 'unfinished');
      final b = (await chat.startFolderChat(FolderStart.create('a', travel)))!;
      type(b, 'route');
      final c = (await chat.startFolderChat(FolderStart.create('a', work)))!;
      type(c, 'other task');
      expect({plain.id, a.id, b.id, c.id}, hasLength(4));
      expect(await repository.getConversationCount(), 0);
      expect((await repository.readFolders()).links, isEmpty);
      await chat.composerDrafts!.flush();
      chat = await restart(chat);
      addTearDown(chat.close);
      expect(
        chat.folderDraftsFor('a').map((c) => c.id),
        unorderedEquals([a.id, b.id, c.id]),
      );
      expect(chat.composerDrafts!.newEntry('a')!.id, plain.id);
      final store = chat.composerDrafts!;
      expect(await store.folderDraftPreviews([a.id, b.id, c.id, plain.id]), {
        a.id: 'unfinished',
        b.id: 'route',
        c.id: 'other task',
      });
      expect(store.peek(b.id), isNull);
      expect(await chat.startFolderChat(FolderStart.resume('b', a.id)), isNull);
      for (final item in [
        (a, work, 'unfinished'),
        (b, travel, 'route'),
        (c, work, 'other task'),
      ]) {
        final restored = (await chat.startFolderChat(
          FolderStart.resume('a', item.$1.id),
        ))!;
        expect(restored.id, item.$1.id);
        expect(chat.pendingFolder(restored.id), item.$2);
        expect(
          (await chat.composerDrafts!.load(restored.id)).compose.text,
          item.$3,
        );
      }
      await chat.composerDrafts!.clearFolderTarget(b.id);
      expect(chat.pendingFolder(b.id), isEmpty);
      expect(chat.composerDrafts!.newEntry('a')!.id, plain.id);
      await chat.addMessage(
        conversationId: b.id,
        role: 'user',
        content: 'route',
      );
      expect(chat.folders.folderOf(b), isNull);
      await chat.addMessage(
        conversationId: a.id,
        role: 'assistant',
        content: 'preset',
      );
      expect(chat.folders.folderOf(a), work);
      await chat.moveToFolder('a', {a.id}, travel);
      await chat.addMessage(conversationId: a.id, role: 'user', content: 'new');
      expect(chat.folders.folderOf(a), travel);
      expect(chat.folderDraftsFor('a').map((c) => c.id), [c.id]);
      expect((await chat.composerDrafts!.load(plain.id)).compose.text, 'plain');
    },
  );

  test(
    'cancelling or moving an untouched slot leaves no durable blank entries',
    () async {
      final chat = await open();
      final folder = await chat.editFolder('a', 'Work');
      final store = chat.composerDrafts!;
      Future<Conversation> create() async =>
          (await chat.startFolderChat(FolderStart.create('a', folder)))!;
      final cancelled = await create();
      await store.flush();
      await store.clearFolderTarget(cancelled.id);
      final moved = await create();
      expect(moved.id, isNot(cancelled.id));
      await store.flush();
      expect(
        await chat.moveConversationToAssistant(
          conversationId: moved.id,
          assistantId: 'b',
        ),
        isTrue,
      );
      final kept = await create();
      await store.clearFolderTarget(kept.id);
      store.setInput(
        kept.id,
        const ComposerDraftInput(text: 'keep this unfiled'),
      );
      await store.flush();
      final restarted = await restart(chat);
      addTearDown(restarted.close);
      final restored = restarted.composerDrafts!;
      expect(restored.isNewEntry(cancelled.id), isFalse);
      expect(restored.isNewEntry(moved.id), isFalse);
      expect(restored.folderTarget(kept.id), isEmpty);
      expect((await restored.load(kept.id)).compose.text, 'keep this unfiled');
      expect(await repository.getConversationCount(), 0);
    },
  );

  test(
    'real first send commits the folder with the message, keeps later typing and survives restart',
    () async {
      final chat = await open();
      final folder = await chat.editFolder('a', 'Work');
      final plain = await chat.createDraftConversation(
        assistantId: 'a',
        reuseNewEntry: true,
      );
      final store = chat.composerDrafts!;
      store.setInput(plain.id, const ComposerDraftInput(text: 'unrelated'));
      final draft = (await chat.startFolderChat(
        FolderStart.create('a', folder),
      ))!;
      await store.load(draft.id);
      final ref = await store.beginSubmission(
        draft.id,
        const ComposerDraftInput(text: 'first'),
      );
      store.setInput(draft.id, const ComposerDraftInput(text: 'next'));
      expect((await repository.readFolders()).links, isEmpty);
      final sent = await chat.beginSendGeneration(
        conversationId: draft.id,
        userParts: [TextPart('first')],
        modelId: 'm',
        providerId: 'p',
        draftSubmission: ref,
      );
      expect(sent.userMessage!.id, ref.id);
      expect(chat.folders.folderOf(sent.conversation), folder);
      expect(chat.pendingFolder(draft.id), isNull);
      await store.finishSubmission(ref);
      store.submissionIdle(draft.id);
      expect(chat.folderDraftsFor('a'), isEmpty);
      await store.flush();
      final restarted = await restart(chat);
      addTearDown(restarted.close);
      final saved = restarted.getConversation(draft.id)!;
      expect(restarted.folders.folderOf(saved), folder);
      expect((await repository.readFolders()).links.keys, [saved.id]);
      expect(restarted.folderDraftsFor('a'), isEmpty);
      final restored = restarted.composerDrafts!;
      expect((await restored.load(saved.id)).compose.text, 'next');
      expect(restored.newEntry('a')!.id, plain.id);
      expect((await restored.load(plain.id)).compose.text, 'unrelated');
    },
  );

  test(
    'lost folder and assistant switch never re-create or steal a slot',
    () async {
      final chat = await open();
      addTearDown(chat.close);
      final other = await chat.createDraftConversation(
        assistantId: 'b',
        reuseNewEntry: true,
      );
      chat.composerDrafts!.setInput(
        other.id,
        const ComposerDraftInput(text: 'other'),
      );
      final folder = await chat.editFolder('a', 'Original');
      final draft = (await chat.startFolderChat(
        FolderStart.create('a', folder),
      ))!;
      chat.composerDrafts!.setInput(
        draft.id,
        const ComposerDraftInput(text: 'moved'),
      );
      expect(
        await chat.moveConversationToAssistant(
          conversationId: draft.id,
          assistantId: 'b',
        ),
        isTrue,
      );
      expect(chat.composerDrafts!.newEntry('b')!.id, other.id);
      expect(chat.folderDraftsFor('b').single.id, draft.id);
      await chat.addMessage(
        conversationId: draft.id,
        role: 'user',
        content: 'moved',
      );
      expect(chat.folders.folderOf(chat.getConversation(draft.id)!), isNull);
      final race = (await chat.startFolderChat(
        FolderStart.create('a', folder),
      ))!;
      // Simulate a received remote deletion before the sidebar has refreshed.
      await repository.editFolder('a', null, id: folder);
      await chat.addMessage(
        conversationId: race.id,
        role: 'user',
        content: 'still safe',
      );
      expect(chat.folders.folderOf(race), isNull);
      final state = await repository.readFolders();
      expect(state.definitions[folder]!.value, isNull);
      expect(state.links, isEmpty);
      expect(
        await chat.startFolderChat(FolderStart.create('a', folder)),
        isNull,
      );
    },
  );

  test(
    'links resolve exact revisions, excluding drafts, temporary chats and other owners',
    () async {
      final chat = await open();
      addTearDown(chat.close);
      final a = await chat.createConversation(title: '77', assistantId: 'a');
      final b = await chat.createConversation(title: '77', assistantId: 'b');
      final r = await chat.addMessage(
        conversationId: a.id,
        role: 'assistant',
        content: 'first',
      );
      final link = ConversationLocation.forIds(a.id, r.id)!;
      await chat.appendMessageVersion(messageId: r.id, content: 'second');
      expect(await chat.hasLocation(link), isTrue);
      expect(
        await chat.hasLocation(ConversationLocation.forIds(b.id, r.id)!),
        isFalse,
      );
      expect(
        await chat.hasLocation(ConversationLocation.forIds(a.id, 'missing')!),
        isFalse,
      );
      expect(
        await chat.hasLocation(ConversationLocation.forIds('missing')!),
        isFalse,
      );
      await chat.archiveConversations({a.id});
      expect(await chat.hasLocation(link), isFalse);
      expect(await chat.hasLocation(link, allowArchived: true), isTrue);
      expect(chat.isArchived(a.id), isTrue);
      for (final temp in [false, true]) {
        final draft = await chat.createDraftConversation(
          assistantId: 'a',
          temporary: temp,
        );
        expect(
          await chat.hasLocation(ConversationLocation.forIds(draft.id)!),
          isFalse,
        );
      }
    },
  );

  Future<String> seed() async {
    final now = DateTime.utc(2026, 12, 15);
    ChatMessage row(String id, String role, {String? group, int version = 0}) =>
        ChatMessage(
          id: id,
          conversationId: 'source',
          content: id,
          role: role,
          groupId: group ?? id,
          version: version,
          timestamp: now,
          quotes: id == 'r1'
              ? [
                  QuoteRef(
                    id: 'quote',
                    messageId: 'q',
                    start: 0,
                    end: 1,
                    text: 'q',
                    model: null,
                    createdAt: now,
                  ),
                ]
              : const [],
        );
    final rows = [
      row('before', 'user'),
      row('q', 'user'),
      row('r0', 'assistant', group: 'r'),
      row('after', 'user'),
      row('r1', 'assistant', group: 'r', version: 1),
      row('r2', 'assistant', group: 'r', version: 2),
    ];
    await repository.putMigrationBatch(
      conversations: [
        Conversation(
          id: 'source',
          title: '77',
          assistantId: 'a',
          messageIds: rows.map((r) => r.id).toList(),
          versionSelections: const {'r': 2},
        ),
      ],
      messages: [
        for (var i = 0; i < rows.length; i++)
          (message: rows[i], messageOrder: i),
      ],
      toolEventsByMessageId: const {},
      geminiSignaturesByMessageId: const {},
    );
    final folder = await repository.editFolder('a', 'Research');
    await repository.moveToFolder('a', {'source'}, folder);
    return folder;
  }

  Future<void> summary(
    String id,
    String anchor, {
    List<String> dependencies = const [],
  }) async {
    final state = await repository.readContextSnapshot('source');
    await repository.appendContextOperation(
      'source',
      ContextOperation(
        id: id,
        kind: ContextOperationKind.compress,
        createdAt: DateTime.utc(2026, 12, id == 'old' ? 22 : 27),
        anchorGroupId: anchor,
        appliedAfterGroupId: anchor,
        sourceGroups: [anchor],
        dependencies: dependencies,
        summary: 'summary $id',
        originalSummary: 'summary $id',
        compressionDetails: {
          'sourceRevisionIds': [anchor == 'r' ? 'r2' : anchor],
        },
      ),
      expectedFingerprint: state.fingerprint,
    );
  }

  test(
    'compact branch keeps the cut group, never a later summary or tail',
    () async {
      final folder = await seed();
      expect(await repository.summaryForkOption('source', 'r1'), isNull);
      await summary('old', 'before');
      await summary('new', 'after', dependencies: ['old']);
      expect(await repository.summaryForkOption('source', 'before'), isNull);
      final opt = (await repository.summaryForkOption('source', 'r1'))!;
      expect(opt.summary, 'summary old');
      final branch = (await repository.forkConversationWithVersions(
        sourceId: 'source',
        targetRevisionId: 'r1',
        assistantId: 'a',
        preserveVersions: false,
        summaryStamp: opt.stamp,
      ))!;
      final messages = await repository.getMessagesRange(
        branch.id,
        start: 0,
        limit: 20,
      );
      expect(messages.map((m) => m.content), [
        'summary old',
        'q',
        'r0',
        'r1',
        'r2',
      ]);
      expect(messages.map((m) => m.version), [0, 0, 0, 1, 2]);
      expect(branch.versionSelections[messages.last.groupId], 1);
      expect(messages[3].quotes.single.messageId, messages[1].id);
      expect(
        messages.map((m) => m.id),
        isNot(contains(anyOf('r1', 'q', 'r0'))),
      );
      final op = (await repository.readContextOperations(branch.id)).single;
      expect(op.keepUserMessages, 1);
      expect(op.sourceGroups, [messages.first.id]);
      expect(op.compressionDetails['sourceRevisionIds'], isEmpty);
      expect((await repository.readFolders()).folderOf(branch), folder);
      expect(
        (await repository.getConversation('source'))!.versionSelections['r'],
        2,
      );
      await repository.deleteConversation('source');
      final snapshot = await repository.readContextSnapshot(branch.id);
      final context = ContextHistory.resolve(
        snapshot.messages,
        snapshot.operations,
      );
      expect(context.last.content, 'r1');
      expect(context.where((m) => m.id == op.summaryMessageId), hasLength(1));
      expect((await repository.readFolders()).folderOf(branch), folder);
    },
  );

  test(
    'the retained user count follows the clicked version, not the active one',
    () async {
      await seed();
      await summary('old', 'before');
      final empty = (await repository.appendMessageVersion(
        messageId: 'q',
        content: '  ',
      ))!.message;
      Future<int> retained(String at) async {
        final option = (await repository.summaryForkOption('source', at))!;
        final branch = (await repository.forkConversationWithVersions(
          sourceId: 'source',
          targetRevisionId: at,
          assistantId: 'a',
          summaryStamp: option.stamp,
        ))!;
        return (await repository.readContextOperations(
          branch.id,
        )).single.keepUserMessages;
      }

      expect(await retained('q'), 1);
      expect(await retained(empty.id), 0);
    },
  );

  test(
    'compact preview rejects modified, revoked, busy and archived sources',
    () async {
      await seed();
      await summary('old', 'before');
      Future<SummaryForkOption?> check() =>
          repository.summaryForkOption('source', 'r1');
      final opt = (await check())!;
      Future<Conversation?> copy() => repository.forkConversationWithVersions(
        sourceId: 'source',
        targetRevisionId: 'r1',
        assistantId: 'a',
        summaryStamp: opt.stamp,
      );
      await repository.updateMessageFields(
        'r0',
        content: 'changed after preview',
      );
      await expectLater(copy(), throwsStateError);
      await repository.updateMessageFields('r0', isStreaming: true);
      await expectLater(check(), throwsStateError);
      await repository.updateMessageFields('r0', isStreaming: false);
      await repository.setConversationArchive({
        'source',
      }, DateTime.now().millisecondsSinceEpoch);
      await expectLater(check(), throwsStateError);
      await repository.setConversationArchive({'source'}, null);
      final ops = await repository.readContextOperations('source');
      await repository.changeContextOperation(
        'source',
        'old',
        includeDependents: true,
        expectedState: ContextHistory.operationsFingerprint(ops),
      );
      expect(await check(), isNull);
      await expectLater(copy(), throwsStateError);
      expect(await repository.getConversationCount(), 1);
    },
  );

  test(
    'copies, selected messages, full branches and continuations inherit independently',
    () async {
      final folder = await seed();
      await summary('old', 'before');
      final chat = await open();
      addTearDown(chat.close);
      final copy = (await chat.duplicateConversation('source'))!;
      final full = await chat.forkConversationAtRevision(
        sourceConversationId: 'source',
        sourceRevisionId: 'r1',
        preserveVersions: false,
      );
      final continued = await chat.continueFromContextSummary('source', 'old');
      final selected = await chat.forkConversationFromMessages(
        title: 'subset',
        assistantId: 'a',
        sourceMessages: [(await repository.getMessage('q'))!],
      );
      final foreign = await chat.forkConversationFromMessages(
        title: 'subset',
        assistantId: 'b',
        sourceMessages: [(await repository.getMessage('q'))!],
      );
      expect(chat.folders.folderOf(foreign), isNull);
      await chat.moveToFolder('a', {'source'}, null);
      expect(chat.folders.folderOf(chat.getConversation('source')!), isNull);
      for (final c in [full, copy, continued, selected]) {
        expect(chat.folders.folderOf(c), folder);
      }
      expect(
        (await repository.getMessagesRange(
          full.id,
          start: 0,
          limit: 20,
        )).map((m) => m.content),
        ['before', 'q', 'r1'],
      );
    },
  );
}
