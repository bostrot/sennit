import 'package:flutter/material.dart';

import 'contrast.dart';
import 'theme.dart';
import 'todo_colors.dart';

/// The colours of the [index]th of a row of loud cards: the design's fills in
/// turn, each with inks of its own hue.
///
/// Under high contrast the card is the page and its edge sets it apart.
WeftTodoTone loudTone(BuildContext context, [int index = 0]) {
  final scheme = context.colors;
  if (MediaQuery.highContrastOf(context)) {
    final edge = WeftContrast.ensure(scheme.primary, scheme.surface);
    return WeftTodoTone(
      card: scheme.surface,
      ink: scheme.onSurface,
      mutedInk: scheme.onSurface,
      strong: edge,
      onStrong: WeftContrast.inkOn(edge),
      outline: edge,
    );
  }
  final fills = context.palette.loud;
  final card = fills.isEmpty
      ? scheme.primaryContainer
      : fills[index % fills.length];
  final hsl = HSLColor.fromColor(card);
  // Nearly black or nearly white, whichever reads, but of the card's own hue.
  final dark = WeftContrast.inkOn(card) == const Color(0xFF000000);
  final ink = WeftContrast.ensure(
    hsl.withLightness(dark ? 0.07 : 0.97).toColor(),
    card,
    minRatio: 7,
  );
  return WeftTodoTone(
    card: card,
    ink: ink,
    mutedInk: WeftContrast.dim(ink, card, alpha: 0.85),
    strong: ink,
    onStrong: WeftContrast.ensure(card, ink),
    outline: Colors.transparent,
  );
}
