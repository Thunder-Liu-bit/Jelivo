import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:Kelivo/core/models/chat_message.dart';
import 'package:Kelivo/core/models/context_operation.dart';
import 'package:Kelivo/core/models/conversation_location.dart';
import 'package:Kelivo/core/providers/tts_provider.dart';
import 'package:Kelivo/core/services/chat/chat_service.dart';
import 'package:Kelivo/core/services/tts/tts_playback_models.dart';
import 'package:Kelivo/features/home/pages/home_mobile_layout.dart';
import 'package:Kelivo/features/home/pages/home_page.dart';
import 'package:Kelivo/features/home/widgets/conversation_location_actions.dart';
import 'package:Kelivo/features/home/widgets/message_list_view.dart';
import 'package:Kelivo/features/search/controllers/conversation_search_controller.dart';
import 'package:Kelivo/features/search/pages/conversation_search_page.dart';
import 'package:Kelivo/l10n/app_localizations.dart';

import '../../../support/home_page_test_app.dart';

class _IdleTtsProvider extends ChangeNotifier implements TtsProvider {
  @override
  TtsPlaybackState get playbackState => const TtsPlaybackState();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<void> start(
    WidgetTester tester,
    Future<void> Function(ChatService, String?) seed,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('haptic_feedback'),
      (_) async => null,
    );
    await pumpHomePage(
      tester,
      home: ChangeNotifierProvider<TtsProvider>(
        create: (_) => _IdleTtsProvider(),
        child: const HomePage(),
      ),
      seed: seed,
    );
  }

  testWidgets(
    'an inactive revision opens a preview and changes only after explicit selection',
    (tester) async {
      late ChatService chat;
      late String id, revision, group;
      await start(tester, (service, assistantId) async {
        chat = service;
        final topic = await chat.createConversation(
          title: '77',
          assistantId: assistantId,
        );
        id = topic.id;
        final first = await chat.addMessage(
          conversationId: id,
          role: 'assistant',
          content: 'earlier answer',
        );
        revision = first.id;
        group = first.groupId ?? first.id;
        await chat.appendMessageVersion(
          messageId: first.id,
          content: 'local choice',
        );
      });
      final l = AppLocalizations.of(tester.element(find.byType(HomePage)))!;
      Future<void> open() => tester
          .widget<HomeMobileScaffold>(find.byType(HomeMobileScaffold))
          .onOpenSearchResult(id, revision, null);
      for (final confirm in [false, true]) {
        expect(chat.getVersionSelections(id)[group], 1);
        final request = open();
        await pumpHomeUntil(
          tester,
          () => find.text(l.chatLinkVersion).evaluate().isNotEmpty,
        );
        expect(find.text('earlier answer'), findsOneWidget);
        // A one-line revision should not reserve the full 14-line limit.
        expect(
          tester.getSize(find.text('earlier answer')).height,
          lessThan(100),
        );
        expect(chat.getVersionSelections(id)[group], 1);
        await tester.tap(
          find.text(confirm ? l.chatLinkSelect : l.homePageCancel),
        );
        await finishHomeIo(tester, request);
        await tester.pumpAndSettle();
        expect(chat.getVersionSelections(id)[group], confirm ? 0 : 1);
      }
      final timeline = tester.widget<MessageListView>(
        find.byType(MessageListView),
      );
      expect(timeline.messages.map((m) => m.id), contains(revision));
    },
  );

  testWidgets(
    'pasting a copied address asks before restoring an archived message even under the default filter',
    (tester) async {
      late ChatService chat;
      late ChatMessage message;
      await start(tester, (service, assistantId) async {
        chat = service;
        final topic = await chat.createConversation(
          title: '77',
          assistantId: assistantId,
        );
        message = await chat.addMessage(
          conversationId: topic.id,
          role: 'user',
          content: 'private text',
        );
      });
      final id = message.conversationId;
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      final context = tester.element(find.byType(HomePage));
      final l = AppLocalizations.of(context)!;
      final search = context.read<ConversationSearchController>();
      await finishHomeIo(
        tester,
        copyConversationLocation(context, chat, id, revisionId: message.id),
      );
      expect(copied, ConversationLocation.forIds(id, message.id)!.address);
      expect(copied, isNot(contains('private text')));
      // Finish the clipboard notice before leaving the conversation.
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      await finishHomeIo(
        tester,
        chat.archiveConversations({id}).then<void>((_) {}),
      );
      expect(chat.isArchived(id), isTrue);
      expect(search.archived, isFalse);
      if (!context.mounted) fail('home left unexpectedly');
      final pending = showConversationSearch(context);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), copied!);
      await tester.pumpAndSettle();
      for (final restore in [false, true]) {
        await tester.tap(find.text(l.chatLinkMessage));
        await pumpHomeUntil(
          tester,
          () => find.text(l.chatSearchRestore).evaluate().isNotEmpty,
        );
        expect(chat.isArchived(id), isTrue);
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(
              restore ? l.chatArchiveRestore : l.sideDrawerCancel,
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (!restore) expect(chat.isArchived(id), isTrue);
      }
      await finishHomeIo(tester, pending.then<void>((_) {}));
      final result = await pending;
      expect(result?.conversationId, id);
      expect(result?.messageId, message.id);
      expect(chat.isArchived(id), isFalse);
      expect(search.recentQueries, isEmpty);
    },
  );

  testWidgets(
    'fork range shows a valid summary, cancel creates nothing, accepting switches to the shortened branch',
    (tester) async {
      late ChatService chat;
      late ChatMessage at;
      await start(tester, (service, assistantId) async {
        chat = service;
        final topic = await chat.createConversation(
          title: '77',
          assistantId: assistantId,
        );
        final first = await chat.addMessage(
          conversationId: topic.id,
          role: 'user',
          content: 'earlier',
        );
        final snapshot = await chat.loadContextSnapshot(topic.id);
        final group = first.groupId ?? first.id;
        await chat.appendContextOperation(
          topic.id,
          ContextOperation(
            id: 'checkpoint',
            kind: ContextOperationKind.compress,
            createdAt: DateTime.utc(2026, 12, 22),
            anchorGroupId: group,
            appliedAfterGroupId: group,
            sourceGroups: [group],
            dependencies: const [],
            summary: 'checkpoint text',
            originalSummary: 'checkpoint text',
            compressionDetails: {
              'sourceRevisionIds': [first.id],
            },
          ),
          expectedFingerprint: snapshot.fingerprint,
        );
        at = await chat.addMessage(
          conversationId: topic.id,
          role: 'user',
          content: 'end here',
        );
        await chat.addMessage(
          conversationId: topic.id,
          role: 'assistant',
          content: 'later',
        );
      });
      final l = AppLocalizations.of(tester.element(find.byType(HomePage)))!;
      expect(chat.currentConversationId, at.conversationId);
      final preview = await tester.runAsync(
        () => chat.summaryForkOption(at.conversationId, at.id),
      );
      expect(preview?.summary, 'checkpoint text');
      for (final proceed in [false, true]) {
        final timeline = tester.widget<MessageListView>(
          find.byType(MessageListView),
        );
        var returned = false;
        final request = timeline.onForkConversation!(at).whenComplete(
          () => returned = true,
        );
        await pumpHomeUntil(
          tester,
          () => returned || find.text(l.chatForkRange).evaluate().isNotEmpty,
        );
        expect(
          returned,
          isFalse,
          reason: 'range closed before selection (proceed: $proceed)',
        );
        expect(find.text(l.chatForkRange), findsOneWidget);
        expect(find.text(l.chatForkAll), findsOneWidget);
        expect(find.text(l.chatForkSummary), findsOneWidget);
        expect(chat.getAllConversations(), hasLength(1));
        await tester.tap(
          find.text(proceed ? l.chatForkSummary : l.homePageCancel),
        );
        await finishHomeIo(tester, request);
        await tester.pumpAndSettle();
        if (!proceed) expect(chat.currentConversationId, at.conversationId);
      }
      expect(chat.getAllConversations(), hasLength(2));
      expect(chat.currentConversationId, isNot(at.conversationId));
      final selected = chat.currentConversationId!;
      await tester.runAsync(() async {
        final saved = await chat.loadContextSnapshot(selected);
        expect(saved.operations.single.summary, 'checkpoint text');
        expect(saved.messages.map((m) => m.content), [
          'checkpoint text',
          'end here',
        ]);
      });
    },
  );
}
