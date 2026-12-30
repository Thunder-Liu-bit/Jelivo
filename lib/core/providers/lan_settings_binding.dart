import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../database/backup_content_filter.dart';
import '../database/business_preferences.dart';
import '../models/backup_scope.dart';
import '../services/lan/lan_settings.dart';
import '../services/skills/skills_service.dart';
import 'assistant_provider.dart';
import 'backup_reminder_provider.dart';
import 'environment_provider.dart';
import 'instruction_injection_group_provider.dart';
import 'instruction_injection_provider.dart';
import 'mcp_provider.dart';
import 'memory_provider.dart';
import 'memory_provider_v2.dart';
import 'quick_phrase_provider.dart';
import 'settings_provider.dart';
import 'tag_provider.dart';
import 'tts_provider.dart';
import 'user_provider.dart';
import 'workspace_provider.dart';
import 'world_book_provider.dart';

/// Bound once above both dialogs. A completed write still refreshes the app if
/// the dialog closes or the socket is lost before its peer receives the ACK.
LanSettingsSync createLanSettingsSync(BuildContext context) {
  final settings = context.read<SettingsProvider>();
  final assistants = context.read<AssistantProvider>();
  return LanSettingsSync(
    context.read<BusinessPreferences>(),
    ready: () async {
      await settings.loaded;
      await assistants.loaded;
    },
    onChanged: (keys) async {
      if (!context.mounted) return;
      final categories = keys.map(BackupContentFilter.categoryForKey).toSet();
      bool any(String prefix) => keys.any((key) => key.startsWith(prefix));
      final updates = <Future<void>>[];
      if (categories.any(
        const {
          BackupCategory.settings,
          BackupCategory.providers,
          BackupCategory.searchServices,
          BackupCategory.speechServices,
          BackupCategory.memories,
        }.contains,
      )) {
        updates.add(settings.reloadFromLan(keys));
      }
      if (categories.contains(BackupCategory.assistants)) {
        updates.add(assistants.reloadFromLan());
        if (any('assistant_tag')) {
          updates.add(context.read<TagProvider>().reloadFromLan());
        }
      }
      if (keys.contains('user_name') || any('avatar_')) {
        updates.add(context.read<UserProvider>().reloadFromLan());
      }
      if (any('backup_reminder_')) {
        updates.add(context.read<BackupReminderProvider>().load());
      }
      if (any('environment_')) {
        updates.add(context.read<EnvironmentProvider>().reloadFromLan());
      }
      if (any('tts_')) context.read<TtsProvider>().reloadFromLan();
      if (categories.contains(BackupCategory.mcp)) {
        updates.add(context.read<McpProvider>().reloadFromLan());
      }
      if (categories.contains(BackupCategory.workspaces)) {
        updates.add(context.read<WorkspaceProvider>().reloadFromLan());
      }
      if (categories.contains(BackupCategory.skills)) {
        updates.add(context.read<SkillsService>().reloadFromLan());
      }
      if (categories.contains(BackupCategory.quickPhrases)) {
        updates.add(context.read<QuickPhraseProvider>().loadAll());
      }
      if (categories.contains(BackupCategory.worldBooks)) {
        updates.add(context.read<WorldBookProvider>().loadAll());
      }
      if (categories.contains(BackupCategory.instructions)) {
        updates.add(context.read<InstructionInjectionProvider>().loadAll());
        updates.add(
          context
              .read<InstructionInjectionGroupProvider>()
              .reloadFromPreferences(),
        );
      }
      if (keys.contains('assistant_memories_v1')) {
        updates.add(context.read<MemoryProvider>().loadAll());
      }
      if (keys.contains('memory_entries_v1') ||
          keys.contains('user_profile_fields_v1')) {
        updates.add(context.read<MemoryProviderV2>().reloadCurrentScope());
      }
      await Future.wait(updates);
    },
  );
}
