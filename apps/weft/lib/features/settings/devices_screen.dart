import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/account_keys_setup.dart';
import '../../app/device_unlock_providers.dart';
import '../../app/session_providers.dart';
import '../auth/verification_screen.dart';
import 'settings_section.dart';

/// Every login on this account, and what can be done about each one.
///
/// The screen exists because an access token is invisible: a session left
/// behind on a lent laptop or an old phone keeps reading messages forever, and
/// nothing in a messenger surfaces that except a list like this. So the list
/// leads with the two facts that let someone recognise a session they did not
/// mean to leave open — where it was last seen from, and when — and puts the
/// unverified ones near the top, because those are the ones with a question
/// attached.
class DevicesScreen extends ConsumerStatefulWidget {
  const DevicesScreen({super.key});

  @override
  ConsumerState<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends ConsumerState<DevicesScreen> {
  List<WeftDevice>? _devices;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final devices = await ref.read(deviceManagerProvider).devices();
      if (!mounted) return;
      setState(() => _devices = devices);
    } catch (error) {
      // Deliberately broad: a missing session throws a StateError rather than
      // an Exception, and "not signed in" must render as a message like any
      // other failure instead of as an empty list.
      if (!mounted) return;
      setState(() => _error = _sentence(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Runs a device action, showing whatever it has to say and reloading after.
  ///
  /// Every action here changes state on the homeserver, so the list is refetched
  /// rather than patched: guessing that a rename succeeded and drawing the new
  /// name is how a screen ends up disagreeing with the server it is a view of.
  Future<void> _run(Future<void> Function() action, {String? success}) async {
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      if (success != null) _say(success);
    } on ReauthCancelled {
      // The user backed out of the password prompt. Nothing happened, and
      // saying so would be noise about their own decision.
    } on DeviceSignOutOnAccountPage catch (redirect) {
      // Nothing was signed out here; the server's own page does it.
      final opened = await launchUrl(
        redirect.url,
        mode: LaunchMode.externalApplication,
      );
      if (mounted) {
        _say(
          opened
              ? context.l10n.devicesSignOutOnAccountPage
              : redirect.url.toString(),
        );
      }
    } catch (error) {
      if (mounted) _say(_sentence(error));
    } finally {
      // _load owns the busy flag from here; it is the last word on both the
      // list and whether the screen is still working.
      if (mounted) await _load();
    }
  }

  void _say(String message) {
    // The only report that a rename, a verify or a sign-out did anything —
    // the list simply refetches and redraws underneath. A snackbar alone said
    // it to whoever was looking at that corner of the screen.
    showWeftMessage(context, message);
  }

  String _sentence(Object error) {
    final raw = error.toString();
    // The SDK reports an unreachable or erroring homeserver as a bare
    // "http error response" (a 502 from a restarting reverse proxy, most
    // often). Say what that means and what to do about it.
    if (raw.contains('http error response') ||
        raw.contains('SocketException') ||
        raw.contains('Connection closed') ||
        raw.contains('has not connection')) {
      return context.l10n.devicesUnreachableHomeserver;
    }
    return switch (error) {
      DeviceActionException(:final message) => message,
      _ => raw,
    };
  }

  /// The account password, asked for only when the homeserver demands it.
  ///
  /// Passed to [DeviceManager.signOut] as a callback rather than collected up
  /// front: most requests never reach a re-authentication stage, and a screen
  /// that asks for a password before finding out whether it needs one teaches
  /// people to type it whenever they are asked.
  Future<String?> _askPassword() {
    return showDialog<String>(
      context: context,
      builder: (_) => TextPromptDialog(
        title: context.l10n.devicesConfirmItIsYouTitle,
        message: context.l10n.devicesConfirmItIsYouMessage,
        fieldLabel: context.l10n.devicesPasswordField,
        confirmLabel: context.l10n.commonConfirm,
        obscure: true,
      ),
    );
  }

  Future<void> _rename(WeftDevice device) async {
    final renamed = context.l10n.devicesRenamed;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => TextPromptDialog(
        title: context.l10n.devicesRenameTitle,
        message: context.l10n.devicesRenameMessage,
        fieldLabel: context.l10n.devicesNameField,
        confirmLabel: context.l10n.commonSave,
        initialValue: device.displayName ?? '',
      ),
    );

    if (name == null || !mounted) return;
    await _run(
      () =>
          ref.read(deviceManagerProvider).rename(device.deviceId, name.trim()),
      success: renamed,
    );
  }

  Future<void> _signOut(WeftDevice device) async {
    final l10n = context.l10n;
    final keyUnsaved =
        device.isCurrent &&
        await ref
                .read(keptRecoveryKeyProvider.future)
                .catchError((Object _) => null) !=
            null;
    if (!mounted) return;
    final confirmed = await _confirm(
      title: l10n.devicesSignOutTitle(device.label),
      message: [
        if (device.isCurrent)
          l10n.devicesSignOutCurrentMessage
        else
          l10n.devicesSignOutOtherMessage,
        if (keyUnsaved) l10n.devicesSignOutKeyUnsaved,
      ].join('\n\n'),
      confirmLabel: l10n.devicesSignOut,
    );
    if (!confirmed || !mounted) return;

    await _run(
      () => ref.read(deviceManagerProvider).signOut([
        device.deviceId,
      ], reauth: _askPassword),
      success: l10n.devicesSignedOutOne(device.label),
    );
  }

  Future<void> _signOutOthers(List<WeftDevice> others) async {
    final l10n = context.l10n;
    final confirmed = await _confirm(
      title: l10n.devicesSignOutOthersTitle(others.length),
      message: l10n.devicesSignOutOthersMessage,
      confirmLabel: l10n.devicesSignOutOthersConfirm,
    );
    if (!confirmed || !mounted) return;

    await _run(
      () => ref.read(deviceManagerProvider).signOut([
        for (final device in others) device.deviceId,
      ], reauth: _askPassword),
      success: l10n.devicesSignedOutOthers(others.length),
    );
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.error,
              foregroundColor: context.colors.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return answer ?? false;
  }

  /// Sends the user into the *existing* verification flow for one device.
  ///
  /// The same screen the auth gate shows after login, with a device id — there
  /// is one verification path in Weft and this is a second entrance to it, not
  /// a second copy of it.
  Future<void> _verify(WeftDevice device) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => VerificationScreen(
          deviceId: device.deviceId,
          onContinue: () => Navigator.of(context).pop(),
        ),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(ownTrustRevisionProvider, (_, _) {
      if (!_busy) unawaited(_load());
    });
    final devices = _devices;
    final others = [
      for (final device in devices ?? const <WeftDevice>[])
        if (!device.isCurrent) device,
    ];

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(context.l10n.devicesTitle),
        actions: [
          IconButton(
            tooltip: context.l10n.commonRefresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _busy ? null : _load,
          ),
        ],
      ),
      body: _body(context, devices, others),
    );
  }

  Widget _body(
    BuildContext context,
    List<WeftDevice>? devices,
    List<WeftDevice> others,
  ) {
    if (_error case final message?) {
      return SettingsMessage(message: message, onRetry: _busy ? null : _load);
    }
    if (devices == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return SettingsList(
      padding: const EdgeInsets.all(WeftSpace.lg),
      children: [
        SettingsSectionHeader(
          title: context.l10n.devicesSectionTitle,
          subtitle: context.l10n.devicesSectionSubtitle,
        ),
        const SizedBox(height: WeftSpace.sm),
        for (final device in devices)
          _DeviceTile(
            device: device,
            enabled: !_busy,
            onRename: () => _rename(device),
            onSignOut: () => _signOut(device),
            onVerify: device.trust == DeviceTrust.unverified
                ? () => _verify(device)
                : null,
          ),
        if (others.isNotEmpty) ...[
          const Divider(height: WeftSpace.xl),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              icon: const WeftMirroredIcon(Icons.logout_rounded, size: 18),
              label: Text(context.l10n.devicesSignOutOthersButton),
              style: OutlinedButton.styleFrom(
                foregroundColor: context.colors.error,
              ),
              onPressed: _busy ? null : () => _signOutOthers(others),
            ),
          ),
        ],
      ],
    );
  }
}

