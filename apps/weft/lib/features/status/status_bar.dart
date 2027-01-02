import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import '../../app/localisation.dart';

import '../../app/providers.dart';
import '../../app/settings_paths.dart';
import '../../services/status/status_feed.dart';
import 'status_viewer.dart';

/// The story ring row over the inbox: one avatar per person with a current
/// story, on whichever networks they posted it. Draws nothing when no bridge
/// delivers stories, the toggle is off, or nobody has posted in a day.
class StatusBar extends ConsumerWidget {
  const StatusBar({super.key, this.before = const [], this.except = const {}});

  /// Stands in the row before the rings, and keeps it there without any.
  final List<Widget> before;

  /// The chats whose status is shown some other way.
  final Set<String> except;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(statusFeedProvider).value ?? const [];
    final entries = except.isEmpty
        ? all
        : [
            for (final entry in all)
              if (!except.contains(entry.chatId)) entry,
          ];
    if (entries.isEmpty && before.isEmpty) return const SizedBox.shrink();
    final headers = ref.watch(mediaHeadersProvider);

    return SizedBox(
      // A name in large text is taller than what the ring leaves it.
      height: math.max(
        92,
        72 + MediaQuery.textScalerOf(context).scale(11) * 1.5,
      ),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
        itemCount: before.length + entries.length,
        itemBuilder: (context, i) {
          if (i < before.length) return before[i];
          final index = i - before.length;
          final entry = entries[index];
          return _StatusRing(
            entry: entry,
            headers: headers,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    StatusViewer(entries: entries, initialIndex: index),
              ),
            ),
            onLongPress: () async {
              final hide = await showWeftPanel<bool>(
                context: context,
                showDragHandle: true,
                builder: (context) => SafeArea(
                  child: ListTile(
                    leading: const Icon(Icons.visibility_off_outlined),
                    title: Text(
                      context.l10n.statusHideSender(entry.senderName),
                    ),
                    subtitle: Text(
                      context.l10n.statusHideSubtitle(
                        SettingsPaths.statuses(context.l10n),
                      ),
                    ),
                    onTap: () => Navigator.of(context).pop(true),
                  ),
                ),
              );
              if (hide == true) {
                ref
                    .read(hiddenStatusSendersProvider.notifier)
                    .hideAll(entry.senderIds);
              }
            },
          );
        },
      ),
    );
  }
}

/// What holding someone with a status offers where their chat and their
/// status are one picture.
Future<void> showStatusMenu(
  BuildContext context,
  WidgetRef ref,
  StatusEntry entry, {
  required VoidCallback onPeek,
}) async {
  final hidden = ref.read(hiddenStatusSendersProvider.notifier);
  final entries = ref.read(statusFeedProvider).value ?? [entry];
  final l10n = context.l10n;
  final chosen = await showWeftPanel<VoidCallback>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.donut_large_rounded),
            title: Text(l10n.statusView),
            onTap: () => Navigator.of(sheet).pop(
              () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => StatusViewer(
                    entries: entries,
                    initialIndex: math.max(
                      0,
                      entries.indexWhere((e) => e.key == entry.key),
                    ),
                  ),
                ),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.visibility_outlined),
            title: Text(l10n.inboxMenuPeek),
            onTap: () => Navigator.of(sheet).pop(onPeek),
          ),
          ListTile(
            leading: const Icon(Icons.visibility_off_outlined),
            title: Text(l10n.statusHideSender(entry.senderName)),
            subtitle: Text(
              l10n.statusHideSubtitle(SettingsPaths.statuses(l10n)),
            ),
            onTap: () =>
                Navigator.of(sheet).pop(() => hidden.hideAll(entry.senderIds)),
          ),
        ],
      ),
    ),
  );
  if (context.mounted) chosen?.call();
}

class _StatusRing extends StatelessWidget {
  const _StatusRing({
    required this.entry,
    required this.onTap,
    this.onLongPress,
    this.headers,
  });

  final StatusEntry entry;
  final Map<String, String>? headers;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final firstName = entry.senderName.split(' ').first;

    return WeftFocusable(
      button: true,
      onTap: onTap,
      onLongPress: onLongPress,
      onLongPressHint: context.l10n.statusLongPressHint,
      label: semanticsSentence([
        context.l10n.statusRingSemantics(entry.senderName),
        context.l10n.statusUpdateCount(entry.messages.length),
        for (final network in entry.networks) network.label,
        if (entry.allSeen) context.l10n.storyRingSeen,
      ]),
      borderRadius: WeftRadius.allMd,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // The ring is the point: it is what says "unseen story" the way
            // every story UI has taught people to read it. In the colours of
            // the networks the stories came from, and grey once watched.
            Container(
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: entry.allSeen ? context.colors.outlineVariant : null,
                gradient: entry.allSeen
                    ? null
                    : SweepGradient(
                        colors: [
                          for (final network in entry.networks)
                            context.palette.networkColor(network),
                          context.colors.primary,
                          context.palette.networkColor(entry.networks.first),
                        ],
                      ),
              ),
              child: Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: context.colors.surface,
                  shape: BoxShape.circle,
                ),
                child: WeftAvatar(
                  label: entry.senderName,
                  imageUrl: entry.avatarUrl,
                  imageHeaders: headers,
                  size: 52,
                  showNetworkBadge: false,
                  // Inside a round ring whatever shape the design has.
                  shape: WeftAvatarShape.circle,
                ),
              ),
            ),
            const SizedBox(height: WeftSpace.xs),
            SizedBox(
              width: 64,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // One glyph per network the stories came from: the same
                  // person on WhatsApp and Instagram is one ring, two marks.
                  for (final network in entry.networks) ...[
                    NetworkGlyph(network: network, size: 10),
                    const SizedBox(width: 2),
                  ],
                  Flexible(
                    child: Text(
                      firstName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: context.text.labelSmall,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
