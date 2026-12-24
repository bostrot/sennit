import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';
import '../../app/localisation.dart';

import '../../app/notification_providers.dart';
import '../../app/stores.dart';
import '../../services/contacts/device_contacts.dart';
import '../../services/notifications/push_registration.dart';
import 'step_page.dart';

/// First-start setup: the three things a messenger is useless without,
/// asked once, in order, with the reason on the page instead of inside a
/// surprise permission dialog.
///
/// Everything here defaults to *on* — the primary button grants, "Not now"
/// skips — and every switch stays reachable in Settings afterwards, so a
/// skip costs nothing permanent. The screen shows exactly once per install;
/// [WeftSettings.onboardingDone] remembers.
class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> {
  static const _syncChannel = MethodChannel('com.bostrot.weft/sync_control');

  int _step = 0;
  bool _busy = false;

  /// Whether Sennit's push will deliver in the background, which makes the
  /// built-in connection a second sync loop held all day for nothing. Only
  /// settled while the first step is up, so the steps never shift under the
  /// user; a pusher that later fails gets the connection offered back.
  bool _pushCovers = false;

  @override
  void initState() {
    super.initState();
    if (_isAndroid) unawaited(_resolvePush());
  }

  Future<void> _resolvePush() async {
    if (!ref.read(offerSennitPushProvider)) return;
    final PushTransport? transport;
    try {
      transport = await ref.read(pushTransportProvider.future);
    } on Object {
      return;
    }
    if (transport == null || !mounted || _step != 0) return;
    _settings?.setBool(WeftSettings.notifyConnectionReliesOnPush, value: true);
    setState(() => _pushCovers = true);
  }

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// The steps this platform actually has. Desktop needs no permission for
  /// notifications and has no connection service or contact store, so there
  /// the flow finishes before it starts.
  List<_SetupStep> get _steps {
    final l10n = context.l10n;
    return [
      if (NotificationPlatform.needsPermissionPrompt)
        _SetupStep(
          icon: Icons.notifications_active_outlined,
          title: l10n.setupNotificationsTitle,
          body: l10n.setupNotificationsBody,
          action: l10n.setupNotificationsAction,
          run: _enableNotifications,
          // An answer too: without this the same question came again, as a
          // sheet, right after the last step.
          onSkip: () => markNotificationPermissionAsked(_settings),
        ),
      if (_isAndroid && !_pushCovers)
        _SetupStep(
          icon: Icons.sync_rounded,
          title: l10n.setupConnectionTitle,
          body: l10n.setupConnectionBody,
          action: l10n.setupConnectionTitle,
          run: _enableConnection,
        ),
      if (_isAndroid || defaultTargetPlatform == TargetPlatform.iOS)
        _SetupStep(
          icon: Icons.person_pin_rounded,
          title: l10n.setupContactsTitle,
          body: l10n.setupContactsBody,
          action: l10n.setupContactsAction,
          run: _enableContactNames,
        ),
    ];
  }

  SettingsStore? get _settings {
    try {
      return ref.read(storesProvider).settings;
    } on Object {
      return null;
    }
  }

  Future<void> _enableNotifications() async {
    markNotificationPermissionAsked(_settings);
    final service = await ref.read(notificationServiceProvider.future);
    await service?.requestPermission();
  }

  Future<void> _enableConnection() async {
    try {
      await _syncChannel.invokeMethod<void>('setEnabled', {'enabled': true});
      // The page above is the walkthrough; the system dialog follows it
      // directly rather than after one more sheet.
      await _syncChannel.invokeMethod<void>('requestBatteryExemption');
    } on Object catch (error) {
      debugPrint('weft: setup could not enable the connection: $error');
    }
  }

  Future<void> _enableContactNames() async {
    final settings = _settings;
    if (settings == null) return;
    await enableDeviceContacts(
      settings,
      onChanged: ref.read(settingsRevisionProvider.notifier).bump,
    );
  }

  void _back() {
    if (!_busy && _step > 0) setState(() => _step -= 1);
  }

  Future<void> _advance({required bool granted}) async {
    if (_busy) return;
    final step = _steps[_step];
    setState(() => _busy = true);
    if (!granted) step.onSkip?.call();
    if (granted) {
      try {
        await step.run();
      } on Object catch (error) {
        debugPrint('weft: setup step failed: $error');
      }
    }
    if (!mounted) return;
    if (_step + 1 < _steps.length) {
      setState(() {
        _step += 1;
        _busy = false;
      });
    } else {
      widget.onDone();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_steps.isEmpty) {
      // Nothing to set up on this platform.
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onDone());
      return const Scaffold(body: SizedBox.shrink());
    }
    final step = _steps[_step];

    return StepPage(
      step: _step,
      steps: _steps.length,
      onBack: _step > 0 && !_busy ? _back : null,
      icon: step.icon,
      title: step.title,
      body: step.body,
      actions: [
        FilledButton(
          onPressed: _busy ? null : () => _advance(granted: true),
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(step.action),
        ),
        TextButton(
          onPressed: _busy ? null : () => _advance(granted: false),
          child: Text(context.l10n.commonNotNow),
        ),
      ],
    );
  }
}

class _SetupStep {
  const _SetupStep({
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
    required this.run,
    this.onSkip,
  });

  final IconData icon;
  final String title;
  final String body;
  final String action;
  final Future<void> Function() run;

  /// What "Not now" leaves behind.
  final VoidCallback? onSkip;
}
