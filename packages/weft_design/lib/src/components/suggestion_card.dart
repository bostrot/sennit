import 'package:flutter/material.dart';

import '../contrast.dart';
import '../designs/design_tokens.dart';
import '../loud_tone.dart';
import '../theme.dart';
import '../todo_colors.dart';
import '../tokens.dart';

/// Something found in a chat and offered: a date, for the calendar.
///
/// The one widget that turns [WeftSuggestionStyle] into pixels. A card has a
/// way out ([onDismiss]); once put away ([small]) the offer is the strip
/// again, in every design, so saying "not now" loses nothing.
class WeftSuggestionCard extends StatelessWidget {
  const WeftSuggestionCard({
    super.key,
    required this.icon,
    required this.strip,
    required this.caption,
    required this.when,
    required this.title,
    required this.actionLabel,
    required this.shortActionLabel,
    required this.dismissLabel,
    required this.onAction,
    required this.onDismiss,
    this.busy = false,
    this.small = false,
  });

  /// Leads the strip. A card has the sparkle of something found.
  final IconData icon;

  /// The whole offer as the strip says it: "Thu, 3 pm · Add to calendar".
  final String strip;

  /// Where it comes from: "Found in this chat".
  final String caption;
  final String when;
  final String title;

  /// "Add to calendar", and just "Add" where a card has less room.
  final String actionLabel;
  final String shortActionLabel;
  final String dismissLabel;

  final VoidCallback onAction;
  final VoidCallback onDismiss;

  /// The action is under way.
  final bool busy;

  /// The strip, whatever the design.
  final bool small;

  /// Whether the design draws an offer as a card, which needs the width of
  /// the conversation rather than of its message.
  static bool isCard(BuildContext context) =>
      context.design.suggestion.form != WeftSuggestionForm.strip;

  @override
  Widget build(BuildContext context) => small
      ? _strip(context)
      : switch (context.design.suggestion.form) {
          WeftSuggestionForm.strip => _strip(context),
          WeftSuggestionForm.gradient => _gradient(context),
          WeftSuggestionForm.large => _large(context),
        };

  Widget _strip(BuildContext context) =>
      // The chip draws small; `padded` is what grows its *own* hit area to the
      // 48dp minimum — a box around it would not, because the tap target the
      // audit measures is the chip's semantics node, not its neighbourhood.
      Padding(
        padding: const EdgeInsets.only(top: WeftSpace.xxs),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: ActionChip(
            avatar: busy
                ? const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(icon, size: 16, color: context.colors.primary),
            label: Text(strip),
            labelStyle: context.text.labelSmall,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            onPressed: onAction,
          ),
        ),
      );

  Widget _gradient(BuildContext context) {
    final hero = context.todoColors;
    final button = _button(
      context,
      label: shortActionLabel,
      fill: hero.heroPill,
      ink: hero.onHeroPill,
    );
    final close = IconButton(
      onPressed: onDismiss,
      tooltip: dismissLabel,
      color: hero.onHero,
      icon: const Icon(Icons.close_rounded, size: 20),
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$title, $when',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: context.text.titleSmall?.copyWith(
            color: hero.onHero,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(
          caption,
          style: context.text.bodySmall?.copyWith(color: hero.onHero),
        ),
      ],
    );
    final head = <Widget>[
      ExcludeSemantics(
        child: Icon(Icons.auto_awesome_rounded, size: 20, color: hero.onHero),
      ),
      const SizedBox(width: WeftSpace.md),
      Expanded(child: words),
    ];
    return _card(
      context,
      ink: hero.onHero,
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.xs,
        WeftSpace.xs,
        WeftSpace.xs,
      ),
      decoration: BoxDecoration(
        borderRadius: context.design.suggestion.radius,
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: hero.heroGradient,
        ),
      ),
      // In large text the words need the whole width.
      child: _largeText(context)
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [...head, close]),
                button,
              ],
            )
          : Row(children: [...head, button, close]),
    );
  }

  Widget _large(BuildContext context) {
    final tone = loudTone(context);
    final big = context.text.headlineSmall?.copyWith(
      color: tone.ink,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.6,
      height: 1.1,
    );
    return _card(
      context,
      ink: tone.ink,
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.lg,
        WeftSpace.lg,
        WeftSpace.md,
      ),
      decoration: BoxDecoration(
        borderRadius: context.design.suggestion.radius,
        color: tone.card,
        border: Border.all(color: tone.outline, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.auto_awesome_rounded,
                  size: 14,
                  color: tone.ink,
                ),
              ),
              const SizedBox(width: WeftSpace.xs),
              Flexible(
                child: Text(
                  caption,
                  style: context.text.labelMedium?.copyWith(
                    color: tone.ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: WeftSpace.sm),
          Text(when, style: big),
          Text(title, maxLines: 3, overflow: TextOverflow.ellipsis, style: big),
          const SizedBox(height: WeftSpace.sm),
          Wrap(
            spacing: WeftSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _button(
                context,
                label: actionLabel,
                fill: tone.strong,
                ink: WeftContrast.inkOn(tone.strong),
              ),
              TextButton(
                onPressed: onDismiss,
                style: TextButton.styleFrom(
                  foregroundColor: tone.ink,
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                child: Text(dismissLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static bool _largeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(10) > 13;

  Widget _card(
    BuildContext context, {
    required Color ink,
    required EdgeInsetsGeometry padding,
    required BoxDecoration decoration,
    required Widget child,
  }) => Padding(
    padding: const EdgeInsets.only(top: WeftSpace.md, bottom: WeftSpace.xs),
    // One group, so a reader hears where the buttons in it belong.
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      child: Material(
        type: MaterialType.transparency,
        child: Ink(
          decoration: decoration,
          padding: padding,
          child: IconTheme.merge(
            data: IconThemeData(color: ink),
            child: child,
          ),
        ),
      ),
    ),
  );

  Widget _button(
    BuildContext context, {
    required String label,
    required Color fill,
    required Color ink,
  }) => FilledButton(
    onPressed: onAction,
    style: FilledButton.styleFrom(
      backgroundColor: fill,
      foregroundColor: WeftContrast.ensure(ink, fill),
      padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
      minimumSize: const Size(0, 36),
      tapTargetSize: MaterialTapTargetSize.padded,
      shape: const RoundedRectangleBorder(borderRadius: WeftRadius.pill),
    ),
    // The word keeps its room while the spinner is over it.
    child: Stack(
      alignment: Alignment.center,
      children: [
        Opacity(
          opacity: busy ? 0 : 1,
          alwaysIncludeSemantics: true,
          child: Text(label, semanticsLabel: actionLabel),
        ),
        if (busy)
          SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: ink),
          ),
      ],
    ),
  );
}