/// One session: what it is called, what it is trusted with, and where it was.
class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.device,
    required this.enabled,
    required this.onRename,
    required this.onSignOut,
    this.onVerify,
  });

  final WeftDevice device;
  final bool enabled;
  final VoidCallback onRename;
  final VoidCallback onSignOut;
  final VoidCallback? onVerify;

  @override
  Widget build(BuildContext context) {
    final detail = [
      device.deviceId,
      describeLastSeen(context.l10n, device.lastSeenAt, now: clock.now()),
      ?device.lastSeenIp,
    ].join(' · ');

    // One session, one node, in the order the facts matter: what it is, whether
    // it can be trusted, and only then when it was last seen. Five nodes read
    // in layout order put "Verified" after the name but the device id and the
    // last-seen IP after that, which is the wrong end of the sentence to make a
    // sign-out decision from.
    return Semantics(
      container: true,
      label: semanticsSentence([
        device.label,
        if (device.isCurrent) context.l10n.devicesThisDeviceClause,
        trustLabel(context.l10n, device.trust),
        detail,
      ]),
      // A group rather than an exclusion: everything *shown* is excluded
      // individually below, but the popup menu in the trailing slot has to stay
      // its own reachable node — a session you can hear about and not act on is
      // not an improvement.
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        // Colour-coded, and the word beside it is in the subtitle already.
        leading: ExcludeSemantics(
          child: Icon(
            _icon(device.trust),
            color: _color(context, device.trust),
          ),
        ),
        title: ExcludeSemantics(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  device.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (device.isCurrent) ...[
                const SizedBox(width: WeftSpace.sm),
                _Chip(
                  label: context.l10n.devicesThisDevice,
                  color: context.palette.online,
                ),
              ],
            ],
          ),
        ),
        subtitle: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                trustLabel(context.l10n, device.trust),
                style: context.text.labelMedium?.copyWith(
                  color: _color(context, device.trust),
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        isThreeLine: true,
        trailing: WeftMenuButton<String>(
          // Named, because a list of six sessions is six buttons reading
          // "Device actions" over a menu whose last item signs one out.
          tooltip: context.l10n.devicesActionsFor(device.label),
          enabled: enabled,
          onSelected: (choice) {
            switch (choice) {
              case 'rename':
                onRename();
              case 'verify':
                onVerify?.call();
              default:
                onSignOut();
            }
          },
          groups: (_) => [
            [
              WeftMenuEntry(
                value: 'rename',
                icon: Icons.edit_outlined,
                label: context.l10n.devicesRename,
              ),
              if (onVerify != null)
                WeftMenuEntry(
                  value: 'verify',
                  icon: Icons.verified_user_outlined,
                  label: context.l10n.commonVerify,
                ),
              WeftMenuEntry(
                value: 'signout',
                icon: Icons.logout_rounded,
                label: context.l10n.devicesSignOut,
                destructive: true,
              ),
            ],
          ],
        ),
      ),
    );
  }

  static IconData _icon(DeviceTrust trust) => switch (trust) {
    DeviceTrust.verified => Icons.verified_user_rounded,
    DeviceTrust.unverified => Icons.gpp_maybe_rounded,
    DeviceTrust.blocked => Icons.gpp_bad_rounded,
    DeviceTrust.noKeys => Icons.no_encryption_gmailerrorred_rounded,
  };

  static Color _color(BuildContext context, DeviceTrust trust) =>
      switch (trust) {
        DeviceTrust.verified => context.palette.online,
        DeviceTrust.unverified || DeviceTrust.blocked => context.colors.error,
        DeviceTrust.noKeys => context.colors.onSurfaceVariant,
      };
}

