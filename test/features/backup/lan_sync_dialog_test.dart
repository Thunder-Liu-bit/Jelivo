import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:Kelivo/core/models/backup.dart';
import 'package:Kelivo/core/providers/auto_lan_provider.dart';
import 'package:Kelivo/core/providers/backup_provider.dart';
import 'package:Kelivo/core/providers/settings_provider.dart';
import 'package:Kelivo/core/services/backup/backup_activity.dart';
import 'package:Kelivo/core/services/chat/chat_service.dart';
import 'package:Kelivo/core/services/screen_wakelock.dart';
import 'package:Kelivo/features/backup/lan_sync_dialog.dart';
import 'package:Kelivo/l10n/app_localizations.dart';

class _Backup extends Fake with ChangeNotifier implements BackupProvider {
  @override
  bool get busy => false;
}

class _Settings extends Fake with ChangeNotifier implements SettingsProvider {
  @override
  WebDavConfig get webDavConfig => const WebDavConfig();
}

class _EmptyVault extends AutoLanVault {
  @override
  Future<String?> read() async => null;
}

void main() {
  testWidgets(
    'automatic pairing is separate, opt-in and rejects manual codes',
    (tester) async {
      final automatic = AutoLanProvider(
        ChatService(safeLaunch: true),
        vault: _EmptyVault(),
      );
      addTearDown(automatic.dispose);
      await automatic.initialize();
      automatic.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<BackupProvider>(create: (_) => _Backup()),
            ChangeNotifierProvider.value(value: automatic),
          ],
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: LanSyncButton()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(LanSyncButton)),
      )!;
      expect(find.text(l.lanTitle), findsOneWidget);
      await tester.tap(find.text(l.lanAuto));
      await tester.pumpAndSettle();
      expect(find.text(l.lanAutoHint), findsOneWidget);
      expect(find.text(l.lanSettingsRule), findsOneWidget);
      expect(l.lanAutoHint, contains('API'));
      expect(find.text(l.lanAutoFilesOff), findsOneWidget);
      await tester.tap(find.text(l.lanDeltaFiles));
      await tester.pumpAndSettle();
      expect(find.text(l.lanAutoFilesOff), findsNothing);
      await tester.enterText(
        find.byType(TextField),
        'KLAN2:192.168.1.10:4040:${'a' * 64}:${'A' * 43}=',
      );
      await tester.ensureVisible(find.text(l.lanJoin));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.lanJoin));
      await tester.pumpAndSettle();
      expect(find.text(l.lanError), findsOneWidget);
      expect(automatic.paired, isFalse);
      expect(automatic.enabled, isFalse);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await tester.tap(find.text(l.commonClose));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'LAN dialog warns about switching apps and releases resources on pairing failure',
    (tester) async {
      final calls = <bool>[];
      ScreenWakelock.debugReset(platformApply: calls.add);
      addTearDown(ScreenWakelock.debugReset);
      addTearDown(BackupActivity.debugReset);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<BackupProvider>(create: (_) => _Backup()),
            ChangeNotifierProvider<SettingsProvider>(
              create: (_) => _Settings(),
            ),
          ],
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: LanSyncButton()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(LanSyncButton)),
      )!;
      await tester.tap(find.text(l.lanTitle));
      await tester.pumpAndSettle();
      expect(find.textContaining('请勿切换到其他应用'), findsOneWidget);
      expect(find.text(l.lanHint), findsOneWidget);
      await tester.tap(find.text(l.lanDelta));
      await tester.pumpAndSettle();
      expect(find.text(l.lanDeltaHint), findsOneWidget);
      expect(find.text(l.lanSettingsRule), findsOneWidget);
      expect(l.lanDeltaHint, contains('API'));
      expect(find.text(l.lanDeltaFiles), findsOneWidget);
      expect(find.text(l.lanHint), findsNothing);
      await tester.tap(find.text(l.lanDelta));
      await tester.pumpAndSettle();
      BackupActivity.begin();
      await tester.tap(find.text(l.lanJoin));
      await tester.pumpAndSettle();
      expect(find.text(l.localSnapshotBusyMessage), findsOneWidget);
      expect(BackupActivity.isActive, isTrue);
      expect(calls, isEmpty);
      BackupActivity.end();
      await tester.tap(find.text(l.retry));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'invalid code');
      await tester.tap(find.text(l.lanJoin));
      await tester.pumpAndSettle();
      expect(find.text(l.lanError), findsOneWidget);
      expect(find.text(l.retry), findsOneWidget);
      expect(calls, [true, false]);
      expect(BackupActivity.isActive, isFalse);
      expect(BackupActivity.externalActive, isFalse);
      await tester.tap(find.text(l.commonClose));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
}
