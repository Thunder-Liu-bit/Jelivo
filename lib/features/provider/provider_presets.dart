import '../../core/providers/settings_provider.dart';
import '../../l10n/app_localizations.dart';

/// Preset IDs are stable across locales, backups and LAN peers.
List<({String name, String key})> providerPresets(AppLocalizations l10n) => [
  for (final key in SettingsProvider.builtInProviderKeysInOrder)
    (
      key: key,
      name: switch (key) {
        'Aliyun' => l10n.providersPageAliyunName,
        'Zhipu AI' => l10n.providersPageZhipuName,
        'ByteDance' => l10n.providersPageByteDanceName,
        'SiliconFlow' => l10n.providersPageSiliconFlowName,
        'Vercel' => 'Vercel AI Gateway',
        '钠API 新站' => l10n.providerNaapiNewName,
        _ => key,
      },
    ),
];
