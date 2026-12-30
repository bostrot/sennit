import 'package:flutter/material.dart';

import '../designs/design_tokens.dart';
import '../theme.dart';
import '../todo_colors.dart';
import '../tokens.dart';

/// What to draw with on a [WeftHeroCard].
///
/// Handed over rather than set as a theme: a sheet opened from inside the card
/// would take the card's theme along with it, and keep it when the app's
/// changes.
@immutable
class WeftHeroInk {
  const WeftHeroInk({
    required this.ink,
    required this.field,
    required this.chosen,
    required this.onChosen,
  });

  /// Text and icons. At least 4.5:1, on the card and on [field].
  final Color ink;

  /// The fill of something set into the card, such as a search field.
  final Color field;

  /// The fill of what is chosen, such as a day, and what is written on it.
  final Color chosen;
  final Color onChosen;
}

/// The card that opens a screen: over the chat list and over the calendar.
///
/// Gradient or plain is the design's to say ([WeftHeroStyle]); what is in it
/// asks only for the ink.
class WeftHeroCard extends StatelessWidget {
  const WeftHeroCard({
    super.key,
    required this.builder,
    this.margin = const EdgeInsetsDirectional.fromSTEB(
      WeftSpace.md,
      WeftSpace.md,
      WeftSpace.md,
      0,
    ),
    this.padding,
  });

  final Widget Function(BuildContext context, WeftHeroInk ink) builder;
  final EdgeInsetsGeometry margin;

  /// Null for the design's own.
  final EdgeInsetsGeometry? padding;

  /// The ink of the card [context]'s design draws.
  static WeftHeroInk inkOf(BuildContext context) {
    if (context.design.hero.form == WeftHeroForm.type) {
      return WeftHeroInk(
        ink: context.colors.onSurface,
        field: context.colors.surfaceContainerHigh,
        chosen: context.colors.primary,
        onChosen: context.colors.onPrimary,
      );
    }
    final ink = context.todoColors.onHero;
    // Away from the ink, so what is written on it only gets easier to read.
    final away = ink.computeLuminance() > 0.5 ? Colors.black : Colors.white;
    return WeftHeroInk(
      ink: ink,
      field: away.withValues(alpha: 0.2),
      chosen: context.todoColors.heroPill,
      onChosen: context.todoColors.onHeroPill,
    );
  }

  /// The style of a title in large type, or null where the header is a card
  /// and its title has the size the screen gives it.
  static TextStyle? largeType(BuildContext context) =>
      context.design.hero.form == WeftHeroForm.type
      ? context.text.headlineLarge?.copyWith(
          color: context.colors.onSurface,
          fontSize: 34,
          height: 1.05,
          fontWeight: FontWeight.w800,
          letterSpacing: -1.2,
        )
      : null;

  @override
  Widget build(BuildContext context) {
    final style = context.design.hero;
    final child = Padding(
      padding: padding ?? style.padding,
      child: builder(context, inkOf(context)),
    );
    return Padding(
      padding: margin,
      child: Material(
        type: MaterialType.transparency,
        child: switch (style.form) {
          WeftHeroForm.type => child,
          WeftHeroForm.card => Ink(
            decoration: BoxDecoration(
              borderRadius: style.radius,
              gradient: LinearGradient(
                begin: AlignmentDirectional.topStart,
                end: AlignmentDirectional.bottomEnd,
                colors: context.todoColors.heroGradient,
              ),
            ),
            child: child,
          ),
        },
      ),
    );
  }
}