/// The badge sentence for a trust state.
///
/// Public so the verification banner and the devices list cannot drift into
/// calling the same state two different things.
String trustLabel(AppL10n l10n, DeviceTrust trust) => switch (trust) {
  DeviceTrust.verified => l10n.deviceTrustVerified,
  DeviceTrust.unverified => l10n.deviceTrustUnverified,
  DeviceTrust.blocked => l10n.deviceTrustBlocked,
  DeviceTrust.noKeys => l10n.deviceTrustNoKeys,
};

/// When the homeserver last saw a device, in the words a person would use.
///
/// Coarse on purpose past the first day: the server's own timestamp is allowed
/// to be minutes stale, so a to-the-minute rendering of it would be precision
/// the number does not have.
String describeLastSeen(AppL10n l10n, DateTime? at, {required DateTime now}) {
  if (at == null) return l10n.devicesLastSeenUnknown;

  final delta = now.difference(at);
  if (delta.isNegative || delta.inMinutes < 5) return l10n.devicesActiveNow;
  if (delta.inMinutes < 60) return l10n.devicesMinutesAgo(delta.inMinutes);
  if (delta.inHours < 24) return l10n.devicesHoursAgo(delta.inHours);
  if (delta.inDays < 7) {
    return delta.inDays == 1
        ? l10n.devicesYesterday
        : l10n.devicesDaysAgo(delta.inDays);
  }
  return DateFormat.yMMMd().format(at);
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: WeftRadius.allSm,
      ),
      child: Text(
        label,
        style: context.text.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
