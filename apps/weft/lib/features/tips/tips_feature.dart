import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_core/weft_core.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/tip_providers.dart';
import 'discover_page.dart';

/// Tips, as the shell sees them: the Discover page in Settings, and the chat
/// list to notice what speaks for one. The card itself reaches the chat list
/// through `attentionPartsProvider`.
class TipsFeature extends SennitFeature {
  const TipsFeature();

  @override
  String get id => 'tips';

  @override
  List<SettingsEntry> settingsEntries(FeatureContext c) => [
    if (c.read(tipsSupportedProvider))
      SettingsEntry(
        id: 'tips/discover',
        section: SettingsSection.start,
        icon: Icons.lightbulb_rounded,
        title: (context) => context.l10n.discoverTitle,
        page: (_) => const DiscoverPage(),
        summary: (_) => const _DiscoverSummary(),
        searchRows: (context) => [
          (
            title: context.l10n.discoverTipsSwitch,
            subtitle: context.l10n.discoverTipsSwitchHint,
          ),
        ],
      ),
  ];

  @override
  void onChats(FeatureContext c, List<Chat> chats) =>
      c.read(tipSignsProvider)?.onChats(chats);
}

/// How many features there are to find.
class _DiscoverSummary extends ConsumerWidget {
  const _DiscoverSummary();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final left = ref.watch(
      discoverableTipsProvider.select((tips) => tips.length),
    );
    return Text(
      left == 0
          ? context.l10n.discoverSubtitleNone
          : context.l10n.discoverSubtitle(left),
    );
  }
}
