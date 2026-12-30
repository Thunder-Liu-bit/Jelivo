import 'package:Kelivo/desktop/desktop_home_page.dart';
import 'package:Kelivo/desktop/window_title_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/home_page_test_app.dart';

void main() {
  testWidgets('Windows title bar uses the Jelivo name and application icon', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    await pumpHomePage(
      tester,
      home: const DesktopHomePage(),
      seed: (chat, assistantId) async {
        final conversation = await chat.createConversation(
          title: 'Demo',
          assistantId: assistantId,
        );
        await chat.addMessage(
          conversationId: conversation.id,
          role: 'user',
          content: 'Hello',
        );
      },
    );

    final bar = find.byType(WindowTitleBar);
    expect(bar, findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.text('Jelivo')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: bar,
        matching: find.image(const AssetImage('assets/app_icon.png')),
      ),
      findsOneWidget,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
