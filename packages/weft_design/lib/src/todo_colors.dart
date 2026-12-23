import 'package:flutter/material.dart';

import 'contrast.dart';

/// The colours of one kind of to-do card.
@immutable
class WeftTodoTone {
  const WeftTodoTone({
    required this.card,
    required this.ink,
    required this.mutedInk,
    required this.strong,
    required this.onStrong,
    required this.outline,
  });

  /// The card's fill.
  final Color card;

  /// The title on [card]. At least 4.5:1.
  final Color ink;

  /// The line under the title on [card]. At least 4.5:1.
  final Color mutedInk;

  /// The checkbox border and the effort dots. At least 3:1 on [card].
  final Color strong;

  /// The tick on a checkbox filled with [strong].
  final Color onStrong;

  /// The card's edge: transparent, except under high contrast, where every
  /// card has the page's own fill and the edge is all that sets it apart.
  final Color outline;

  static WeftTodoTone lerp(WeftTodoTone a, WeftTodoTone b, double t) =>
      WeftTodoTone(
        card: Color.lerp(a.card, b.card, t)!,
        ink: Color.lerp(a.ink, b.ink, t)!,
        mutedInk: Color.lerp(a.mutedInk, b.mutedInk, t)!,
        strong: Color.lerp(a.strong, b.strong, t)!,
        onStrong: Color.lerp(a.onStrong, b.onStrong, t)!,
        outline: Color.lerp(a.outline, b.outline, t)!,
      );
}

/// What the to-do list is coloured with.
///
/// Derived from the active [ColorScheme]: the hues mean something fixed —
/// green is little work, amber some, coral a lot — but each leans towards the
/// accent the user picked, and every ink is corrected against the fill it is
/// drawn on, so a new accent cannot make a card unreadable.
@immutable
class WeftTodoColors extends ThemeExtension<WeftTodoColors> {
  const WeftTodoColors({
    required this.neutral,
    required this.easy,
    required this.medium,
    required this.hard,
    required this.heroGradient,
    required this.onHero,
    required this.heroRing,
    required this.heroTrack,
    required this.heroPill,
    required this.onHeroPill,
    required this.due,
    required this.onDue,
    required this.dueBorder,
    required this.dueNow,
    required this.onDueNow,
    required this.urgentHeading,
    required this.heading,
  });

  /// The colours for [scheme]. [highContrast] trades the tints for the page's
  /// own fill with a strong edge, and the gradient for one flat colour.
  factory WeftTodoColors.from(
    ColorScheme scheme, {
    bool amoled = false,
    bool highContrast = false,
  }) {
    final dark = scheme.brightness == Brightness.dark;

    WeftTodoTone tone(Color card, Color strong) {
      final ink = WeftContrast.ensure(scheme.onSurface, card);
      final edge = WeftContrast.ensure(
        strong,
        card,
        minRatio: highContrast
            ? WeftContrast.bodyText
            : WeftContrast.uiComponent,
      );
      return WeftTodoTone(
        card: card,
        ink: ink,
        mutedInk: highContrast
            ? ink
            : WeftContrast.ensure(scheme.onSurfaceVariant, card),
        strong: edge,
        onStrong: WeftContrast.inkOn(edge),
        outline: highContrast ? edge : const Color(0x00000000),
      );
    }

    WeftTodoTone effort(double hue) {
      final leaning = _towards(hue, HSLColor.fromColor(scheme.primary));
      final card = highContrast
          ? scheme.surface
          : dark
          ? HSLColor.fromAHSL(1, leaning, 0.42, amoled ? 0.12 : 0.17).toColor()
          : HSLColor.fromAHSL(1, leaning, 0.80, 0.90).toColor();
      return tone(
        card,
        HSLColor.fromAHSL(1, leaning, 0.66, dark ? 0.62 : 0.42).toColor(),
      );
    }

    // White on every stop, whatever the accent: a yellow one is darkened
    // until it carries it. Blending two such stops never comes out lighter
    // than the lighter of them, so the whole gradient holds.
    const onHero = Color(0xFFFFFFFF);
    final accent = HSLColor.fromColor(scheme.primary);
    Color stop(double turn) => WeftContrast.ensure(
      HSLColor.fromAHSL(
        1,
        (accent.hue + turn) % 360,
        accent.saturation.clamp(0.0, 0.62),
        dark ? 0.36 : 0.48,
      ).toColor(),
      onHero,
    );
    final hero = highContrast
        ? [scheme.primary, scheme.primary]
        : [stop(0), stop(32), stop(76)];
    final heroInk = highContrast ? scheme.onPrimary : onHero;

    Color ringOn(Color color) => hero.fold(
      color,
      (ring, fill) =>
          WeftContrast.ensure(ring, fill, minRatio: WeftContrast.uiComponent),
    );

    final dueFill = highContrast ? scheme.surface : scheme.surfaceBright;
    return WeftTodoColors(
      neutral: tone(
        highContrast ? scheme.surface : scheme.surfaceContainerHigh,
        scheme.outline,
      ),
      easy: effort(_easyHue),
      medium: effort(_mediumHue),
      hard: effort(_hardHue),
      heroGradient: hero,
      onHero: heroInk,
      heroRing: highContrast ? heroInk : ringOn(const Color(0xFFFFD45E)),
      heroTrack: heroInk.withValues(alpha: 0.28),
      heroPill: heroInk,
      onHeroPill: WeftContrast.ensure(hero.last, heroInk),
      due: dueFill,
      onDue: WeftContrast.ensure(scheme.onSurface, dueFill),
      dueBorder: WeftContrast.ensure(
        scheme.outline,
        dueFill,
        minRatio: WeftContrast.uiComponent,
      ),
      dueNow: scheme.error,
      onDueNow: WeftContrast.ensure(scheme.onError, scheme.error),
      urgentHeading: WeftContrast.ensure(scheme.error, scheme.surface),
      heading: WeftContrast.ensure(scheme.primary, scheme.surface),
    );
  }

