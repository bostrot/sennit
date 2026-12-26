import 'package:flutter/material.dart';

import 'contrast.dart';

/// How a gradient made from the user's accent moves away from it.
enum WeftGradientForm {
  /// Into a deeper shade of the same colour.
  family,

  /// A little way to the colour beside it.
  neighbour,

  /// Not at all: one colour.
  plain,
}

/// The gradients made from an accent.
///
/// Violet to pink is Sennit's own ([signature]). It is a turn of 76 degrees
/// around the colour wheel, and only from violet does such a turn end on a
/// relative: from green it ends on blue, from orange on lime. So every other
/// accent gets [form] instead, which never leaves the accent's own family.
@immutable
class WeftAccentGradient {
  const WeftAccentGradient({
    this.form = WeftGradientForm.family,
    this.signature = false,
  });

  final WeftGradientForm form;

  /// Whether the accent is Sennit's violet.
  final bool signature;

  /// The furthest [WeftGradientForm.neighbour] turns, in degrees.
  static const double neighbourTurn = 28;

  /// The fill of the header card and everything that matches it. White is at
  /// least 4.5:1 on each stop: a yellow accent is darkened until it carries
  /// it. Blending two such stops never comes out lighter than the lighter of
  /// them, so the whole gradient holds.
  List<Color> hero(Color accent, {required bool dark}) {
    const ink = Color(0xFFFFFFFF);
    final hsl = HSLColor.fromColor(accent);
    HSLColor stop(double turn) => HSLColor.fromColor(
      WeftContrast.ensure(
        HSLColor.fromAHSL(
          1,
          (hsl.hue + turn) % 360,
          hsl.saturation.clamp(0.0, 0.62),
          dark ? 0.36 : 0.48,
        ).toColor(),
        ink,
      ),
    );
    HSLColor deeper(HSLColor from, double share) =>
        from.withLightness(from.lightness * share);

    final first = stop(0);
    final turn = _neighbour(hsl.hue);
    return [
      for (final color
          in signature
              ? [first, stop(32), stop(76)]
              : switch (form) {
                  WeftGradientForm.family => [
                    first,
                    deeper(first, 0.88),
                    deeper(first, 0.72),
                  ],
                  WeftGradientForm.neighbour => [
                    first,
                    stop(turn / 2),
                    deeper(stop(turn), 0.92),
                  ],
                  WeftGradientForm.plain => [first, first, first],
                })
        color.toColor(),
    ];
  }

  /// The fill of a small picture with an icon in `onPrimary` on it, such as
  /// the AI's. The icon keeps 3:1.
  List<Color> mark(ColorScheme scheme) {
    final from = scheme.primary;
    if (signature) return [from, scheme.tertiary];
    final hsl = HSLColor.fromColor(from);
    Color held(HSLColor color) => WeftContrast.ensure(
      color.toColor(),
      scheme.onPrimary,
      minRatio: WeftContrast.uiComponent,
    );
    return [
      from,
      switch (form) {
        WeftGradientForm.family => held(
          hsl.withLightness(hsl.lightness * 0.74),
        ),
        WeftGradientForm.neighbour => held(
          hsl.withHue((hsl.hue + _neighbour(hsl.hue)) % 360),
        ),
        WeftGradientForm.plain => from,
      },
    ];
  }

  /// Warm accents turn back towards red, where forward is a sallow green;
  /// the others turn on.
  static double _neighbour(double hue) =>
      hue < 75 ? -neighbourTurn : neighbourTurn;
}
