import 'package:flutter/material.dart';

import '../components/design_preview.dart';
import '../contrast.dart';
import '../theme.dart';
import '../tokens.dart';
import 'design.dart';
import 'design_tokens.dart';

/// Warm paper or near black, one loud colour, big type, and no bubble around
/// what others write.
const boldDesign = WeftDesignSpec(
  ready: true,
  tokens: WeftDesignTokens(
    chatRow: WeftChatRowStyle(
      avatarSize: 44,
      padding: EdgeInsets.symmetric(
        horizontal: WeftSpace.md,
        vertical: WeftSpace.sm,
      ),
      titleWeight: FontWeight.w700,
    ),
    hero: WeftHeroStyle(
      form: WeftHeroForm.type,
      padding: EdgeInsetsDirectional.fromSTEB(
        WeftSpace.sm,
        WeftSpace.xs,
        WeftSpace.xs,
        WeftSpace.xs,
      ),
    ),
    nav: WeftNavStyle(labels: false, inverse: true),
    section: WeftSectionStyle(form: WeftSectionForm.card),
    menu: WeftMenuStyle(
      radius: WeftRadius.xl,
      groups: WeftMenuBreak.space,
      weight: FontWeight.w700,
    ),
    suggestion: WeftSuggestionStyle(
      form: WeftSuggestionForm.large,
      radius: WeftRadius.allXl,
    ),
    message: WeftMessageStyle(
      incoming: WeftIncomingFrame.plain,
      networkMark: WeftNetworkMark.avatar,
      padding: EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.md,
      ),
      tail: null,
      avatarSize: 36,
      outlinedReactions: true,
      picture: Radius.circular(18),
      pictureInner: Radius.circular(5),
    ),
    replies: WeftReplyStyle(outlined: true),
    board: WeftBoardForm.blocks,
    bar: WeftBarStyle(form: WeftBarForm.discs, countsNetworks: true),
    composer: WeftComposerStyle(form: WeftComposerForm.pill),
  ),
  scheme: _scheme,
  palette: _palette,
  text: _text,
  sketch: WeftDesignSketch.cards,
);

/// Names bold, and what is read a little larger.
TextTheme _text(TextTheme base) => base.copyWith(
  titleSmall: base.titleSmall?.copyWith(fontSize: 15),
  bodyMedium: base.bodyMedium?.copyWith(fontSize: 15),
  bodySmall: base.bodySmall?.copyWith(fontSize: 13),
);

/// This design's own accent, for whoever has not picked another one, and the
/// ink that goes on it.
const _lime = Color(0xFFC9F24B);
const _onLime = Color(0xFF1B2400);

bool _ownAccent(WeftDesignConditions when) =>
    when.seed.toARGB32() == WeftTheme.defaultSeed.toARGB32();

ColorScheme _scheme(ColorScheme base, WeftDesignConditions when) {
  if (when.highContrast) return base;
  final dark = base.brightness == Brightness.dark;
  // Every colour nobody names below still has to belong to the lime.
  final accented = _ownAccent(when)
      ? ColorScheme.fromSeed(
          seedColor: _lime,
          brightness: base.brightness,
          dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
        ).copyWith(
          primary: dark ? _lime : _onLime,
          onPrimary: dark ? _onLime : Colors.white,
          primaryContainer: _lime,
          onPrimaryContainer: _onLime,
          inversePrimary: _lime,
          error: base.error,
          onError: base.onError,
          errorContainer: base.errorContainer,
          onErrorContainer: base.onErrorContainer,
        )
      : base.copyWith(
          inversePrimary: dark ? base.primary : base.inversePrimary,
        );
  return dark
      ? accented.copyWith(
          surface: when.amoled ? Colors.black : const Color(0xFF0F0F11),
          surfaceDim: when.amoled ? Colors.black : const Color(0xFF0F0F11),
          surfaceBright: const Color(0xFF36363D),
          surfaceContainerLowest: when.amoled
              ? Colors.black
              : const Color(0xFF0F0F11),
          surfaceContainerLow: when.amoled
              ? const Color(0xFF0E0E10)
              : const Color(0xFF18181B),
          surfaceContainer: when.amoled
              ? const Color(0xFF151518)
              : const Color(0xFF1E1E22),
          surfaceContainerHigh: when.amoled
              ? const Color(0xFF1E1E22)
              : const Color(0xFF26262B),
          surfaceContainerHighest: when.amoled
              ? const Color(0xFF27272C)
              : const Color(0xFF303036),
          onSurface: const Color(0xFFF7F6F3),
          onSurfaceVariant: const Color(0xFFA5A2AB),
          secondaryContainer: const Color(0xFF3A3A41),
          onSecondaryContainer: const Color(0xFFF7F6F3),
          outline: const Color(0xFF8A8790),
          outlineVariant: const Color(0xFF2D2D33),
          inverseSurface: const Color(0xFF2B2B31),
          onInverseSurface: Colors.white,
          surfaceTint: Colors.transparent,
        )
      : accented.copyWith(
          surface: const Color(0xFFF6F5F2),
          surfaceDim: const Color(0xFFDCD9D1),
          surfaceBright: const Color(0xFFFCFBF9),
          surfaceContainerLowest: const Color(0xFFF6F5F2),
          surfaceContainerLow: const Color(0xFFF0EEE9),
          surfaceContainer: const Color(0xFFECEAE4),
          surfaceContainerHigh: const Color(0xFFE8E6E0),
          surfaceContainerHighest: const Color(0xFFE0DDD5),
          onSurface: const Color(0xFF131216),
          onSurfaceVariant: const Color(0xFF5C5960),
          secondaryContainer: const Color(0xFFDAD7CE),
          onSecondaryContainer: const Color(0xFF131216),
          outline: const Color(0xFF7B7780),
          outlineVariant: const Color(0xFFDEDBD3),
          inverseSurface: const Color(0xFF131216),
          onInverseSurface: Colors.white,
          surfaceTint: Colors.transparent,
        );
}

WeftPalette _palette(
  WeftPalette base,
  ColorScheme scheme,
  WeftDesignConditions when,
) {
  // What others write stands on the page, so its ink is the page's: every
  // quieter ink inside a message is worked out from this pair.
  final page = base.copyWith(
    peerBubble: scheme.surface,
    peerBubbleText: scheme.onSurface,
  );
  if (when.highContrast) return page;
  final fill = scheme.brightness == Brightness.light
      ? scheme.onSurface
      // The lime for this design's own accent, else the one picked.
      : scheme.primary;
  return page.copyWith(
    ownBubble: fill,
    ownBubbleText: WeftContrast.inkOn(fill),
    loud: _ownAccent(when)
        ? const [
            _lime,
            Color(0xFFFF9D7A),
            Color(0xFF8FD2FF),
            Color(0xFFCDB8FF),
            Color(0xFFFFD45E),
          ]
        : _loudFrom(when.seed),
  );
}

/// Loud fills around the accent the user picked, equally light, so that none
/// of them shouts down the others. A grey accent gives greys.
List<Color> _loudFrom(Color seed) {
  final hsl = HSLColor.fromColor(seed);
  return [
    for (final turn in const [0, 160, 70, 230, 300])
      HSLColor.fromAHSL(
        1,
        (hsl.hue + turn) % 360,
        hsl.saturation < 0.08 ? hsl.saturation : 0.88,
        0.74,
      ).toColor(),
  ];
}