  static const double _easyHue = 150;
  static const double _mediumHue = 40;
  static const double _hardHue = 10;

  /// [hue] turned towards [accent], by half the way and at most eight
  /// degrees: enough to belong to the theme, too little for amber to become
  /// coral. A grey accent has no hue to turn to.
  static double _towards(double hue, HSLColor accent) {
    if (accent.saturation < 0.08) return hue;
    final way = (accent.hue - hue + 540) % 360 - 180;
    return (hue + (way / 2).clamp(-8.0, 8.0) + 360) % 360;
  }

  /// A to-do nobody rated, a finished one, and every one with points off.
  final WeftTodoTone neutral;
  final WeftTodoTone easy;
  final WeftTodoTone medium;
  final WeftTodoTone hard;

  /// The weekly points card, from its leading edge to its trailing one.
  final List<Color> heroGradient;

  /// The gradient's far end as a line or a ring on [background]: the accent
  /// of what is chosen or new. At least 3:1.
  Color heroEdgeOn(Color background) => WeftContrast.ensure(
    heroGradient.last,
    background,
    minRatio: WeftContrast.uiComponent,
  );

  /// Text on [heroGradient]. At least 4.5:1 on every stop.
  final Color onHero;

  /// The filled part of the ring, and the rest of it.
  final Color heroRing;
  final Color heroTrack;

  /// The streak on the points card.
  final Color heroPill;
  final Color onHeroPill;

  /// The due day.
  final Color due;
  final Color onDue;
  final Color dueBorder;

  /// The due day once it is today or past.
  final Color dueNow;
  final Color onDueNow;

  /// The heading over what is late or due soon, and over the rest.
  final Color urgentHeading;
  final Color heading;

  /// The tone for an effort of 1 (little) to 5 (a lot), or null for one
  /// nobody rated. Everything from 3 up is [hard]; how much harder is what
  /// the number of dots says.
  WeftTodoTone toneFor(int? effort) => switch (effort) {
    null => neutral,
    <= 1 => easy,
    2 => medium,
    _ => hard,
  };

  @override
  WeftTodoColors copyWith({
    WeftTodoTone? neutral,
    WeftTodoTone? easy,
    WeftTodoTone? medium,
    WeftTodoTone? hard,
    List<Color>? heroGradient,
    Color? onHero,
    Color? heroRing,
    Color? heroTrack,
    Color? heroPill,
    Color? onHeroPill,
    Color? due,
    Color? onDue,
    Color? dueBorder,
    Color? dueNow,
    Color? onDueNow,
    Color? urgentHeading,
    Color? heading,
  }) => WeftTodoColors(
    neutral: neutral ?? this.neutral,
    easy: easy ?? this.easy,
    medium: medium ?? this.medium,
    hard: hard ?? this.hard,
    heroGradient: heroGradient ?? this.heroGradient,
    onHero: onHero ?? this.onHero,
    heroRing: heroRing ?? this.heroRing,
    heroTrack: heroTrack ?? this.heroTrack,
    heroPill: heroPill ?? this.heroPill,
    onHeroPill: onHeroPill ?? this.onHeroPill,
    due: due ?? this.due,
    onDue: onDue ?? this.onDue,
    dueBorder: dueBorder ?? this.dueBorder,
    dueNow: dueNow ?? this.dueNow,
    onDueNow: onDueNow ?? this.onDueNow,
    urgentHeading: urgentHeading ?? this.urgentHeading,
    heading: heading ?? this.heading,
  );

  @override
  WeftTodoColors lerp(ThemeExtension<WeftTodoColors>? other, double t) {
    if (other is! WeftTodoColors) return this;
    return WeftTodoColors(
      neutral: WeftTodoTone.lerp(neutral, other.neutral, t),
      easy: WeftTodoTone.lerp(easy, other.easy, t),
      medium: WeftTodoTone.lerp(medium, other.medium, t),
      hard: WeftTodoTone.lerp(hard, other.hard, t),
      heroGradient: t < 0.5 ? heroGradient : other.heroGradient,
      onHero: Color.lerp(onHero, other.onHero, t)!,
      heroRing: Color.lerp(heroRing, other.heroRing, t)!,
      heroTrack: Color.lerp(heroTrack, other.heroTrack, t)!,
      heroPill: Color.lerp(heroPill, other.heroPill, t)!,
      onHeroPill: Color.lerp(onHeroPill, other.onHeroPill, t)!,
      due: Color.lerp(due, other.due, t)!,
      onDue: Color.lerp(onDue, other.onDue, t)!,
      dueBorder: Color.lerp(dueBorder, other.dueBorder, t)!,
      dueNow: Color.lerp(dueNow, other.dueNow, t)!,
      onDueNow: Color.lerp(onDueNow, other.onDueNow, t)!,
      urgentHeading: Color.lerp(urgentHeading, other.urgentHeading, t)!,
      heading: Color.lerp(heading, other.heading, t)!,
    );
  }
}

extension WeftTodoColorsContext on BuildContext {
  WeftTodoColors get todoColors {
    final theme = Theme.of(this);
    return theme.extension<WeftTodoColors>() ??
        WeftTodoColors.from(theme.colorScheme);
  }
}
