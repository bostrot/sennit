import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The icons the app can wear on the home screen or in the Dock.
///
/// Every one is the default's two strands on a different ground, drawn by
/// tooling/scripts/gen_app_icons.py. [wireName] is what the platforms call
/// it: the Android `activity-alias` (`.Launcher<Name>`), the iOS icon set
/// (`AppIcon-<Name>`) and the picture under `assets/brand/app_icons/`.
enum AppIconVariant {
  standard('default'),
  dark('dark'),
  light('light'),
  mono('mono'),
  sunset('sunset'),
  forest('forest'),
  grape('grape');

  const AppIconVariant(this.wireName);

  final String wireName;

  /// The picker's preview, which is also the macOS Dock icon.
  String get asset => 'assets/brand/app_icons/$wireName.png';

  /// [name] as a platform reported it; the default for anything unknown.
  static AppIconVariant fromWire(String? name) => AppIconVariant.values
      .firstWhere((v) => v.wireName == name, orElse: () => standard);
}

/// Whether this platform can change the app's icon.
///
/// Android switches launcher aliases, iOS has alternate icons, and macOS can
/// change the Dock icon while the app runs. Windows and Linux take the icon
/// from the executable or the desktop entry, and a browser tab has a favicon
/// the page does not choose per user; the picker is not offered there.
bool get appIconSupported =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.macOS => true,
      _ => false,
    };

/// What the OS is asked to do. An interface so tests need no platform.
abstract class AppIconPlatform {
  /// The icon the OS shows now, by wire name.
  Future<String?> current();

  /// Switches to [wireName]; answers whether the OS accepted it.
  Future<bool> set(String wireName);
}

/// `com.bostrot.weft/app_icon`: AppIcon.kt, `WeftAppIcon` in the iOS
/// AppDelegate and `registerAppIconChannel` in MainFlutterWindow.swift.
class ChannelAppIconPlatform implements AppIconPlatform {
  const ChannelAppIconPlatform();

  static const _channel = MethodChannel('com.bostrot.weft/app_icon');

  @override
  Future<String?> current() => _channel.invokeMethod<String>('current');

  @override
  Future<bool> set(String wireName) async =>
      await _channel.invokeMethod<bool>('set', {'name': wireName}) ?? false;
}

final appIconPlatformProvider = Provider<AppIconPlatform>(
  (ref) => const ChannelAppIconPlatform(),
);

/// The app icon now showing, and the switch to another.
///
/// The OS is the record: Android's component state, iOS's
/// `alternateIconName`, the Mac's defaults. Nothing is kept in Sennit's own
/// settings — they sync between devices, and an icon belongs to one.
class AppIconController extends AsyncNotifier<AppIconVariant> {
  @override
  Future<AppIconVariant> build() async {
    if (!appIconSupported) return AppIconVariant.standard;
    try {
      return AppIconVariant.fromWire(
        await ref.read(appIconPlatformProvider).current(),
      );
    } on Object {
      return AppIconVariant.standard;
    }
  }

  /// Switches to [variant]; answers whether it took. The previous icon stays
  /// selected when the OS refuses.
  Future<bool> select(AppIconVariant variant) async {
    final previous = state.value ?? AppIconVariant.standard;
    if (variant == previous) return true;
    state = AsyncData(variant);
    bool ok;
    try {
      ok = await ref.read(appIconPlatformProvider).set(variant.wireName);
    } on Object {
      ok = false;
    }
    if (!ok) state = AsyncData(previous);
    return ok;
  }
}

final appIconProvider =
    AsyncNotifierProvider<AppIconController, AppIconVariant>(
      AppIconController.new,
    );
