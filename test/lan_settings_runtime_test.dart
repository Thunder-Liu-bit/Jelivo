import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:Kelivo/core/database/business_preferences.dart';
import 'package:Kelivo/core/providers/assistant_provider.dart';
import 'package:Kelivo/core/models/backup_scope.dart';
import 'package:Kelivo/core/services/lan/lan_chat_sync.dart';
import 'package:Kelivo/features/backup/lan_report_view.dart';
import 'package:Kelivo/core/providers/lan_settings_binding.dart';
import 'package:Kelivo/core/providers/settings_provider.dart';
import 'package:Kelivo/core/services/lan/lan_settings.dart';
import 'package:Kelivo/core/services/lan/lan_settings_plan.dart';
import 'package:Kelivo/features/model/widgets/model_select_sheet.dart';
import 'package:Kelivo/l10n/app_localizations.dart';

import 'support/business_test_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a settings-only receipt identifies changed and retained categories',
    () async {
      final l = await AppLocalizations.delegate.load(const Locale('zh'));
      final report = LanRoundReport();
      report.settings
        ..sent = 1
        ..received = 2
        ..held = 1
        ..checked = true
        ..transferred.add(BackupCategory.providers)
        ..retained.add(BackupCategory.assistants);
      expect(lanRoundLines(l, report), [
        l.lanSettingsTotals(1, 2),
        l.lanSettingsHeld(1),
      ]);
      final details = lanSettingsLines(l, report, details: true);
      expect(
        details,
        containsAll([l.backupPageProvidersLabel, l.backupPageAssistantsLabel]),
      );
      final distinct = <String>{};
      for (final issue in LanSettingsIssue.values) {
        final problem = LanRoundReport();
        problem.settings.issue = issue;
        final line = lanRoundLines(l, problem).single;
        distinct.add(line);
        expect(line, isNot(contains(l.lanSettingsChecked)));
      }
      expect(distinct, hasLength(LanSettingsIssue.values.length));
      final outdated = LanRoundReport();
      outdated.settings.unsupported = true;
      expect(lanRoundLines(l, outdated).single, l.lanSettingsUnsupported);
    },
  );

  testWidgets(
    'an open model selector receives new models, parameters and current selection without restart',
    (tester) async {
      final left = await createBusinessTestHarness();
      final right = await createBusinessTestHarness();
      final source = SettingsProvider(left.preferences);
      final settings = SettingsProvider(right.preferences);
      final assistants = AssistantProvider(preferences: right.preferences);
      addTearDown(source.dispose);
      addTearDown(settings.dispose);
      addTearDown(assistants.dispose);
      await Future.wait([source.loaded, settings.loaded, assistants.loaded]);
      const provider = 'demo';
      final initial = ProviderConfig.defaultsFor(provider).copyWith(
        enabled: true,
        models: ['old-model'],
        apiKey: 'sample-credential',
        baseUrl: 'https://example.invalid',
      );
      for (final instance in [source, settings]) {
        await instance.setProviderConfig(provider, initial);
        await instance.setProvidersOrder([provider]);
        await instance.setCurrentModel(provider, 'old-model');
      }
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<BusinessPreferences>.value(value: right.preferences),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<AssistantProvider>.value(value: assistants),
            Provider<LanSettingsSync>(create: createLanSettingsSync),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () =>
                      showModelSelector(context, limitProviderKey: provider),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      final sync = tester.element(find.text('Open')).read<LanSettingsSync>();
      String? aHistory;
      String? bHistory;
      Future<void> apply() async {
        await sync.ready!();
        final a = LanSettingsSnapshot(
          await left.preferences.snapshotForSync(),
          aHistory,
        );
        final b = LanSettingsSnapshot(
          await right.preferences.snapshotForSync(),
          bHistory,
        );
        final first = aHistory == null;
        final index = a.index(first);
        final plan = b.merge(index, a.values(b.need(index), first), first);
        if (plan.changed.isNotEmpty) {
          expect(
            await right.preferences.applySync(
              before: b.source,
              after: plan.after,
              changed: plan.changed,
              stillCurrent: () async => true,
            ),
            isTrue,
          );
          await sync.onChanged!(plan.changed);
        }
        aHistory = a.history;
        bHistory = plan.history;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      await apply();
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('old-model'), findsWidgets);
      expect(find.text('new-model'), findsNothing);
      final echoes = <Set<String>>[];
      final writes = right.preferences.localWrites.listen(echoes.add);
      addTearDown(writes.cancel);
      await source.setProviderConfig(
        provider,
        initial.copyWith(
          models: ['old-model', 'new-model', 'hidden-model'],
          modelOverrides: {
            'new-model': {'contextWindow': 4096},
          },
          disabledModels: {'hidden-model'},
          customHeaders: [
            {'name': 'X-Test', 'value': 'synthetic-header'},
          ],
          customBody: [
            {'key': 'purpose', 'value': 'synthetic-body'},
          ],
          apiKey: 'new-synthetic-credential',
        ),
      );
      await source.setCurrentModel(provider, 'new-model');
      await source.togglePinModel(provider, 'new-model');
      await source.setThemeMode(ThemeMode.dark);
      await left.preferences.setMany({
        'provider_groups_v1': jsonEncode([
          {'id': 'group', 'name': 'Local group', 'createdAt': 1},
        ]),
        'provider_group_map_v1': jsonEncode({provider: 'group'}),
        'assistants_v1': jsonEncode([
          {
            'id': 'bot',
            'name': 'Experimental',
            'systemPrompt': 'Newest prompt',
            'chatModelProvider': provider,
            'chatModelId': 'new-model',
          },
        ]),
        'current_assistant_id_v1': 'bot',
      });
      await apply();
      final current = settings.getProviderConfig(provider);
      expect(current.enabledModels, contains('new-model'));
      expect(current.enabledModels, isNot(contains('hidden-model')));
      expect(current.apiKey, 'new-synthetic-credential');
      expect(current.customHeaders.single['value'], 'synthetic-header');
      expect(current.customBody.single['value'], 'synthetic-body');
      expect(current.modelOverrides['new-model']['contextWindow'], 4096);
      expect(settings.groupIdForProvider(provider), 'group');
      expect(settings.currentModelKey, 'demo::new-model');
      expect(settings.themeMode, ThemeMode.dark);
      expect(settings.isModelPinned(provider, 'new-model'), isTrue);
      expect(assistants.currentAssistant?.systemPrompt, 'Newest prompt');
      expect(assistants.currentAssistant?.chatModelId, 'new-model');
      expect(find.text('new-model'), findsWidgets);
      expect(find.text('hidden-model'), findsNothing);
      expect(find.textContaining('synthetic-credential'), findsNothing);
      await source.resetCurrentModel();
      await source.togglePinModel(provider, 'new-model');
      await source.setProviderConfig(provider, initial);
      await apply();
      expect(settings.currentModelId, isNull);
      expect(settings.currentModelProvider, isNull);
      expect(settings.isModelPinned(provider, 'new-model'), isFalse);
      expect(find.text('new-model'), findsNothing);
      expect(echoes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
