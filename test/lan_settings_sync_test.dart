import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/core/database/business_data.dart';
import 'package:Kelivo/core/database/business_preferences.dart';
import 'package:Kelivo/core/database/backup_portability.dart';
import 'package:Kelivo/core/database/extension_entity_store.dart';
import 'package:Kelivo/core/database/chat_database_repository.dart';
import 'package:Kelivo/core/models/backup_scope.dart';
import 'package:Kelivo/core/models/conversation.dart';
import 'package:Kelivo/core/providers/settings_provider.dart';
import 'package:Kelivo/core/services/backup/data_sync.dart';
import 'package:Kelivo/core/services/backup/lan_sync.dart';
import 'package:Kelivo/core/services/lan/auto_lan_session.dart';
import 'package:Kelivo/core/services/lan/lan_channel.dart';
import 'package:Kelivo/core/services/lan/lan_chat_sync.dart';
import 'package:Kelivo/core/services/lan/lan_settings.dart';
import 'package:Kelivo/core/services/lan/lan_settings_plan.dart';

import 'support/business_test_harness.dart';

const providers = 'provider_configs_v1';
const theme = 'theme_mode_v1';
const pins = 'pinned_models_v1';

Map<String, dynamic> account(
  List<String> models, {
  String key = 'fixture',
  Map<String, Object> extra = const {},
}) => {
  'id': 'demo',
  'name': 'Demo',
  'baseUrl': 'https://example.invalid',
  'apiKey': key,
  'models': models,
  ...extra,
};

String config(
  List<String> models, {
  String key = 'fixture',
  Map<String, Object> extra = const {},
}) => jsonEncode({'demo': account(models, key: key, extra: extra)});

