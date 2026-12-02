import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/billing_providers.dart';
import '../../app/localisation.dart';
import '../../services/billing/license_client.dart';

/// Opens the devices a Sennit Pro licence key is in use on: the stored key,
/// or [key] when one was typed in and turned away at the limit.
Future<void> showLicenseDevices(BuildContext context, {String? key}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => LicenseDevicesSheet(licenseKey: key),
  );
}

/// The licence's devices, each with a name to change and a place to free.
///
/// The same list is on the web, behind a link emailed to the buyer, for when
/// no device that still has Sennit is at hand.
class LicenseDevicesSheet extends ConsumerStatefulWidget {
  const LicenseDevicesSheet({super.key, this.licenseKey});

  final String? licenseKey;

  @override
  ConsumerState<LicenseDevicesSheet> createState() =>
      _LicenseDevicesSheetState();
}

class _LicenseDevicesSheetState extends ConsumerState<LicenseDevicesSheet> {
  late Future<LicensedDevices?> _devices = _ask();
  bool _busy = false;

  ProController get _controller => ref.read(proControllerProvider.notifier);

  Future<LicensedDevices?> _ask({
    LicensedDevice? remove,
    ({int id, String name})? rename,
  }) => _controller.licenseDevices(
    key: widget.licenseKey,
    remove: remove,
    rename: rename,
  );

  Future<void> _change({
    LicensedDevice? remove,
    ({int id, String name})? rename,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _devices = _ask(remove: remove, rename: rename);
    });
    final result = await _devices;
    if (!mounted) return;
    setState(() => _busy = false);
    if (result != null && remove != null) {
      showWeftMessage(context, context.l10n.proLicenseDeviceRemoved);
    }
  }

  Future<void> _rename(LicensedDevice device, String shown) async {
    final l10n = context.l10n;
    final field = TextEditingController(text: device.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.proLicenseRenameDevice),
        content: TextField(
          controller: field,
          inputFormatters: const [TabMovesFocusFormatter()],
          autofocus: true,
          maxLength: 40,
          decoration: InputDecoration(
            labelText: l10n.proLicenseDeviceName,
            hintText: shown,
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(field.text),
            child: Text(l10n.commonSave),
          ),
        ],
      ),
    );
    field.dispose();
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == device.name || !mounted) return;
    await _change(rename: (id: device.id, name: trimmed));
  }

  Future<void> _openWeb() async {
    final page = ref.read(licenseClientProvider)?.managePage;
    if (page == null) return;
    try {
      await launchUrl(page, mode: LaunchMode.externalApplication);
    } on Object catch (error) {
      debugPrint('weft: billing: could not open the device page: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    return SafeArea(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.lg,
          0,
          WeftSpace.lg,
          WeftSpace.lg,
        ),
        child: FutureBuilder<LicensedDevices?>(
          future: _devices,
          builder: (context, snapshot) {
            final result = snapshot.data;
            final loading = snapshot.connectionState != ConnectionState.done;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.proLicenseDevicesTitle,
                  style: context.text.titleLarge,
                ),
                if (result != null)
                  Text(
                    l10n.proLicenseDevicesCount(
                      result.devices.length,
                      result.limit,
                    ),
                    style: context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: WeftSpace.md),
                if (loading)
                  const Padding(
                    padding: EdgeInsets.all(WeftSpace.lg),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (result == null) ...[
                  Text(l10n.proLicenseDevicesUnreachable),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: () => setState(() => _devices = _ask()),
                      child: Text(l10n.proTryAgain),
                    ),
                  ),
                ] else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final device in result.devices)
                          _deviceTile(device, locale),
                      ],
                    ),
                  ),
                const SizedBox(height: WeftSpace.sm),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: _openWeb,
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: Text(l10n.proLicenseManageOnWeb),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _deviceTile(LicensedDevice device, String locale) {
    final l10n = context.l10n;
    final shown = device.name.isNotEmpty
        ? device.name
        : l10n.proLicensePlatform(device.platform);
    final seen = device.lastSeen;
    final subtitle = [
      if (device.current) l10n.proLicenseThisDevice,
      if (seen != null)
        l10n.proLicenseLastSeen(
          DateFormat.yMMMd(locale).format(seen.toLocal()),
        ),
    ].join(' · ');
    return ListTile(
      key: ValueKey('licence-device-${device.id}'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(_icon(device.platform)),
      title: Text(shown),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: l10n.proLicenseRenameDevice,
            icon: const Icon(Icons.edit_outlined),
            onPressed: _busy ? null : () => _rename(device, shown),
          ),
          IconButton(
            tooltip: l10n.proLicenseRemoveDevice,
            icon: const Icon(Icons.remove_circle_outline_rounded),
            onPressed: _busy ? null : () => _change(remove: device),
          ),
        ],
      ),
    );
  }

  static IconData _icon(String platform) => switch (platform) {
    'android' || 'ios' => Icons.smartphone_rounded,
    'macos' || 'windows' || 'linux' => Icons.laptop_rounded,
    'web' => Icons.language_rounded,
    _ => Icons.devices_other_rounded,
  };
}
