import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import '../../app/localisation.dart';

import '../../app/providers.dart';
import '../../services/status/status_feed.dart';
import 'status_viewer.dart';

/// The story ring row over the inbox: one avatar per person with a current
/// story, on whichever networks they posted it. Draws nothing when no bridge
/// delivers stories, the toggle is off, or nobody has posted in a day.
class StatusBar extends ConsumerWidget {
  const StatusBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(statusFeedProvider).value ?? const [];
    if (entries.isEmpty) return const SizedBox.shrink();
    final headers = ref.watch(mediaHeadersProvider);

    return SizedBox(
      height: 92,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
        itemCount: entries.length,
        itemBuilder: (context, index) {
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
                    subtitle: Text(context.l10n.statusHideSubtitle),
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
