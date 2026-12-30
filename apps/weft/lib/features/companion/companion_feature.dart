import 'package:flutter/material.dart';
import 'package:weft_core/weft_core.dart';

import '../../app/companion_providers.dart';
import '../../app/companion_tools_providers.dart';
import '../../app/localisation.dart';
import '../settings/companion_screen.dart';

/// The AI companion, as the shell sees it: a page under AI features, and a
/// next message to plan once there is a session.
///
/// An adapter over the code where it lives today; the code itself moves into
/// a package of its own in a later step.
class CompanionFeature extends SennitFeature {
  const CompanionFeature();

  @override
  String get id => 'companion';

  @override
  List<SettingsEntry> settingsEntries(FeatureContext c) => [
    SettingsEntry(
      id: 'companion/settings',
      section: SettingsSection.aiFeatures,
      icon: Icons.auto_awesome_rounded,
      title: (context) => context.l10n.companionTitle,
      // Not gated: the page says itself that it needs Sennit Pro.
      page: (_) => const CompanionScreen(),
      searchRows: (context) {
        final l10n = context.l10n;
        return [
          (
            title: l10n.companionEnableTitle,
            subtitle: l10n.companionSettingsIntro,
          ),
          (
            title: l10n.companionShowInList,
            subtitle: l10n.companionShowInListBody,
          ),
          (
            title: l10n.companionKeepOnTop,
            subtitle: l10n.companionKeepOnTopBody,
          ),
          (
            title: l10n.companionPersonalityTitle,
            subtitle: l10n.companionPersonalitySubtitle,
          ),
          (
            title: l10n.companionReachOutTitle,
            subtitle: l10n.companionReachOutSubtitle,
          ),
          (
            title: l10n.companionQuietFrom,
            subtitle: l10n.companionQuietSubtitle,
          ),
          (
            title: l10n.companionToolsReadTitle,
            subtitle: l10n.companionToolsReadBody,
          ),
          (
            title: l10n.companionToolsWriteTitle,
            subtitle: l10n.companionToolsWriteBody,
          ),
          (
            title: l10n.companionServerAdd,
            subtitle: l10n.companionServersBody(l10n.companionDefaultName),
          ),
          (
            title: l10n.companionModeTitle,
            subtitle: l10n.companionModeSubtitle(l10n.companionDefaultName),
          ),
          (
            title: l10n.companionDeleteAllTitle,
            subtitle: l10n.companionDeleteAllSubtitle,
          ),
        ];
      },
    ),
  ];

  /// The companion's next message. A no-op until the user turns it on.
  @override
  Future<void> onSignedIn(FeatureContext c) async {
    await c.read(companionToolsAccountProvider)();
    await c.read(companionServiceProvider).plan();
  }

  @override
  Future<void> onSignedOut(FeatureContext c) =>
      c.read(companionServiceProvider).clear();
}
