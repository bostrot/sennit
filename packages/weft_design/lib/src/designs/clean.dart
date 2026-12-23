import 'package:flutter/material.dart';

import '../theme.dart';
import '../tokens.dart';
import 'design.dart';
import 'design_tokens.dart';

const cleanTokens = WeftDesignTokens(
  avatarShape: WeftAvatarShape.squircle,
  chatRow: WeftChatRowStyle(
    avatarSize: 48,
    padding: EdgeInsets.symmetric(
      horizontal: WeftSpace.sm,
      vertical: WeftSpace.sm,
    ),
    titleWeight: FontWeight.w500,
  ),
  hero: WeftHeroStyle(
    radius: BorderRadius.all(Radius.circular(24)),
    padding: EdgeInsetsDirectional.fromSTEB(
      WeftSpace.lg,
      WeftSpace.sm,
      WeftSpace.sm,
      WeftSpace.lg,
    ),
    search: WeftHeroSearch.button,
  ),
  section: WeftSectionStyle(form: WeftSectionForm.card),
  bar: WeftBarStyle(
    form: WeftBarForm.pills,
    avatarShape: WeftAvatarShape.circle,
    countsNetworks: true,
  ),
  suggestion: WeftSuggestionStyle(form: WeftSuggestionForm.gradient),
  composer: WeftComposerStyle(form: WeftComposerForm.pills, gradientSend: true),
  filters: WeftFilterForm.tabs,
  message: WeftMessageStyle(
    networkMark: WeftNetworkMark.change,
    radius: Radius.circular(22),
    tail: null,
    joined: Radius.circular(7),
  ),
);

/// The colours, which Now shares.
ColorScheme cleanScheme(ColorScheme base, WeftDesignConditions when) {
  if (when.highContrast) return base;
  // The page leans towards the accent, and what lies on it is plainer: white
  // by day, a step lighter at night. What is set into a sheet leans back.
  if (base.brightness == Brightness.light) {
    Color tint(double share) => Color.alphaBlend(
      base.primary.withValues(alpha: share),
      const Color(0xFFFFFFFF),
    );
    return base.copyWith(
      surface: tint(0.065),
      surfaceContainerLowest: tint(0),
      surfaceContainerLow: tint(0),
      surfaceContainer: tint(0),
      surfaceContainerHigh: tint(0.12),
      surfaceContainerHighest: tint(0.17),
      surfaceBright: tint(0),
    );
  }
  final accent = HSLColor.fromColor(base.primaryContainer);
  final colour = accent.saturation < 0.08 ? 0.0 : 1.0;
  Color night(double saturation, double lightness) => HSLColor.fromAHSL(
    1,
    accent.hue,
    saturation * colour,
    lightness,
  ).toColor();
  final sheet = when.amoled ? const Color(0xFF000000) : night(0.28, 0.105);
  return base.copyWith(
    surface: when.amoled ? const Color(0xFF000000) : night(0.34, 0.063),
    surfaceContainerLowest: sheet,
    surfaceContainerLow: when.amoled ? night(0.2, 0.05) : sheet,
    surfaceContainer: when.amoled ? night(0.2, 0.07) : sheet,
    surfaceContainerHigh: when.amoled ? night(0.22, 0.11) : night(0.26, 0.17),
    surfaceContainerHighest: when.amoled
        ? night(0.22, 0.15)
        : night(0.24, 0.215),
    surfaceBright: when.amoled ? night(0.2, 0.09) : night(0.27, 0.135),
  );
}

/// One accent for everything filled with it. By night Material's own is the
/// pale tone meant for words on a dark page.
WeftPalette cleanPalette(
  WeftPalette base,
  ColorScheme scheme,
  WeftDesignConditions when,
) {
  // Words and marks on it are those of any other row, so it stays a tint.
  final chosen = base.copyWith(selection: scheme.surfaceContainerHighest);
  return when.highContrast
      ? chosen
      : chosen.copyWith(
          unreadDot: base.ownBubble,
          onUnreadDot: base.ownBubbleText,
        );
}

/// Plain rows, floating bars, the network named only where it changes.
const cleanDesign = WeftDesignSpec(
  ready: true,
  tokens: cleanTokens,
  scheme: cleanScheme,
  palette: cleanPalette,
);
