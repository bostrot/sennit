import 'package:flutter/material.dart';

import '../components/design_preview.dart';
import '../theme.dart';
import 'bold.dart';
import 'clean.dart';
import 'current.dart';
import 'design_tokens.dart';
import 'now.dart';

/// The looks the user can choose between.
///
/// Named in as few places as possible: the table below, the app's table of
/// layouts, and the picker. Widgets read `context.design` instead, and
/// `design_boundaries_test.dart` fails on one that asks for the name.
enum WeftDesign {
  current('current'),
  clean('clean'),
  bold('bold'),
  now('now');

  const WeftDesign(this.id);

  /// Stored and synced, so it never changes once shipped.
  final String id;

  WeftDesignSpec get spec => switch (this) {
    current => currentDesign,
    clean => cleanDesign,
    bold => boldDesign,
    now => nowDesign,
  };

  /// The designs a user is offered. A build made with
  /// `--dart-define=SENNIT_ALL_DESIGNS=true` offers unfinished ones too.
  static List<WeftDesign> get offered => [
    for (final design in values)
      if (_all || design.spec.ready) design,
  ];

  static const bool _all = bool.fromEnvironment('SENNIT_ALL_DESIGNS');

  /// The design stored as [id]. [current] for none, for one from a newer
  /// build and for one that is not offered yet.
  static WeftDesign byId(String? id) =>
      offered.firstWhere((design) => design.id == id, orElse: () => current);
}

/// What the theme is being built for.
typedef WeftDesignConditions = ({Color seed, bool amoled, bool highContrast});

/// Everything one design changes, in one value.
///
/// The colours go in before the palette is derived from them, so the contrast
/// corrections every design relies on also correct a design's own colours.
@immutable
class WeftDesignSpec {
  const WeftDesignSpec({
    this.ready = false,
    this.tokens = const WeftDesignTokens(),
    this.scheme,
    this.palette,
    this.text,
    this.sketch = WeftDesignSketch.list,
  });

  /// Whether the picker offers it. False while a design is being built.
  final bool ready;

  final WeftDesignTokens tokens;

  /// The colours of the design, from the ones derived from the user's accent.
  final ColorScheme Function(ColorScheme base, WeftDesignConditions when)?
  scheme;

  /// Sennit's own colours, once derived from [scheme].
  final WeftPalette Function(
    WeftPalette base,
    ColorScheme scheme,
    WeftDesignConditions when,
  )?
  palette;

  /// The type scale. Touch surfaces only; a Mac keeps the system's.
  final TextTheme Function(TextTheme base)? text;

  /// What the picker's picture of it shows.
  final WeftDesignSketch sketch;
}
