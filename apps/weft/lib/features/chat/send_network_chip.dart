import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart';

/// "Which app does this actually go out on?", as a chip.
///
/// Lives in its own file because the answer has to be given in two places now:
/// the composer, where it has always been, and the attachment preview sheet,
/// where a share of six photos is about to leave on whichever network is
/// selected. Two chips that could disagree would be worse than none.
class SendNetworkChip extends ConsumerWidget {
  const SendNetworkChip({
    super.key,
    required this.chat,
    required this.current,
    required this.onPick,
    this.networks,
    this.compact = false,
  });

  final Chat chat;
  final ChatNetwork current;
  final ValueChanged<ChatNetwork> onPick;

  /// The legs actually offered, or null for all of [Chat.networks].
  ///
  /// Narrowed by the share sheet to the networks that can carry the file being
  /// shared. A menu that lists Signal for a 200 MB video is a menu whose entries
  /// are not all choices — picking that one is picking a send that fails — and
  /// the WhatsApp leg beside it reaches the same person.
  final List<ChatNetwork>? networks;

  /// Just the glyph, no pill or chevron: the phone composer puts the chip
  /// inside its field, where every point it takes is a point of text.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final headers = ref.watch(mediaHeadersProvider);
    final accent = context.palette.networkColor(current);

    // The chip is one control and has to be one node, and left alone it is
    // neither. Everything it paints is silent — a glyph deliberately given no
    // label because the tooltip already names the network, and a bare chevron —
    // so the `Tooltip` and the `InkWell` that `PopupMenuButton` wraps around it
    // have no node of their own to annotate, and both merge into the nearest
    // one that exists. On a device that node was the whole conversation: the
    // chat's body announced itself as "Send via Signal" and was tappable
    // across every bubble in the thread. Merging gives them a boundary the size
    // of the chip to attach to.
    return MergeSemantics(
      child: PopupMenuButton<ChatNetwork>(
        // The current leg, not just the verb. "Send via…" never said *what is
        // selected right now*, and the only other indication is an 18dp logo —
        // so the one fact this chip exists to state was the one it withheld.
        tooltip: context.l10n.chatSendVia(chat.entryFor(current).label),
        onSelected: onPick,
        itemBuilder: (context) => [
          for (final n in networks ?? chat.networks)
            PopupMenuItem(
              value: n,
              height: context.isDesktop
                  ? MacMetrics.menuItemHeight
                  : kMinInteractiveDimension,
              // The tick beside the current entry is purely visual; `selected`
              // is how a reader is told which of the legs it is already on.
              child: Semantics(
                selected: n == current,
                container: true,
                excludeSemantics: true,
                label: chat.entryFor(n).label,
                child: Row(
                  children: [
                    NetworkGlyph.entry(
                      chat.entryFor(n),
                      size: 20,
                      imageHeaders: headers,
                    ),
                    const SizedBox(width: WeftSpace.md),
                    Flexible(
                      child: Text(
                        chat.entryFor(n).label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (n == current) ...[
                      const Spacer(),
                      Icon(Icons.check_rounded, size: 16, color: accent),
                    ],
                  ],
                ),
              ),
            ),
        ],
        // 56×36 as painted, which the guideline sweep could not see until the
        // node above stopped being the size of the screen: a control whose tap
        // lives on the whole conversation trivially passes a size check. Inside
        // the merge boundary, where the node's rect is the box a thumb has to
        // find.
        child: compact
            ? WeftTapTarget(
                child: Padding(
                  padding: const EdgeInsets.all(WeftSpace.sm),
                  child: NetworkGlyph(
                    network: current,
                    bridge: chat.entryFor(current).bridge,
                    imageHeaders: headers,
                    size: 20,
                    semanticsLabel: '',
                  ),
                ),
              )
            : WeftTapTarget(
                child: AnimatedContainer(
                  duration: WeftMotion.fast,
                  curve: WeftMotion.standard,
                  // A phone's chip is 36 points tall and sits beside a 48-point
                  // field. On a desktop the field is 24, and the same chip towers
                  // over the composer — the tallest thing in the row, and the one
                  // that matters least.
                  padding: context.isDesktop
                      ? const EdgeInsets.symmetric(
                          horizontal: WeftSpace.dense,
                          vertical: WeftSpace.xxs,
                        )
                      : const EdgeInsets.symmetric(
                          horizontal: WeftSpace.sm,
                          vertical: WeftSpace.sm,
                        ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.15),
                    borderRadius: WeftRadius.pill,
                    border: Border.all(color: accent.withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // The button's own label says the network; the glyph repeating it
                      // would announce "WhatsApp" twice in a row.
                      NetworkGlyph(
                        network: current,
                        bridge: chat.entryFor(current).bridge,
                        imageHeaders: headers,
                        size: context.isDesktop ? 15 : 18,
                        semanticsLabel: '',
                      ),
                      SizedBox(width: context.isDesktop ? 2 : WeftSpace.xs),
                      Icon(
                        Icons.expand_more_rounded,
                        size: context.isDesktop ? 13 : 16,
                        color: accent,
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}
