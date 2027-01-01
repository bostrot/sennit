import 'package:flutter/material.dart';

import 'contrast.dart';

/// The gradients made from an accent: into a deeper shade of the same colour.
///
/// Violet to pink is Sennit's own ([signature]). It is a turn of 76 degrees
/// around the colour wheel, and only from violet does such a turn end on a
/// relative: from green it ends on blue, from orange on lime. So no other
/// accent leaves its own colour.
@immutable
class WeftAccentGradient {
  const WeftAccentGradient({this.signature = false});

  /// Whether the accent is Sennit's violet.
  final bool signature;

  /// The fill of the header card and everything that matches it. White is at
  /// least 4.5:1 on each stop: a yellow accent is darkened until it carries
  /// it. Blending two such stops never comes out lighter than the lighter of
  /// them, so the whole gradient holds.
  List<Color> hero(Color accent, {required bool dark}) {
    const ink = Color(0xFFFFFFFF);
    final hsl = HSLColor.fromColor(accent);
    Color stop(double turn) => WeftContrast.ensure(
      HSLColor.fromAHSL(
        1,
        (hsl.hue + turn) % 360,
        hsl.saturation.clamp(0.0, 0.62),
        dark ? 0.36 : 0.48,
      ).toColor(),
      ink,
    );
    final first = stop(0);
    return signature
        ? [first, stop(32), stop(76)]
        : [first, _deeper(first, 0.88), _deeper(first, 0.72)];
  }

  /// The fill of a small picture with an icon in `onPrimary` on it, such as
  /// the AI's. The icon keeps 3:1.
  List<Color> mark(ColorScheme scheme) => [
    scheme.primary,
    signature
        ? scheme.tertiary
        : WeftContrast.ensure(
            _deeper(scheme.primary, 0.74),
            scheme.onPrimary,
            minRatio: WeftContrast.uiComponent,
          ),
  ];

  static Color _deeper(Color color, double share) {
    final hsl = HSLColor.fromColor(color);
    return hsl.withLightness(hsl.lightness * share).toColor();
  }
}
