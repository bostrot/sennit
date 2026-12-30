/// The long explanation of a setting, folded until somebody asks for it.
///
/// A setting says what it does in one short line. What is worth a tap beyond
/// that stands behind "More" at the end of the line, unfolds as its next
/// sentences and folds again. What leaves the device, what costs money and
/// what cannot be undone never goes in here: that is the short line itself.
/// What only repeats the line, or what nobody would miss, goes nowhere.
library;

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import 'localisation.dart';

/// A line that goes on once somebody taps it.
///
/// The word "More" stands at the end of the text and wraps with it. The whole
/// text is the button, so the thumb has room without the lines being pushed
/// apart. Inside a row with a tap of its own use [MoreTile]: a
/// `SwitchListTile` is one node to a screen reader, which would swallow this
/// one.
class ShortText extends StatefulWidget {
  const ShortText(
    this.text, {
    super.key,
    this.more,
    this.style,
    this.actionColor,
    this.below = 0,
    this.header = false,
    this.label,
    this.frame,
  });

  final String text;

  /// The sentences that go on after [text], or null when it says it all.
  final String? more;

  final TextStyle? style;

  /// The colour of "More", on a ground of its own such as a notice.
  final Color? actionColor;

  /// The gap to what comes next. Part of the button, so that a single line is
  /// tall enough for a thumb.
  final double below;

  /// Whether it is a section's heading to a screen reader.
  final bool header;

  /// What a screen reader reads for the words shown, if not just those.
  final String Function(String shown)? label;

  /// Puts the words into what belongs to the same button: a title above them,
  /// an icon beside them.
  final Widget Function(Widget words)? frame;

  @override
  State<ShortText> createState() => _ShortTextState();
}

class _ShortTextState extends State<ShortText>
    with AutomaticKeepAliveClientMixin {
  bool _open = false;

  /// An unfolded text stays unfolded while the list scrolls past it.
  @override
  bool get wantKeepAlive => _open;

  void _toggle() {
    setState(() => _open = !_open);
    updateKeepAlive();
  }

  /// [text] and then [more], as one paragraph: a line without its full stop
  /// gets one before the next sentence starts.
  static String _joined(String text, String more, String language) {
    final ended = RegExp(r'[.!?…。！？।؟]["”»“)]?$').hasMatch(text);
    final stop = switch (language) {
      'zh' => '。',
      'hi' => '।',
      _ => '.',
    };
    return '$text${ended ? '' : stop}${language == 'zh' ? '' : ' '}$more';
  }

  Widget _framed(Widget words) => Padding(
    padding: EdgeInsets.only(bottom: widget.below),
    child: widget.frame?.call(words) ?? words,
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final more = widget.more;
    final label = widget.label;
    if (more == null) {
      final plain = _framed(Text(widget.text, style: widget.style));
      if (label == null && !widget.header) return plain;
      return Semantics(
        container: true,
        header: widget.header,
        label: label?.call(widget.text) ?? widget.text,
        excludeSemantics: true,
        child: plain,
      );
    }

    final l10n = context.l10n;
    final language = Localizations.localeOf(context).languageCode;
    final shown = _open ? _joined(widget.text, more, language) : widget.text;
    final action = _open ? l10n.showLess : l10n.showMore;
    final color = widget.actionColor ?? context.colors.primary;
    final style = DefaultTextStyle.of(context).style.merge(widget.style);

    final words = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '$shown '),
          // One piece, so that the arrow never wraps away from its word.
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            // The paragraph scales what stands in it.
            child: MediaQuery.withNoTextScaling(
              child: Text.rich(
                TextSpan(
                  text: action,
                  children: [
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Icon(
                        _open
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: (style.fontSize ?? 14) * 1.2,
                        color: color,
                      ),
                    ),
                  ],
                ),
                style: style.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
      style: widget.style,
    );

    return AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : WeftMotion.fast,
      alignment: AlignmentDirectional.topStart,
      child: WeftFocusable(
        label: '${label?.call(shown) ?? shown} $action',
        header: widget.header,
        expanded: _open,
        onTap: _toggle,
        borderRadius: WeftRadius.allSm,
        child: WeftTapTarget(
          alignment: AlignmentDirectional.topStart,
          child: _framed(words),
        ),
      ),
    );
  }
}

/// A settings row whose line goes on behind "More".
///
/// Looks like a `SwitchListTile`, or a `ListTile` without [value]. The line is
/// a button of its own beside the row's: tapping it unfolds, tapping anywhere
/// else flips the switch, and keyboard and screen reader reach both.
class MoreTile extends StatelessWidget {
  const MoreTile({
    super.key,
    required this.title,
    required this.text,
    required this.more,
    this.leading,
    this.value,
    this.onChanged,
    this.trailing,
    this.onTap,
    this.contentPadding,
    this.dense,
  }) : assert(value == null || (trailing == null && onTap == null));

  final Widget title;
  final String text;
  final String? more;
  final Widget? leading;

  /// The switch at the end, or null for a row with [trailing] and [onTap].
  final bool? value;
  final ValueChanged<bool>? onChanged;

  final Widget? trailing;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? contentPadding;
  final bool? dense;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    final onChanged = this.onChanged;
    final tile = ListTile(
      leading: leading,
      title: title,
      subtitle: ShortText(text, more: more),
      dense: dense,
      contentPadding: contentPadding,
      enabled: value == null || onChanged != null,
      trailing: value == null
          ? trailing
          // The row is the switch to a reader and a keyboard.
          : ExcludeFocus(
              child: ExcludeSemantics(
                child: Switch(
                  value: value,
                  onChanged: onChanged,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
      onTap: value == null
          ? onTap
          : onChanged == null
          ? null
          : () => onChanged(!value),
    );
    return Semantics(container: true, toggled: value, child: tile);
  }
}
