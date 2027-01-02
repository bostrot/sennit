import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

/// What a card about merged chats is coloured with: [hue] where the design
/// tints its cards, and the fill at [index] where it has loud ones.
typedef MergeHue = ({int index, Color hue});

/// The colours for [hue] in the chosen design.
WeftTodoTone mergeTone(BuildContext context, MergeHue hue) =>
    context.palette.loud.isEmpty
    ? cardTone(context, hue.hue)
    : loudTone(context, hue.index);

/// A colour for each of [people], given as the networks they are on: that of
/// one of them, the one seen least so far, or nearly everybody would be green.
List<MergeHue> mergeHues(
  BuildContext context,
  Iterable<List<ChatNetwork>> people,
) {
  final seen = <Color, int>{};
  final hues = <MergeHue>[];
  for (final networks in people) {
    var hue = context.colors.primary;
    int? least;
    for (final color in networks.map(context.palette.networkColor)) {
      final times = seen[color] ?? 0;
      if (least != null && times >= least) continue;
      least = times;
      hue = color;
    }
    seen[hue] = (seen[hue] ?? 0) + 1;
    hues.add((index: hues.length, hue: hue));
  }
  return hues;
}

/// A card in [tone], with the corners of the chosen design.
class MergeCard extends StatelessWidget {
  const MergeCard({
    super.key,
    required this.tone,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(WeftSpace.lg),
  });

  final WeftTodoTone tone;
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final body = Padding(padding: padding, child: child);
    return Material(
      color: tone.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: context.design.card.radius,
        side: tone.outline.a == 0
            ? BorderSide.none
            : BorderSide(color: tone.outline, width: 2),
      ),
      child: onTap == null
          ? body
          : MergeSemantics(
              child: InkWell(onTap: onTap, child: body),
            ),
    );
  }
}
