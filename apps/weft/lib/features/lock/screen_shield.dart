import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/localisation.dart';
import '../../app/secret_on_screen.dart';
import '../../app/session_providers.dart' show kDemoMode;
import '../../app/stores.dart';
import 'lock_screen.dart' show PrivacyCover;

/// Whether this platform can keep its window out of capture at all.
///
/// Linux has no call for it — X11 lets any client read any window, and
/// Wayland leaves screen capture to the compositor's portal — and a browser
/// tab cannot refuse to be shared. There the switch is not offered.
bool get screenShieldSupported =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };

/// Whether the shield is on, read from [settings].
///
/// Off unless the user turned it on. It was on for everybody until 1.0.53;
/// whoever had set the switch either way keeps that. A [SecretOnScreen] is
/// shielded either way.
bool screenShieldEnabled(SettingsStore settings) =>
    settings.getBool(WeftSettings.screenShield);

/// What the OS is asked to do. An interface so tests need no platform.
abstract class ScreenShieldPlatform {
  /// Turns the shield on or off; answers whether the screen is being
  /// recorded or mirrored right now, which only iOS reports.
  Future<bool> apply({required bool on});

  /// iOS saying a recording or mirroring started or stopped.
  set onCaptureChanged(ValueChanged<bool>? listener);
}

/// `com.bostrot.weft/privacy`, the channel the app lock already uses.
///
/// Android sets FLAG_SECURE and the content-capture and accessibility flags,
/// Windows the display affinity, macOS the window's sharing type, iOS starts
/// watching for screen recording.
class _ChannelScreenShield implements ScreenShieldPlatform {
  static const _channel = MethodChannel('com.bostrot.weft/privacy');

  @override
  Future<bool> apply({required bool on}) async {
    if (!screenShieldSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('setScreenShield', {'on': on}) ??
          false;
    } on Object {
      // An older build without the call; nothing to shield with.
      return false;
    }
  }

  @override
  set onCaptureChanged(ValueChanged<bool>? listener) {
    if (!screenShieldSupported) return;
    _channel.setMethodCallHandler(
      listener == null
          ? null
          : (call) async {
              if (call.method == 'captureChanged') {
                listener(call.arguments == true);
              }
            },
    );
  }
}

final screenShieldPlatformProvider = Provider<ScreenShieldPlatform>(
  (ref) => _ChannelScreenShield(),
);

/// Keeps the chats away from whatever the OS captures, while the shield is on
/// or a [SecretOnScreen] is shown.
///
/// The OS does most of it once told; what is left is drawn here. iOS gives an
/// app no way to refuse a recording, only to know of one, so while the screen
/// is recorded or mirrored the app is covered — and covered as it goes
/// inactive, since that frame is what the app switcher shows.
class ScreenShieldGate extends ConsumerStatefulWidget {
  const ScreenShieldGate({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<ScreenShieldGate> createState() => _ScreenShieldGateState();
}

class _ScreenShieldGateState extends ConsumerState<ScreenShieldGate>
    with WidgetsBindingObserver {
  bool? _applied;
  bool _inactive = false;
  bool _captured = false;

  /// The switch in Settings; false until the settings are read.
  bool _wanted = false;

  /// The demo build holds no real secrets, and its pictures are taken.
  bool get _on =>
      screenShieldSupported &&
      (_wanted || !kDemoMode && SecretOnScreen.count.value > 0);

  late final ScreenShieldPlatform _platform;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _platform = ref.read(screenShieldPlatformProvider)
      ..onCaptureChanged = (captured) {
        if (mounted) setState(() => _captured = captured);
      };
    SecretOnScreen.count.addListener(_secretsChanged);
  }

  /// Tells the OS at once, before the secret is drawn. What is drawn here can
  /// only follow after the frame that is being built.
  void _secretsChanged() {
    if (_applied == _on) return;
    _sync();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  void _sync() {
    final on = _on;
    if (_applied == on) return;
    _applied = on;
    unawaited(_apply(on));
  }

  @override
  void dispose() {
    SecretOnScreen.count.removeListener(_secretsChanged);
    _platform.onCaptureChanged = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only iOS: Android leaves the switcher preview out by FLAG_SECURE, and
    // on a desktop inactive is merely another window in front.
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    final inactive = state != AppLifecycleState.resumed;
    if (inactive != _inactive) setState(() => _inactive = inactive);
  }

  Future<void> _apply(bool on) async {
    final captured = await _platform.apply(on: on);
    if (mounted && captured != _captured) {
      setState(() => _captured = captured);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(settingsRevisionProvider);
    final settings = ref.watch(storesBootstrapProvider).value?.settings;
    _wanted = settings != null && screenShieldEnabled(settings);
    if (settings != null) _sync();

    final covered = _on && (_inactive || _captured);
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(excluding: covered, child: widget.child),
        if (covered)
          PrivacyCover(
            message: _captured
                ? context.l10n.screenShieldCapturedMessage
                : null,
          ),
      ],
    );
  }
}
