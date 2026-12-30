/// The long explanation of a setting, folded until somebody asks for it.
///
/// A setting says what it does in one short line. Everything beyond that line
/// stands under "Show more", which unfolds it right there and folds it again.
/// What leaves the device, what costs money and what cannot be undone never
/// goes in here: that is the short line, or a line of its own.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import 'localisation.dart';

/// "Show more", and [text] above it once it was tapped.
///
/// Goes *under* the row or the line it explains, never inside it: a
/// `SwitchListTile` is one node to a screen reader and one target to a thumb,
/// so a button in its subtitle could not be reached by the one and would flip
/// the switch for the other.
class ShowMore extends StatefulWidget {
  const ShowMore(
    this.text, {
    super.key,
    this.about,
    this.start = 0,
    this.centered = false,
    this.color,
  });

  /// Where the words of a row with its own padding start.
  static const double inRow = WeftSpace.lg;

  /// Where the words of such a row start behind its icon.
  static double besideIcon(BuildContext context) =>
      inRow + besideIconFlush(context);

  /// Where they start behind a radio button, which is wider than an icon.
  static double besideRadio(BuildContext context) =>
      besideIcon(context) + 16 + Theme.of(context).visualDensity.horizontal * 4;

  /// Where they start behind an icon in a row without a padding: the icon and
  /// the gap a `ListTile` leaves after it, which is smaller on a computer.
  static double besideIconFlush(BuildContext context) {
    final theme = Theme.of(context);
    return 24 +
        (theme.listTileTheme.horizontalTitleGap ?? 16) +
        theme.visualDensity.horizontal * 2;
  }

  /// What unfolds.
  final String text;

  /// The name of what is explained, for a screen reader: a page has several
  /// of these buttons, and "Show more" alone does not say of what.
  final String? about;

  /// Distance from the start edge, so that it lines up with the words above.
  final double start;

  /// Under a centred text.
  final bool centered;

  /// The colour of the words, on a ground of its own such as a notice.
  final Color? color;

  @override
  State<ShowMore> createState() => _ShowMoreState();
}

class _ShowMoreState extends State<ShowMore>
    with AutomaticKeepAliveClientMixin {
  bool _open = false;

  /// An unfolded text stays unfolded while the list scrolls past it.
  @override
  bool get wantKeepAlive => _open;

  void _toggle() {
    setState(() => _open = !_open);
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;
    final about = widget.about;
    final label = _open ? l10n.showLess : l10n.showMore;
    final action = widget.color ?? context.colors.primary;

    final button = WeftFocusable(
      label: about == null
          ? label
          : _open
          ? l10n.showLessAbout(about)
          : l10n.showMoreAbout(about),
      expanded: _open,
      onTap: _toggle,
      borderRadius: WeftRadius.allSm,
      ringInset: 0,
      // The target reaches down into the gap before the next row, so the
      // words can stand close to the line they belong to.
      child: WeftTapTarget(
        alignment: widget.centered
            ? Alignment.topCenter
            : AlignmentDirectional.topStart,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: WeftSpace.xs),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  style: context.text.bodySmall?.copyWith(
                    color: action,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                size: 18,
                color: action,
              ),
            ],
          ),
        ),
      ),
    );

    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: widget.start,
        end: widget.start > 0 ? WeftSpace.lg : 0,
      ),
      // Takes the width, so that it stands at the start in a column that
      // centres its children too.
      child: Align(
        alignment: widget.centered
            ? Alignment.topCenter
            : AlignmentDirectional.topStart,
        heightFactor: 1,
        child: AnimatedSize(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : WeftMotion.fast,
          alignment: AlignmentDirectional.topStart,
          child: Column(
            crossAxisAlignment: widget.centered
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: [
              if (_open)
                Padding(
                  padding: const EdgeInsets.only(top: WeftSpace.xs),
                  child: Text(
                    widget.text,
                    textAlign: widget.centered ? TextAlign.center : null,
                    style: context.text.bodySmall?.copyWith(
                      color: widget.color ?? context.colors.onSurfaceVariant,
                    ),
                  ),
                ),
              button,
            ],
          ),
        ),
      ),
    );
  }
}

/// The [gap] after a [ShowMore], less the empty space its tap target already
/// leaves under the words, so that folding a text does not leave a hole.
class ShowMoreGap extends StatelessWidget {
  const ShowMoreGap(this.gap, {super.key});

  final double gap;

  /// How much of the button's height is empty, below its words.
  static double _empty(BuildContext context) {
    final target = context.isDesktop
        ? kWeftMinPointerTarget
        : kWeftMinTapTarget;
    final style = context.text.bodySmall;
    final line = MediaQuery.textScalerOf(
      context,
    ).scale((style?.fontSize ?? 12) * (style?.height ?? 1.3));
    return math.max(0, target - 2 * WeftSpace.xs - math.max(18, line));
  }

  @override
  Widget build(BuildContext context) =>
      SizedBox(height: math.max(0, gap - _empty(context)));
}

/// A line on a page of its own, with the rest of it under "Show more".
class ShortText extends StatelessWidget {
  const ShortText(
    this.text, {
    super.key,
    required this.more,
    this.about,
    this.style,
    this.textAlign,
  });

  final String text;

  /// The rest, or null when [text] says it all.
  final String? more;
  final String? about;
  final TextStyle? style;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final centered = textAlign == TextAlign.center;
    return Column(
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, style: style, textAlign: textAlign),
        if (more case final more?)
          ShowMore(more, about: about, centered: centered),
      ],
    );
  }
}
