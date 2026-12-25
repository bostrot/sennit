import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'stores.dart';

/// User-facing appearance settings.
@immutable
class WeftAppearance {
  const WeftAppearance({
    this.mode = WeftThemeMode.system,
    this.seed = WeftTheme.defaultSeed,
    this.densityScale = 0,
    this.design = WeftDesign.current,
  });

  final WeftThemeMode mode;
  final Color seed;

  /// -1 (compact) … 1 (comfortable), fed to [VisualDensity].
  final double densityScale;

  final WeftDesign design;

  WeftAppearance copyWith({
    WeftThemeMode? mode,
    Color? seed,
    double? densityScale,
    WeftDesign? design,
  }) {
    return WeftAppearance(
      mode: mode ?? this.mode,
      seed: seed ?? this.seed,
      densityScale: densityScale ?? this.densityScale,
      design: design ?? this.design,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WeftAppearance &&
      other.mode == mode &&
      other.seed == seed &&
      other.densityScale == densityScale &&
      other.design == design;

  @override
  int get hashCode => Object.hash(mode, seed, densityScale, design);

  /// [highContrast] and [reduceMotion] are the platform's own accessibility
  /// switches, not Sennit settings — they arrive from `MediaQuery` at the app
  /// root and are folded into the theme so no widget below has to ask.
  ThemeData themeFor(
    Brightness platformBrightness, {
    bool highContrast = false,
    bool reduceMotion = false,
    WeftSurface surface = WeftSurface.touch,
    bool? pointer,
  }) {
    final brightness = switch (mode) {
      WeftThemeMode.light => Brightness.light,
      WeftThemeMode.dark || WeftThemeMode.amoled => Brightness.dark,
      WeftThemeMode.system => platformBrightness,
    };
    return WeftTheme.build(
      seed: seed,
      brightness: brightness,
      amoled: mode == WeftThemeMode.amoled,
      densityScale: densityScale,
      highContrast: highContrast,
      reduceMotion: reduceMotion,
      surface: surface,
      pointer: pointer,
      design: design,
    );
  }
}

/// The stored appearance: kept, synced and backed up like every setting.
///
/// Before the stores are open, and without any, it is what was last set here.
class AppearanceNotifier extends Notifier<WeftAppearance> {
  @override
  WeftAppearance build() {
    // Every settings change comes past here. One that is not about the
    // appearance reads the same values back, and an equal value tells nobody.
    ref.watch(settingsRevisionProvider);
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return stateOrNull ?? const WeftAppearance();
    const fallback = WeftAppearance();
    final density = settings.getDouble(WeftSettings.density);
    final seed = settings.getInt(WeftSettings.seedColor);
    return WeftAppearance(
      mode:
          WeftThemeMode.values.asNameMap()[settings.getString(
            WeftSettings.themeMode,
          )] ??
          fallback.mode,
      // Opaque whatever was stored: a see-through accent has no contrast.
      seed: seed == null ? fallback.seed : Color(seed | 0xFF000000),
      densityScale: density == null || !density.isFinite
          ? fallback.densityScale
          : density.clamp(-2, 2),
      design: WeftDesign.byId(
        settings.getString(WeftSettings.design) ??
            settings.getString(WeftSettings.designDefault),
      ),
    );
  }

  void setMode(WeftThemeMode mode) =>
      _set(state.copyWith(mode: mode), WeftSettings.themeMode, mode.name);
  void setSeed(Color seed) => _set(
    state.copyWith(seed: seed),
    WeftSettings.seedColor,
    '${seed.toARGB32()}',
  );
  void setDensity(double scale) =>
      _set(state.copyWith(densityScale: scale), WeftSettings.density, '$scale');
  void setDesign(WeftDesign design) =>
      _set(state.copyWith(design: design), WeftSettings.design, design.id);

  void _set(WeftAppearance next, String key, String value) {
    state = next;
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return;
    settings.setString(key, value);
    ref.read(settingsRevisionProvider.notifier).bump();
  }
}

final appearanceProvider = NotifierProvider<AppearanceNotifier, WeftAppearance>(
  AppearanceNotifier.new,
);

/// Preset accent colours offered in settings, chosen to stay distinct from
/// every network brand colour so app chrome never mimics one network.
const List<({String name, Color color})> weftAccentPresets = [
  (name: 'Violet', color: Color(0xFF6C5CE7)),
  (name: 'Ember', color: Color(0xFFE8590C)),
  (name: 'Teal', color: Color(0xFF0CA678)),
  (name: 'Rose', color: Color(0xFFD6336C)),
  (name: 'Slate', color: Color(0xFF4C6EF5)),
  (name: 'Amber', color: Color(0xFFF08C00)),
];
