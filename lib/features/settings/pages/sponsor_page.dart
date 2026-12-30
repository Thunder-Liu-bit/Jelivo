import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../theme/app_font_weights.dart';
import '../../provider/widgets/provider_sponsor_card.dart';

class SponsorPage extends StatelessWidget {
  const SponsorPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsPageSponsor)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: const JelivoSupport(),
          ),
        ),
      ),
    );
  }
}

/// Shared by the mobile page and the desktop dialog. The donation code
/// ships with the signed build and never depends on a remote sponsor feed.
class JelivoSupport extends StatelessWidget {
  const JelivoSupport({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
              child: Column(
                children: [
                  Text(
                    l10n.sponsorPageWeChatTitle,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: AppFontWeights.semibold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.asset(
                      'assets/jelivo-wechat.png',
                      width: 216,
                      height: 216,
                      fit: BoxFit.contain,
                      semanticLabel: l10n.sponsorPageWeChatSubtitle,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l10n.sponsorPageScanQrHint,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Text(
          l10n.sponsorPageSponsorsSectionTitle,
          style: TextStyle(fontSize: 15, fontWeight: AppFontWeights.semibold),
        ),
        const SizedBox(height: 10),
        const ProviderSponsorCard(providerKey: '钠API'),
        const ProviderSponsorCard(providerKey: '钠API 新站'),
      ],
    );
  }
}
