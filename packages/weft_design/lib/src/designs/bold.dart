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
  tokens: WeftDesignTokens(
    chatRow: WeftChatRowStyle(
      avatarSize: 44,
      padding: EdgeInsets.symmetric(
        horizontal: WeftSpace.md,
        vertical: WeftSpace.sm,
      ),
      titleWeight: FontWeight.w700,
    ),
    section: WeftSectionStyle(form: WeftSectionForm.card),
    message: WeftMessageStyle(
      incoming: WeftIncomingFrame.plain,
      networkMark: WeftNetworkMark.avatar,
      padding: EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.md,
      ),
      tail: null,
    ),
  ),
  scheme: _scheme,
  palette: _palette,
  sketch: WeftDesignSketch.cards,
);

ColorScheme _scheme(ColorScheme base, WeftDesignConditions when) {
  if (when.highContrast) return base;
  final dark = base.brightness == Brightness.dark;
  return dark
      ? base.copyWith(
          surface: when.amoled ? Colors.black : const Color(0xFF0F0F11),
          onSurface: const Color(0xFFF7F6F3),
          onSurfaceVariant: const Color(0xFFA5A2AB),
          surfaceContainerHigh: const Color(0xFF26262B),
        )
      : base.copyWith(
          surface: const Color(0xFFF6F5F2),
          onSurface: const Color(0xFF131216),
          onSurfaceVariant: const Color(0xFF625F66),
          surfaceContainerHigh: const Color(0xFFE8E6E0),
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
  // The lime is this design's own accent. Whoever picked another one gets it.
  final fill = scheme.brightness == Brightness.light
      ? scheme.onSurface
      : when.seed.toARGB32() == WeftTheme.defaultSeed.toARGB32()
      ? const Color(0xFFC9F24B)
      : scheme.primary;
  return page.copyWith(
    ownBubble: fill,
    ownBubbleText: WeftContrast.inkOn(fill),
  );
}