LanMap readConfig(BusinessPreferences prefs) =>
    jsonDecode(prefs.getString(providers)!)['demo'] as LanMap;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BusinessTestHarness left;
  late BusinessTestHarness right;
  late List<BusinessPreferences> prefs;
  late List<ChatDatabaseRepository> db;
  late List<LanSettingsSync?> sync;
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jelivo_settings_');
    left = await BusinessTestHarness.create();
    right = await BusinessTestHarness.create();
    prefs = [left.preferences, right.preferences];
    db = [
      for (final h in [left, right]) ChatDatabaseRepository(h.database),
    ];
    for (final repo in db) {
      await repo.ensureReady();
    }
    sync = [for (final p in prefs) LanSettingsSync(p)];
  });
  tearDown(() async {
    for (final p in prefs) {
      await p.close();
    }
    for (final repo in db) {
      await repo.close();
    }
    await root.delete(recursive: true);
  });

  Future<InternetAddress?> address() async {
    final addresses = (await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    )).expand((n) => n.addresses).where(isLanAddress);
    if (addresses.isEmpty) markTestSkipped('No private IPv4 interface');
    return addresses.firstOrNull;
  }

  Future<List<ChatSyncResult>> transfer(
    InternetAddress ip, {
    bool expectSaved = true,
  }) async {
    final invite = Completer<String>();
    final sessions = [
      for (int i = 0; i < 2; i++)
        LanChatSync(
          repository: db[i],
          root: root,
          cache: root,
          includeFiles: false,
          settings: sync[i],
        ),
    ];
    try {
      final result = await Future.wait([
        sessions[0].run(host: ip, onInvite: invite.complete),
        (() async => sessions[1].run(
          join: ChatInvite.parse(
            await invite.future.timeout(const Duration(seconds: 8)),
          ),
          onInvite: (_) => fail('Unexpected invite'),
        ))(),
      ]).timeout(const Duration(seconds: 25));
      for (final round in result) {
        expect(round.report.confirmed, isTrue);
        if (expectSaved) expect(round.report.settings.deferred, isFalse);
      }
      return result;
    } finally {
      for (final session in sessions) {
        session.close();
      }
    }
  }

  test(
    'portable settings use the backup scope, preserve device state, row IDs and credentials',
    () async {
      final ip = await address();
      if (ip == null) return;
      await prefs[0].setMany({
        providers: config(
          ['a', 'b'],
          extra: {
            'customHeaders': [
              {'name': 'X-Test', 'value': 'synthetic-header'},
            ],
            'customBody': [
              {'key': 'test', 'value': 'synthetic-body'},
            ],
            'disabledModels': ['b'],
            'modelOverrides': {
              'a': {'name': 'custom'},
            },
          },
        ),
        'provider_groups_v1': jsonEncode([
          {'id': 'grp', 'name': 'Providers'},
        ]),
        'provider_group_map_v1': jsonEncode({'demo': 'grp'}),
        'selected_model_v1': 'demo::a',
        'webdav_config_v1':
            '{"url":"https://example.invalid","password":"fixture-password"}',
        'user_name': 'synthetic-user',
        'backup_install_id_v1': 'local-device',
        'backup_encryption_enabled_v1': true,
        'backup_password_verifier_v1': 'local-verifier',
        'environment_variables_v1':
            '[{"name":"EXAMPLE","value":"synthetic-env"}]',
        'assistants_v1': jsonEncode([
          {
            'id': 'bot',
            'name': 'Bot',
            'systemPrompt': 'test-prompt',
            'customHeaders': [
              {'name': 'X-Assistant', 'value': 'synthetic-assistant'},
            ],
            'localToolIds': ['test-local'],
            'healthDataTypeIds': ['test-health'],
            'defaultWorkspaceId': 'private',
            'skillIds': ['example'],
          },
        ]),
        'quick_phrases_v1': '[{"title":"legacy","content":"no payload ID"}]',
      });
      await prefs[1].setString('backup_install_id_v1', 'second-device');
      final result = await transfer(ip);
      expect(
        result.first.report.settings.sent,
        result.last.report.settings.received,
      );
      expect(result.last.report.settings.received, greaterThan(0));
      for (final r in result) {
        expect(
          r.report.settings.transferred,
          containsAll([
            BackupCategory.assistants,
            BackupCategory.providers,
            BackupCategory.quickPhrases,
            BackupCategory.settings,
            BackupCategory.environmentVariables,
          ]),
        );
      }
      expect(result.last.report.hasActivity, isTrue);
      final from = await DataSync.exportBusinessSettingsFrom(left.repository);
      final to = await DataSync.exportBusinessSettingsFrom(right.repository);
      final src = jsonDecode(from.settingsJson) as LanMap;
      final dest = jsonDecode(to.settingsJson) as LanMap;
      for (final entry in src.entries) {
        if (entry.key != 'assistants_v1') {
          expect(dest[entry.key], entry.value, reason: entry.key);
        }
      }
      expect(to.entityRowIds, from.entityRowIds);
      final assistant =
          jsonDecode(prefs[1].getString('assistants_v1')!).single as LanMap;
      expect(assistant['systemPrompt'], 'test-prompt');
      expect(assistant['customHeaders'].single['value'], 'synthetic-assistant');
      expect(assistant['defaultWorkspaceId'], isNull);
      expect(assistant['localToolIds'], isEmpty);
      expect(assistant['healthDataTypeIds'], isEmpty);
      expect(assistant['skillIds'], isEmpty);
      expect(prefs[1].getString('backup_install_id_v1'), 'second-device');
      expect(prefs[1].containsKey('backup_encryption_enabled_v1'), isFalse);
      expect(prefs[1].containsKey('backup_password_verifier_v1'), isFalse);
      final meta = await db[1].lanSettingsHistory(await db[0].lanGeneration());
      for (final text in [
        'fixture',
        'synthetic',
        'demo',
        'example',
        'Bot',
        'test-prompt',
      ]) {
        expect(meta, isNot(contains(text)));
      }
      expect((await transfer(ip)).last.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'the backup entity catalog is complete and missing skill files cannot remove origin metadata',
    () async {
      final ip = await address();
      if (ip == null) return;
      const date = '2026-12-01T00:00:00Z';
      const time = 1796083200000000;
      await prefs[0].setMany({
        providers: config(['first']),
        'assistant_memories_v1':
            '[{"id":1,"assistantId":"a","content":"Note"}]',
        'assistants_v1': '[{"id":"a","name":"Test"}]',
        'provider_groups_v1': '[{"id":"g","name":"Main","createdAt":1}]',
        'assistant_tags_v1': '[{"id":"t","name":"Test"}]',
        'assistant_tag_map_v1': '{"a":"t"}',
        'mcp_servers_v1':
            '[{"id":"mcp","name":"Service","transport":"sse","enabled":false}]',
        'quick_phrases_v1': '[{"id":"p","title":"Test","content":"phrase"}]',
        'world_books_v1':
            '[{"id":"book","name":"Test","enabled":true,"entries":[{"id":"entry","content":"sample"}]}]',
        'world_books_active_ids_by_assistant_v1': '{"a":["book"]}',
        'instruction_injections_v1':
            '[{"id":"in","title":"Task","prompt":"sample"}]',
        'instruction_injections_active_ids_by_assistant_v1': '{"a":["in"]}',
        'search_services_v1': '[{"id":"web","type":"bing_local"}]',
        'tts_services_v1':
            '[{"id":"voice","kind":"openai","enabled":true,"apiKey":"synthetic-voice"}]',
        'tts_selected_service_id_v1': 'voice',
        'memory_entries_v1':
            '[{"id":"mem_a1b2c3d4","scope":"global","type":"identity","content":"Test","createdAt":$time,"updatedAt":$time}]',
        'user_profile_fields_v1':
            '[{"id":"preferred_name","value":"Test","updatedAt":$time}]',
        'skills_v1':
            '[{"id":"skill","source":"file","enabled":false,"installedAt":"$date","updatedAt":"$date"}]',
        'workspaces_v1':
            '[{"id":"ws","name":"Project","kind":"managed","createdAt":"$date","updatedAt":"$date"}]',
        'environment_variables_v1': '[{"name":"TEST","value":"fixture"}]',
        'summary_prompt_v1': 'Test prompt',
        'display_new_chat_on_launch_v1': false,
        'future_extension_test_v1': ['one', 'two'],
      });
      final initial = await transfer(ip);
      final sent = await DataSync.exportBusinessSettingsFrom(left.repository);
      final got = await DataSync.exportBusinessSettingsFrom(right.repository);
      final src = jsonDecode(sent.settingsJson) as LanMap;
      final dest = jsonDecode(got.settingsJson) as LanMap;
      expect(dest.keys, unorderedEquals(src.keys));
      expect(got.entityRowIds, sent.entityRowIds);
      for (final kind in BusinessEntityKind.values) {
        final rows = await right.repository.readEntities(kind);
        expect(rows, hasLength(1), reason: kind.sourceKey);
      }
      for (final key in src.keys) {
        if (key == 'assistants_v1' || key == 'workspaces_v1') continue;
        expect(dest[key], src[key], reason: key);
      }
      expect(
        initial.last.report.settings.transferred,
        containsAll(
          BackupCategory.values.where(
            (category) => !const {
              BackupCategory.chats,
              BackupCategory.files,
              BackupCategory.creations,
            }.contains(category),
          ),
        ),
      );
      expect((await transfer(ip)).last.report.settings.hasActivity, isFalse);
      final store = ExtensionEntityStore(right.database);
      await store.delete('skill', 'skill');
      await store.delete('workspace', 'ws');
      final next = await transfer(ip);
      expect(
        next.first.report.settings.retained,
        containsAll([BackupCategory.skills, BackupCategory.workspaces]),
      );
      expect(
        await left.repository.readEntities(BusinessEntityKind.skill),
        hasLength(1),
      );
      expect(
        await left.repository.readEntities(BusinessEntityKind.workspace),
        hasLength(1),
      );
      expect((await transfer(ip)).last.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'first contact unions catalogs and favorites, subsequent edits merge by field and model ID',
    () async {
      final ip = await address();
      if (ip == null) return;
      await prefs[0].setMany({
        theme: 'dark',
        pins: ['demo::pc'],
        providers: config(
          ['pc', 'both'],
          key: 'desktop',
          extra: {
            'disabledModels': ['pc'],
            'modelOverrides': {
              'pc': {'name': 'PC'},
              'both': {'name': 'one'},
            },
          },
        ),
      });
      await prefs[1].setMany({
        theme: 'light',
        pins: ['demo::mobile'],
        providers: config(
          ['mobile', 'both'],
          key: 'mobile',
          extra: {
            'disabledModels': ['mobile'],
            'modelOverrides': {
              'mobile': {'name': 'Phone'},
              'both': {'name': 'two'},
            },
          },
        ),
      });
      final initial = await transfer(ip);
      expect(initial.first.report.settings.held, greaterThanOrEqualTo(2));
      expect(
        initial.first.report.settings.retained,
        containsAll([BackupCategory.providers, BackupCategory.settings]),
      );
      for (var i = 0; i < 2; i++) {
        final p = prefs[i];
        expect(p.getString(theme), i == 0 ? 'dark' : 'light');
        final cfg = readConfig(p);
        expect(cfg['apiKey'], i == 0 ? 'desktop' : 'mobile');
        expect(cfg['models'], unorderedEquals(['pc', 'both', 'mobile']));
        expect(cfg['disabledModels'], unorderedEquals(['mobile', 'pc']));
        expect(cfg['modelOverrides']['both']['name'], i == 0 ? 'one' : 'two');
        expect(cfg['modelOverrides']['pc']['name'], 'PC');
        expect(cfg['modelOverrides']['mobile']['name'], 'Phone');
        expect(
          p.getStringList(pins),
          unorderedEquals(['demo::mobile', 'demo::pc']),
        );
      }
      expect((await transfer(ip)).first.report.settings.hasActivity, isFalse);
      for (var i = 0; i < 2; i++) {
        final cfg = readConfig(prefs[i]);
        (cfg['models'] as List).add('new-$i');
        cfg['modelOverrides']['new-$i'] = {'name': '$i'};
        if (i == 1) cfg['enabled'] = false;
        await prefs[i].setString(providers, jsonEncode({'demo': cfg}));
      }
      await prefs[0].setString(theme, 'system');
      await transfer(ip);
      for (var i = 0; i < 2; i++) {
        final cfg = readConfig(prefs[i]);
        expect(
          cfg['models'],
          unorderedEquals(['pc', 'both', 'mobile', 'new-0', 'new-1']),
        );
        expect(cfg['enabled'], isFalse);
        expect(cfg['modelOverrides']['new-0']['name'], '0');
        expect(cfg['modelOverrides']['new-1']['name'], '1');
        expect(cfg['apiKey'], i == 0 ? 'desktop' : 'mobile');
        expect(prefs[i].getString(theme), 'system');
      }
      final last = readConfig(prefs[1]);
      last['models'].remove('pc');
      last['apiKey'] = 'updated-fixture';
      await prefs[1].setString(providers, jsonEncode({'demo': last}));
      await prefs[1].remove(theme);
      await prefs[1].setStringList(pins, []);
      await transfer(ip);
      expect(readConfig(prefs[0])['apiKey'], 'updated-fixture');
      expect(readConfig(prefs[0])['models'], isNot(contains('pc')));
      expect(prefs[0].getString(theme), isNull);
      expect(prefs[0].getStringList(pins), isEmpty);
      expect((await transfer(ip)).first.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'parallel edits retain both values once and later edits still sync',
    () async {
      final ip = await address();
      if (ip == null) return;
      await prefs[0].setString(theme, 'system');
      await transfer(ip);
      await prefs[0].setString(theme, 'dark');
      await prefs[1].setMany({theme: 'light', 'user_name': 'another'});
      final round = await transfer(ip);
      expect(round.last.report.settings.held, 1);
      expect(prefs[0].getString(theme), 'dark');
      expect(prefs[1].getString(theme), 'light');
      expect(prefs[0].getString('user_name'), 'another');
      expect((await transfer(ip)).first.report.settings.hasActivity, isFalse);
      await prefs[1].setString(theme, 'system');
      await transfer(ip);
      expect(prefs[0].getString(theme), 'system');
    },
  );

  test(
    'an edit queued during commit rolls back the incoming batch and can merge on retry',
    () async {
      final before = await prefs[1].snapshotForSync();
      await prefs[0].setMany({
        theme: 'dark',
        providers: config(['pc']),
      });
      final out = LanSettingsSnapshot(await prefs[0].snapshotForSync(), null);
      final local = LanSettingsSnapshot(before, null);
      final index = out.index(true);
      final plan = local.merge(
        index,
        out.values(local.need(index), true),
        true,
      );
      var checks = 0;
      final atCommit = Completer<void>();
      final resume = Completer<void>();
      await db[1].trackLanChanges(true);
      try {
        final applying = prefs[1].applySync(
          before: before,
          after: plan.after,
          changed: plan.changed,
          transaction: db[1].lanSettingsTransaction,
          stillCurrent: () async {
            if (++checks == 2) {
              atCommit.complete();
              await resume.future;
            }
            return true;
          },
        );
        // The UI runs outside Drift's transaction zone. Queue its full list
        // while the transaction is waiting for the final generation check.
        await atCommit.future.timeout(const Duration(seconds: 5));
        final queued = prefs[1].setString(providers, config(['mobile']));
        resume.complete();
        expect(await applying, isFalse);
        expect(await queued, isTrue);
        expect(prefs[1].getString(theme), isNull);
        expect(
          (await right.repository.readSnapshot()).preferences[theme],
          isNull,
        );
        expect(readConfig(prefs[1])['models'], ['mobile']);
        final retry = LanSettingsSnapshot(
          await prefs[1].snapshotForSync(),
          null,
        );
        final merged = retry.merge(
          index,
          out.values(retry.need(index), true),
          true,
        );
        expect(
          await prefs[1].applySync(
            before: retry.source,
            after: merged.after,
            changed: merged.changed,
            transaction: db[1].lanSettingsTransaction,
            stillCurrent: () async => true,
          ),
          isTrue,
        );
        expect(
          readConfig(prefs[1])['models'],
          unorderedEquals(['pc', 'mobile']),
        );
        expect(prefs[1].getString(theme), 'dark');
      } finally {
        if (!resume.isCompleted) resume.complete();
        await db[1].trackLanChanges(false);
      }
    },
  );

  test('an edit after scanning cannot be overwritten at commit', () async {
    final before = await prefs[1].snapshotForSync();
    await prefs[0].setString(theme, 'light');
    final a = LanSettingsSnapshot(await prefs[0].snapshotForSync(), null);
    final b = LanSettingsSnapshot(before, null);
    final offered = a.index(true);
    final plan = b.merge(offered, a.values(b.need(offered), true), true);
    await prefs[1].setString(theme, 'dark');
    expect(
      await prefs[1].applySync(
        before: before,
        after: plan.after,
        changed: plan.changed,
        stillCurrent: () async => true,
      ),
      isFalse,
    );
    expect(prefs[1].getString(theme), 'dark');
    expect((await right.repository.readSnapshot()).preferences[theme], 'dark');
    expect(plan.after.entityCount(BusinessEntityKind.provider), 0);
  });

  test('legacy chat-only connection transfers chats and no settings', () async {
    final ip = await address();
    if (ip == null) return;
    sync[1] = null;
    await prefs[0].setString(providers, config(['demo']));
    final now = DateTime.utc(2026);
    await db[0].putConversation(
      Conversation(id: 'public', title: 'Chat', createdAt: now, updatedAt: now),
    );
    final result = await transfer(ip);
    expect(result.first.report.settings.unsupported, isTrue);
    expect(result.last.report.settings.hasActivity, isFalse);
    expect((await db[1].getAllConversationSummaries()).single.title, 'Chat');
    expect(prefs[1].getString(providers), '{}');
    expect(await db[0].lanSettingsHistory(await db[1].lanGeneration()), isNull);
  });

  test(
    'foreground preference-only writes wake the other endpoint without echo',
    () async {
      final ip = await address();
      if (ip == null) return;
      final invite = Completer<String>();
      final rounds = [<ChatSyncResult>[], <ChatSyncResult>[]];
      final sessions = <AutoLanSession>[];
      final pending = <Future<void>>[];
      final errors = <Object>[];
      final refreshes = [0, 0];
      var stopping = false;
      Future<void> until(bool Function() test) async {
        for (int i = 0; i < 450; i++) {
          if (errors.isNotEmpty) throw errors.first;
          if (test()) return;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        fail('No foreground update: ${rounds.map((r) => r.length)}');
      }

      try {
        for (int i = 0; i < 2; i++) {
          final live = AutoLanSession(
            root: root,
            cache: root,
            repository: db[i],
            settings: LanSettingsSync(
              prefs[i],
              onChanged: (keys) async {
                refreshes[i]++;
              },
            ),
            onPaired: (_) async {},
            onReady: () {},
            onBusy: () {},
            onChanged: (_) async {},
            onRound: rounds[i].add,
            tryBegin: () => true,
            release: () {},
            debounce: const Duration(milliseconds: 35),
            heartbeat: const Duration(seconds: 10),
          );
          sessions.add(live);
          final join = i == 0
              ? null
              : ChatInvite.parse(
                  await invite.future.timeout(const Duration(seconds: 8)),
                  automatic: true,
                );
          pending.add(
            live
                .run(
                  host: i == 0 ? ip : null,
                  join: join,
                  files: false,
                  onInvite: invite.complete,
                )
                .catchError((Object error) {
                  if (!stopping) errors.add(error);
                }),
          );
        }
        await until(() => rounds.every((list) => list.length == 1));
        await prefs[0].setString(providers, config(['only-setting']));
        await until(() => rounds.every((list) => list.length == 2));
        expect(readConfig(prefs[1])['models'], ['only-setting']);
        await prefs[1].setString(theme, 'light');
        await until(() => rounds.every((list) => list.length == 3));
        expect(prefs[0].getString(theme), 'light');
        expect(refreshes, [1, 1]);
        await prefs[1].setString(theme, 'light'); // already stored, no wake
        await prefs[1].setString('backup_install_id_v1', 'local');
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(rounds.map((r) => r.length), [3, 3]);
        sessions[0].syncNow();
        await until(() => rounds.every((list) => list.length == 4));
        expect(rounds[1].last.report.settings.hasActivity, isFalse);
        expect(prefs[0].containsKey('backup_install_id_v1'), isFalse);
        final store = ExtensionEntityStore(left.database);
        final created = DateTime.utc(2026).toIso8601String();
        await store.upsert('workspace', 'managed', {
          'id': 'managed',
          'name': 'Managed',
          'kind': 'managed',
          'shellNeedsApproval': false,
          'hostPath': 'fixture-device-path',
          'createdAt': created,
          'updatedAt': created,
        });
        await until(() => rounds.every((r) => r.length == 5));
        final managed = await ExtensionEntityStore(
          right.database,
        ).get('workspace', 'managed');
        expect(managed?.payload['hostPath'], isNull);
        expect(managed?.payload['shellNeedsApproval'], isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 180));
        expect(rounds.map((r) => r.length), [5, 5]);
      } finally {
        stopping = true;
        for (final session in sessions) {
          session.close();
        }
        await Future.wait(pending);
      }
    },
  );

  test(
    'blank preset credentials fill only on matching routes and can later be cleared',
    () async {
      final ip = await address();
      if (ip == null) return;
      await prefs[0].setString(
        providers,
        config(
          ['a'],
          key: 'fixture-A',
          extra: {
            'customHeaders': [
              {'name': 'X-Test', 'value': 'header-A'},
            ],
            'customBody': [
              {'key': 'extra', 'value': 'body-A'},
            ],
          },
        ),
      );
      await prefs[1].setString(
        providers,
        config(['a'], key: '', extra: {'customHeaders': [], 'customBody': []}),
      );
      await transfer(ip);
      expect(readConfig(prefs[1])['apiKey'], 'fixture-A');
      expect(readConfig(prefs[1])['customHeaders'].single['value'], 'header-A');
      await prefs[1].setString(
        providers,
        config(['a'], key: '', extra: {'customHeaders': [], 'customBody': []}),
      );
      await transfer(ip);
      expect(readConfig(prefs[0])['apiKey'], '');
      expect(readConfig(prefs[0])['customHeaders'], isEmpty);
      expect(readConfig(prefs[0])['customBody'], isEmpty);
    },
  );

  test(
    'first contact keeps opposite visibility for shared models and copies new choices',
    () async {
      final ip = await address();
      if (ip == null) return;
      for (int i = 0; i < 2; i++) {
        await prefs[i].setString(
          providers,
          config(
            ['shared', 'only-$i'],
            extra: {
              'disabledModels': [if (i == 0) 'shared', 'only-$i'],
            },
          ),
        );
      }
      final first = await transfer(ip);
      expect(first.first.report.settings.held, 1);
      for (int i = 0; i < 2; i++) {
        final cfg = ProviderConfig.fromJson(readConfig(prefs[i]));
        expect(cfg.models, unorderedEquals(['shared', 'only-0', 'only-1']));
        expect(
          cfg.disabledModels,
          unorderedEquals([if (i == 0) 'shared', 'only-0', 'only-1']),
        );
        expect(cfg.isModelEnabled('shared'), i == 1);
      }
      final phone = readConfig(prefs[1]);
      phone['name'] = 'renamed';
      await prefs[1].setString(providers, jsonEncode({'demo': phone}));
      await transfer(ip);
      expect(readConfig(prefs[0])['disabledModels'], contains('shared'));
      phone['disabledModels'].add('shared');
      phone['disabledModels'].remove('only-0');
      await prefs[1].setString(providers, jsonEncode({'demo': phone}));
      await transfer(ip);
      for (final p in prefs) {
        expect(
          readConfig(p)['disabledModels'],
          unorderedEquals(['shared', 'only-1']),
        );
      }
      expect((await transfer(ip)).last.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'a stock empty account receives usable grouped models while user choices survive',
    () async {
      final ip = await address();
      if (ip == null) return;
      const builtIn = 'AIhubmix';
      final settings = [for (final p in prefs) SettingsProvider(p)];
      for (int i = 0; i < 2; i++) {
        final s = settings[i];
        addTearDown(s.dispose);
        await s.loaded;
        sync[i] = LanSettingsSync(prefs[i], onChanged: s.reloadFromLan);
      }
      final initial = settings[1].getProviderConfig(builtIn);
      expect(initial.enabled, isFalse);
      expect(initial.models, isEmpty);
      final grouped = ProviderConfig.fromJson({
        ...initial.toJson(),
        'enabled': true,
        'multiKeyEnabled': true,
        'apiKeys': [
          {
            'id': 'key',
            'key': 'synthetic-only',
            'groupId': 'g',
            'isEnabled': true,
          },
        ],
        'keyGroups': [
          {'id': 'g', 'name': 'Group', 'enabled': true},
        ],
        'models': ['grouped-model'],
        'modelOverrides': {
          'grouped-model': {
            'keyGroupId': 'g',
            'headers': [
              {'name': 'X-Model', 'value': 'test-header'},
            ],
            'body': [
              {'key': 'option', 'value': 'test-option'},
            ],
          },
        },
      });
      await settings[0].setProviderConfig(builtIn, grouped);
      await settings[0].setCurrentModel(builtIn, 'grouped-model');
      const custom = 'SiliconFlow';
      await settings[1].setProviderConfig(
        custom,
        settings[1].getProviderConfig(custom).copyWith(name: 'Phone'),
      );
      await settings[0].setProviderConfig(
        custom,
        settings[0]
            .getProviderConfig(custom)
            .copyWith(name: 'Desktop', models: ['new']),
      );
      await transfer(ip);
      final updated = settings[1].getProviderConfig(builtIn);
      expect(updated.enabled, isTrue);
      expect(updated.multiKeyEnabled, isTrue);
      expect(updated.enabledModels, ['grouped-model']);
      expect(updated.modelGroupName('grouped-model'), 'Group');
      expect(updated.apiKeys!.single.key, 'synthetic-only');
      expect(updated.modelOverrides, grouped.modelOverrides);
      expect(settings[1].currentModelKey, 'AIhubmix::grouped-model');
      expect(settings[1].getProviderConfig(custom).name, 'Phone');
      expect(settings[0].getProviderConfig(custom).name, 'Desktop');
      expect(settings[1].getProviderConfig(custom).enabledModels, ['new']);
      expect((await transfer(ip)).first.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'matching provider names do not splice credentials across distinct destinations',
    () async {
      final ip = await address();
      if (ip == null) return;
      await prefs[0].setString(
        providers,
        config(
          ['one'],
          key: 'fixture-A',
          extra: {
            'customHeaders': [
              {'name': 'X-Test', 'value': 'header-A'},
            ],
            'modelOverrides': {
              'one': {
                'name': 'Custom name',
                'headers': [
                  {'name': 'X-Test', 'value': 'model-header-A'},
                ],
                'body': [
                  {'key': 'custom', 'value': 'model-body-A'},
                ],
              },
            },
          },
        ),
      );
      await prefs[1].setString(
        providers,
        config(
          ['two'],
          key: 'fixture-B',
          extra: {'baseUrl': 'https://other.invalid'},
        ),
      );
      await transfer(ip);
      expect(readConfig(prefs[1])['apiKey'], 'fixture-B');
      expect(readConfig(prefs[1])['customHeaders'], isNull);
      expect(readConfig(prefs[1])['models'], unorderedEquals(['one', 'two']));
      expect(readConfig(prefs[1])['modelOverrides']['one'], {
        'name': 'Custom name',
      });
      final cfg = readConfig(prefs[0]);
      cfg['apiKey'] = 'second-fixture';
      await prefs[0].setString(providers, jsonEncode({'demo': cfg}));
      final result = await transfer(ip);
      expect(result.first.report.settings.held, greaterThan(0));
      expect(readConfig(prefs[1])['apiKey'], 'fixture-B');
      expect(readConfig(prefs[1])['baseUrl'], 'https://other.invalid');
      expect(readConfig(prefs[1])['customHeaders'], isNull);
      expect(readConfig(prefs[1])['modelOverrides']['one'], {
        'name': 'Custom name',
      });
      expect((await transfer(ip)).first.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'a model parameter edit cannot replace an unrelated retained alias',
    () async {
      final ip = await address();
      if (ip == null) return;
      for (int i = 0; i < 2; i++) {
        await prefs[i].setString(
          providers,
          config(
            ['shared'],
            extra: {
              'modelOverrides': {
                'shared': {'name': 'alias-$i', 'contextWindow': 4096},
              },
            },
          ),
        );
      }
      await transfer(ip);
      final cfg = readConfig(prefs[0]);
      cfg['modelOverrides']['shared']['contextWindow'] = 8192;
      await prefs[0].setString(providers, jsonEncode({'demo': cfg}));
      final other = readConfig(prefs[1]);
      other['modelOverrides']['shared']['output'] = ['text'];
      await prefs[1].setString(providers, jsonEncode({'demo': other}));
      await transfer(ip);
      for (int i = 0; i < 2; i++) {
        final model = readConfig(prefs[i])['modelOverrides']['shared'];
        expect(model['contextWindow'], 8192);
        expect(model['output'], ['text']);
        expect(model['name'], 'alias-$i');
      }
    },
  );

  test(
    'search selection follows service ID and device ASR remains intact',
    () async {
      final ip = await address();
      if (ip == null) return;
      const a = {'type': 'bing_local', 'id': 'A'};
      const b = {'type': 'duckduckgo', 'id': 'B'};
      await prefs[0].setMany({
        'search_services_v1': jsonEncode([a, b]),
        'search_selected_v1': 0,
        'asr_services_v1':
            '[{"kind":"groq","id":"cloud","apiKey":"sample-cloud"}]',
        'asr_selected_service_id_v1': 'cloud',
        'environment_variables_v1': '[{"name":"FIRST","value":"sample-1"}]',
      });
      await prefs[1].setMany({
        'search_services_v1': jsonEncode([b, a]),
        'search_selected_v1': 1,
        'asr_services_v1':
            '[{"kind":"offline","id":"device","path":"local-file"}]',
        'asr_selected_service_id_v1': 'device',
        'environment_variables_v1': '[{"name":"SECOND","value":"sample-2"}]',
      });
      await transfer(ip);
      expect(prefs[1].getInt('search_selected_v1'), 1);
      expect(prefs[1].getString('asr_selected_service_id_v1'), 'device');
      expect(prefs[1].getString('asr_services_v1'), contains('sample-cloud'));
      expect(prefs[1].getString('asr_services_v1'), contains('local-file'));
      expect(
        prefs[0].getString('asr_services_v1'),
        isNot(contains('local-file')),
      );
      for (final p in prefs) {
        expect(
          jsonDecode(p.getString('environment_variables_v1')!),
          hasLength(2),
        );
      }
      await prefs[0].setInt('search_selected_v1', 1);
      await transfer(ip);
      expect(prefs[1].getInt('search_selected_v1'), 0);
      expect((await transfer(ip)).last.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'a retained archived chat never loses its assistant to a remote deletion',
    () async {
      final ip = await address();
      if (ip == null) return;
      final now = DateTime.utc(2026, 1, 1);
      await prefs[0].setString(
        'assistants_v1',
        '[{"id":"keep","name":"Original"},{"id":"other","name":"Other"}]',
      );
      await transfer(ip);
      await db[1].putConversation(
        Conversation(
          id: 'private',
          title: 'Archived',
          assistantId: 'keep',
          createdAt: now,
          updatedAt: now,
          extras: {Conversation.archiveKey: now.millisecondsSinceEpoch},
        ),
      );
      await prefs[0].setString(
        'assistants_v1',
        '[{"id":"other","name":"Other"}]',
      );
      final result = await transfer(ip);
      expect(result.last.report.settings.held, greaterThan(0));
      expect(prefs[1].getString('assistants_v1'), contains('Original'));
      expect(prefs[0].getString('assistants_v1'), isNot(contains('Original')));
      expect((await db[0].getAllConversationSummaries()), isEmpty);
      expect((await transfer(ip)).last.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'a lost refresh is retried before agreement and cannot block unrelated chat delivery',
    () async {
      final ip = await address();
      if (ip == null) return;
      final stamp = DateTime.utc(2026);
      final peer = await db[0].lanGeneration();
      var attempts = 0;
      sync[1] = LanSettingsSync(
        prefs[1],
        onChanged: (keys) async {
          if (attempts++ == 0) throw StateError('test refresh');
        },
      );
      await prefs[0].setString(theme, 'light');
      await db[0].putConversation(
        Conversation(
          id: 'ok',
          title: 'test',
          createdAt: stamp,
          updatedAt: stamp,
        ),
      );
      final first = await transfer(ip, expectSaved: false);
      expect(first.first.report.settings.deferred, isTrue);
      expect(first.last.report.settings.deferred, isTrue);
      expect(first.first.report.settings.issue, LanSettingsIssue.refresh);
      expect(first.last.report.settings.issue, LanSettingsIssue.refresh);
      expect(await db[1].lanSettingsHistory(peer), isNull);
      expect((await db[1].getAllConversationSummaries()).single.id, 'ok');
      final next = await transfer(ip);
      expect(attempts, 2);
      expect(next.last.report.settings.checked, isTrue);
      expect(await db[1].lanSettingsHistory(peer), isNotNull);
      final history = LanReportHistory()
        ..add(first.last.report)
        ..add(next.last.report);
      expect(history.latest?.settings.deferred, isFalse);
      await BackupPortability.sanitizeDatabase(right.database);
      expect(await db[1].lanSettingsHistory(peer), isNull);
    },
  );

  test('a settings value larger than one frame is transferred once', () async {
    final ip = await address();
    if (ip == null) return;
    final text = 'data-' * (LanChannel.maxFrame ~/ 5 + 112);
    await prefs[0].setString('summary_prompt_v1', text);
    final first = await transfer(ip);
    expect(first.last.report.settings.received, 1);
    expect(prefs[1].getString('summary_prompt_v1') == text, isTrue);
    final base = await db[0].lanSettingsHistory(await db[1].lanGeneration());
    await prefs[0].setBool('use_dynamic_color_v1', true);
    final a = LanSettingsSnapshot(await prefs[0].snapshotForSync(), base);
    final changed = a.index(false);
    expect(changed, hasLength(1));
    expect(
      jsonEncode(a.values(changed.keys.toSet(), false)).length,
      lessThan(1000),
    );
    expect((await transfer(ip)).last.report.settings.received, 1);
    expect((await transfer(ip)).last.report.settings.hasActivity, isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'only one peer saved the last receipt, retry keeps earlier conflicts separate',
    () async {
      final ip = await address();
      if (ip == null) return;
      await prefs[0].setString(theme, 'system');
      await transfer(ip);
      final a = await db[0].lanGeneration();
      final b = await db[1].lanGeneration();
      final old = (await db[1].lanSettingsHistory(a))!;
      await prefs[0].setString(theme, 'dark');
      await prefs[1].setString(theme, 'light');
      await transfer(ip);
      // Simulate a disconnect just before this endpoint publishes the receipt.
      await db[1].rememberLanSettings(b, a, old);
      final round = await transfer(ip);
      expect(round.last.report.settings.held, 1);
      expect(prefs[0].getString(theme), 'dark');
      expect(prefs[1].getString(theme), 'light');
      await prefs[0].setString(theme, 'system');
      await transfer(ip);
      expect(prefs[1].getString(theme), 'system');
      await db[1].rememberLanSettings(b, a, 'invalid-local-cache');
      expect((await transfer(ip)).last.report.settings.checked, isTrue);
    },
  );

  test(
    'a rolled-back settings batch advances neither cache nor agreement',
    () async {
      final ip = await address();
      if (ip == null) return;
      final peer = await db[0].lanGeneration();
      await prefs[0].setMany({
        theme: 'dark',
        providers: config(['new']),
      });
      await right.database.customStatement(
        "CREATE TEMP TRIGGER fail_test BEFORE INSERT ON preference_rows "
        "WHEN NEW.key = 'theme_mode_v1' BEGIN SELECT RAISE(ABORT,'fixture'); END",
      );
      final partial = await transfer(ip, expectSaved: false);
      expect(partial.last.report.settings.deferred, isTrue);
      expect(partial.first.report.settings.issue, LanSettingsIssue.write);
      expect(partial.first.report.settings.sent, 0);
      expect(prefs[1].getString(theme), isNull);
      expect(prefs[1].getString(providers), '{}');
      expect(
        (await right.repository.readSnapshot()).entityCount(
          BusinessEntityKind.provider,
        ),
        0,
      );
      expect(await db[1].lanSettingsHistory(peer), isNull);
      await right.database.customStatement('DROP TRIGGER temp.fail_test');
      await transfer(ip);
      expect(prefs[1].getString(theme), 'dark');
      expect(readConfig(prefs[1])['models'], ['new']);
    },
  );

  test(
    'the app can resume a saved foreground pair with both endpoints edited offline',
    () async {
      final ip = await address();
      if (ip == null) return;
      final settings = [for (final p in prefs) SettingsProvider(p)];
      for (final s in settings) {
        addTearDown(s.dispose);
        await s.loaded;
      }
      final pairs = <int, AutoPair>{};
      final rounds = [<ChatSyncResult>[], <ChatSyncResult>[]];
      final errors = <Object>[];
      Future<void> until(bool Function() ready) async {
        for (int i = 0; i < 600; i++) {
          if (errors.isNotEmpty) throw errors.first;
          if (ready()) return;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        fail('Timed out waiting for paired app settings');
      }

      Future<void> connected(
        Future<void> Function(List<AutoLanSession>) work,
      ) async {
        final live = <AutoLanSession>[];
        final pending = <Future<void>>[];
        final initial = pairs.isEmpty;
        final invite = Completer<String>();
        for (final r in rounds) {
          r.clear();
        }
        var stopping = false;
        try {
          for (int i = 0; i < 2; i++) {
            final session = AutoLanSession(
              repository: db[i],
              root: root,
              cache: root,
              settings: LanSettingsSync(
                prefs[i],
                onChanged: settings[i].reloadFromLan,
              ),
              onPaired: (pair) async {
                pairs[i] = AutoPair.fromStorage(
                  jsonDecode(jsonEncode(pair.toStorage())) as LanMap,
                );
              },
              onReady: () {},
              onBusy: () {},
              onChanged: (_) async {},
              onRound: rounds[i].add,
              tryBegin: () => true,
              release: () {},
              debounce: const Duration(milliseconds: 45),
              heartbeat: const Duration(milliseconds: 350),
            );
            live.add(session);
            final join = initial && i == 1
                ? ChatInvite.parse(
                    await invite.future.timeout(const Duration(seconds: 8)),
                    automatic: true,
                  )
                : null;
            pending.add(
              session
                  .run(
                    host: initial && i == 0 ? ip : null,
                    join: join,
                    resume: initial ? null : pairs[i],
                    files: false,
                    onInvite: invite.complete,
                  )
                  .catchError((Object e) {
                    if (!stopping) errors.add(e);
                  }),
            );
          }
          await until(() => rounds.every((r) => r.isNotEmpty));
          await work(live);
          expect(errors, isEmpty);
          expect(
            rounds.expand((r) => r).any((r) => r.report.settings.deferred),
            isFalse,
          );
        } finally {
          stopping = true;
          for (final session in live) {
            session.close();
          }
          await Future.wait(pending);
        }
      }

      const provider = 'shared-account';
      final first = ProviderConfig.defaultsFor(provider).copyWith(
        enabled: true,
        models: ['one'],
        apiKey: 'sample-one',
        baseUrl: 'https://example.invalid',
      );
      await connected((live) async {
        await settings[0].setProviderConfig(provider, first);
        await settings[0].setCurrentModel(provider, 'one');
        await until(
          () =>
              settings[1].currentModelId == 'one' &&
              settings[1].getProviderConfig(provider).apiKey == 'sample-one',
        );
        expect(settings[1].getProviderConfig(provider).enabledModels, ['one']);
        await until(() => rounds.every((r) => r.length >= 2));
      });
      await settings[0].setProviderConfig(
        provider,
        first.copyWith(models: ['one', 'pc'], apiKey: 'sample-two'),
      );
      await settings[1].setProviderConfig(
        provider,
        first.copyWith(
          models: ['one', 'phone'],
          modelOverrides: {
            'phone': {'name': 'Offline'},
          },
        ),
      );
      await connected((live) async {
        for (final s in settings) {
          final cfg = s.getProviderConfig(provider);
          expect(cfg.enabledModels, unorderedEquals(['one', 'pc', 'phone']));
          expect(cfg.apiKey, 'sample-two');
          expect(cfg.modelOverrides['phone']['name'], 'Offline');
        }
        final count = rounds[1].length;
        live[1].syncNow();
        await until(() => rounds.every((r) => r.length > count));
        expect(rounds[1].last.report.settings.hasActivity, isFalse);
        await settings[1].resetCurrentModel();
        await until(() => settings[0].currentModelId == null);
      });
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test(
    'backup account types cross the encrypted link while local command grants do not',
    () async {
      final ip = await address();
      if (ip == null) return;
      const proxyHost = 'global_proxy_host_v1';
      const proxyPassword = 'global_proxy_password_v1';
      final auth = account(
        ['chat'],
        extra: {
          'oauthProvider': 'chatgpt',
          'oauthCredentials': {
            'accessToken': 'synthetic-access',
            'refreshToken': 'synthetic-refresh',
            'expiresAt': '2027-01-01T00:00:00.000Z',
            'sessionId': 'synthetic-session',
          },
          'multiKeyEnabled': true,
          'keyGroups': [
            {'id': 'test', 'name': 'Test', 'enabled': true},
          ],
          'apiKeys': [
            {
              'id': 'key',
              'key': 'synthetic-key',
              'groupId': 'test',
              'isEnabled': true,
            },
          ],
        },
      );
      await prefs[0].setMany({
        providers: jsonEncode({'demo': auth}),
        's3_config_v1':
            '{"accessKey":"fixture-user","secretKey":"fixture-secret"}',
        'mcp_servers_v1': jsonEncode([
          {
            'id': 'fixture-command',
            'name': 'Fixture',
            'command': 'uninstalled-test-only',
            'transport': 'stdio',
            'enabled': true,
            'env': {'DEMO': 'fixture'},
          },
        ]),
        proxyHost: 'first.invalid',
        proxyPassword: 'synthetic-first',
      });
      await prefs[1].setMany({
        proxyHost: 'other.invalid',
        proxyPassword: 'synthetic-other',
      });
      await transfer(ip);
      expect(readConfig(prefs[1]), auth);
      expect(
        prefs[1].getString('s3_config_v1'),
        prefs[0].getString('s3_config_v1'),
      );
      final command = jsonDecode(prefs[1].getString('mcp_servers_v1')!).single;
      expect(command['enabled'], isFalse);
      expect(command['env']['DEMO'], 'fixture');
      expect(prefs[1].getString(proxyHost), 'other.invalid');
      expect(prefs[1].getString(proxyPassword), 'synthetic-other');
      await prefs[0].setString(proxyPassword, 'synthetic-changed');
      await transfer(ip);
      expect(prefs[1].getString(proxyPassword), 'synthetic-other');
      await prefs[0].setMany({
        proxyHost: 'new.invalid',
        proxyPassword: 'synthetic-new',
      });
      await transfer(ip);
      expect(prefs[1].getString(proxyHost), 'new.invalid');
      expect(prefs[1].getString(proxyPassword), 'synthetic-new');
      await prefs[0].remove(proxyPassword);
      await transfer(ip);
      expect(prefs[1].getString(proxyPassword), isNull);
      expect((await transfer(ip)).last.report.settings.hasActivity, isFalse);
    },
  );

  test(
    'invalid incoming settings are rejected without touching preferences',
    () async {
      await prefs[0].setString(theme, 'dark');
      final a = LanSettingsSnapshot(await prefs[0].snapshotForSync(), null);
      final b = LanSettingsSnapshot(await prefs[1].snapshotForSync(), null);
      final index = a.index(true);
      final values = a.values(b.need(index), true);
      final value = values.values.single;
      value['path'] = ['backup_install_id_v1'];
      expect(() => b.merge(index, values, true), throwsFormatException);
      value['path'] = [theme];
      value['value'] = 'modified';
      expect(() => b.merge(index, values, true), throwsFormatException);
      expect(prefs[1].containsKey(theme), isFalse);
      expect(prefs[1].containsKey('backup_install_id_v1'), isFalse);
    },
  );

  test(
    'a different business database never contributes settings to the active chat pair',
    () async {
      final ip = await address();
      if (ip == null) return;
      sync[1] = LanSettingsSync(prefs[0]);
      await prefs[0].setString(theme, 'dark');
      final report = await transfer(ip, expectSaved: false);
      for (final r in report) {
        expect(r.report.settings.issue, LanSettingsIssue.unavailable);
      }
      expect(prefs[1].containsKey(theme), isFalse);
      expect(
        await db[1].lanSettingsHistory(await db[0].lanGeneration()),
        isNull,
      );
    },
  );
}
