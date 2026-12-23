import 'package:flutter/material.dart';

import 'contrast.dart';
import 'theme.dart';
import 'todo_colors.dart';

/// The colours of a card tinted with [hue], such as an event's in its
/// calendar's colour.
///
/// [hue] is anyone's choice, so only its hue is taken as it is: how light the
/// card is belongs to the theme, and every ink is corrected against it. Under
/// high contrast the card is the page and its edge carries the colour.
WeftTodoTone cardTone(BuildContext context, Color hue) {
  final scheme = context.colors;
  final highContrast = MediaQuery.highContrastOf(context);
  final dark = scheme.brightness == Brightness.dark;
  final black = scheme.surface.computeLuminance() == 0;
  final hsl = HSLColor.fromColor(hue);
  // A grey calendar stays grey.
  final saturation = hsl.saturation.clamp(0.0, dark ? 0.42 : 0.8);
  final card = highContrast
      ? scheme.surface
      : hsl
            .withSaturation(saturation)
            .withLightness(
              dark
                  ? black
                        ? 0.12
                        : 0.17
                  : 0.91,
            )
            .toColor();
  final ink = WeftContrast.ensure(scheme.onSurface, card);
  final strong = WeftContrast.ensure(
    hsl.withLightness(dark ? 0.7 : 0.35).toColor(),
    card,
  );
  return WeftTodoTone(
    card: card,
    ink: ink,
    mutedInk: highContrast
        ? ink
        : WeftContrast.ensure(scheme.onSurfaceVariant, card),
    strong: strong,
    onStrong: WeftContrast.inkOn(strong),
    outline: highContrast ? strong : Colors.transparent,
  );
}
