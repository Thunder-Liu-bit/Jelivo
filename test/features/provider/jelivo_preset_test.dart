import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/core/providers/settings_provider.dart';
import 'package:Kelivo/features/provider/provider_presets.dart';
import 'package:Kelivo/features/provider/widgets/provider_sponsor_card.dart';
import 'package:Kelivo/features/settings/pages/sponsor_page.dart';
import 'package:Kelivo/l10n/app_localizations.dart';
import 'package:Kelivo/utils/brand_assets.dart';

void main() {
  test(
    'every locale uses the same provider keys, order and sponsor artwork',
    () async {
      for (final locale in AppLocalizations.supportedLocales) {
        final labels = await AppLocalizations.delegate.load(locale);
        final providers = providerPresets(labels);
        expect(
          providers.map((e) => e.key),
          SettingsProvider.builtInProviderKeysInOrder,
        );
        expect(providers[9].name, labels.providerNaapiNewName);
        for (final key in ['钠API', '钠API 新站']) {
          expect(BrandAssets.assetForName(key), 'assets/icons/naapi.png');
        }
        expect(labels.providerSponsorNaapiNewDescription, contains('naapi.cc'));
        expect(labels.providerSponsorNaapiNewDescription, contains('a17.top'));
      }
    },
  );

  for (final inline in [true, false]) {
    testWidgets('both sites are distinct on ${inline ? 'mobile' : 'desktop'}', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    ProviderSponsorCard(providerKey: '钠API', inline: inline),
                    ProviderSponsorCard(providerKey: '钠API 新站', inline: inline),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('额度不通用', findRichText: true), findsWidgets);
      expect(find.textContaining('Jelivo', findRichText: true), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('support code is a bundled Jelivo image, also in dark mode', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SponsorPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.image(const AssetImage('assets/jelivo-wechat.png')),
      findsOneWidget,
    );
    expect(find.byType(ProviderSponsorCard), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
