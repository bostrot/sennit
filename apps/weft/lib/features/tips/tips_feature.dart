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
        section: SettingsSection.about,
        icon: Icons.explore_outlined,
        title: (context) => context.l10n.discoverTitle,
        page: (_) => const DiscoverPage(),
        tile: (_) => const _DiscoverTile(),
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

class _DiscoverTile extends ConsumerWidget {
  const _DiscoverTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final left = ref.watch(
      discoverableTipsProvider.select((tips) => tips.length),
    );
    return ListTile(
      leading: const Icon(Icons.explore_outlined),
      title: Text(context.l10n.discoverTitle),
      subtitle: Text(
        left == 0
            ? context.l10n.discoverSubtitleNone
            : context.l10n.discoverSubtitle(left),
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const DiscoverPage())),
    );
  }
}
