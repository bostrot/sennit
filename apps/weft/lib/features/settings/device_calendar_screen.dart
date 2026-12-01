import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/localisation.dart';
import '../../app/native_calendar_providers.dart';
import '../../app/stores.dart';
import '../../services/agenda/native_calendar.dart';
import 'settings_section.dart';

/// Access to the phone's calendar, which of its calendars Sennit uses, and
/// where new events go.
///
/// The explanation comes first and the system prompt only from the button
/// under it: iOS shows its prompt once, so the user should know what full
/// access is for before they see it. Coming back from the system settings
/// re-reads the access, because that is where a refusal is undone.
class DeviceCalendarScreen extends ConsumerStatefulWidget {
  const DeviceCalendarScreen({super.key});

  @override
  ConsumerState<DeviceCalendarScreen> createState() =>
      _DeviceCalendarScreenState();
}

class _DeviceCalendarScreenState extends ConsumerState<DeviceCalendarScreen> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => ref.invalidate(nativeCalendarAccessProvider),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _request() async {
    final calendar = ref.read(nativeCalendarProvider);
    try {
      await calendar.requestAccess();
    } on Object catch (error) {
      debugPrint('weft: calendar permission request failed: $error');
    }
    ref.invalidate(nativeCalendarAccessProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final access = ref.watch(nativeCalendarAccessProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.deviceCalendarTitle)),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            switch (access) {
              AsyncData(:final value) => _AccessCard(
                access: value,
                onRequest: _request,
                onOpenSettings: () =>
                    unawaited(ref.read(nativeCalendarProvider).openSettings()),
              ),
              AsyncError() => SettingsMessage(
                message: l10n.deviceCalendarLoadFailed,
                onRetry: () => ref.invalidate(nativeCalendarAccessProvider),
              ),
              _ => const Center(child: CircularProgressIndicator()),
            },
            if (access.value?.canRead ?? false) const _Calendars(),
          ],
        ),
      ),
    );
  }
}

/// What the app may do, and the one thing that would change it.
class _AccessCard extends StatelessWidget {
  const _AccessCard({
    required this.access,
    required this.onRequest,
    required this.onOpenSettings,
  });

  final CalendarAccess access;
  final VoidCallback onRequest;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (message, action) = switch (access) {
      CalendarAccess.notAsked => (
        l10n.deviceCalendarIntro,
        FilledButton.icon(
          icon: const Icon(Icons.event_available_rounded, size: 18),
          label: Text(l10n.deviceCalendarAllow),
          onPressed: onRequest,
        ),
      ),
      CalendarAccess.writeOnly => (
        l10n.deviceCalendarWriteOnly,
        FilledButton(
          onPressed: onRequest,
          child: Text(l10n.deviceCalendarAllowFull),
        ),
      ),
      CalendarAccess.denied => (
        l10n.deviceCalendarDenied,
        OutlinedButton.icon(
          icon: const Icon(Icons.open_in_new_rounded, size: 18),
          label: Text(l10n.commonSettings),
          onPressed: onOpenSettings,
        ),
      ),
      CalendarAccess.restricted => (l10n.deviceCalendarRestricted, null),
      CalendarAccess.full => (l10n.deviceCalendarGranted, null),
      CalendarAccess.unsupported => (l10n.deviceCalendarUnsupported, null),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Plain words, not the red privacy notice: this explains what the
        // access is for, and the granted state is no warning at all.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              access.canRead
                  ? Icons.event_available_rounded
                  : Icons.calendar_month_outlined,
              color: context.colors.primary,
            ),
            const SizedBox(width: WeftSpace.md),
            Expanded(child: Text(message, style: context.text.bodyMedium)),
          ],
        ),
        if (action != null) ...[
          const SizedBox(height: WeftSpace.md),
          Align(alignment: AlignmentDirectional.centerStart, child: action),
        ],
      ],
    );
  }
}

/// The device's calendars: which ones Sennit uses, where it writes, and
/// whether the AI may hear when they are busy.
class _Calendars extends ConsumerWidget {
  const _Calendars();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(settingsRevisionProvider);
    final settings = ref.watch(storesBootstrapProvider).value?.settings;
    final choice = ref.watch(nativeCalendarChoiceProvider);
    final calendars = ref.watch(deviceCalendarsProvider);

    void save(void Function(SettingsStore settings) write) {
      if (settings == null) return;
      write(settings);
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return switch (calendars) {
      AsyncData(value: final list) when list.isEmpty => Padding(
        padding: const EdgeInsets.only(top: WeftSpace.lg),
        child: Text(l10n.deviceCalendarNone),
      ),
      AsyncData(value: final list) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: WeftSpace.xl),
          SettingsSectionHeader(
            title: l10n.deviceCalendarUseSection,
            subtitle: l10n.deviceCalendarUseSubtitle,
          ),
          for (final calendar in list)
            CheckboxListTile(
              key: ValueKey('use-${calendar.id}'),
              contentPadding: EdgeInsets.zero,
              secondary: _Swatch(calendar.colorHex),
              title: Text(calendar.name),
              subtitle: _subtitle(context, calendar),
              value: choice.reads(calendar.id),
              onChanged: (use) => save((settings) {
                final ids = {
                  for (final other in list)
                    if (other.id == calendar.id
                        ? use ?? false
                        : choice.reads(other.id))
                      other.id,
                };
                // Everything ticked is stored as "all", so a calendar added
                // later is used too.
                NativeCalendarChoice.saveReadIds(
                  settings,
                  ids.length == list.length ? null : ids,
                );
              }),
            ),
          if (list.any((calendar) => !calendar.readOnly)) ...[
            const Divider(height: WeftSpace.xl),
            SettingsSectionHeader(
              title: l10n.deviceCalendarTargetSection,
              subtitle: l10n.deviceCalendarTargetSubtitle,
            ),
            RadioGroup<String>(
              groupValue: choice.targetIn(list)?.id,
              onChanged: (id) {
                if (id != null) {
                  save((s) => NativeCalendarChoice.saveTarget(s, id));
                }
              },
              child: Column(
                children: [
                  for (final calendar in list)
                    if (!calendar.readOnly)
                      RadioListTile<String>(
                        key: ValueKey('target-${calendar.id}'),
                        contentPadding: EdgeInsets.zero,
                        value: calendar.id,
                        title: Text(calendar.name),
                        subtitle: calendar.account == null
                            ? null
                            : Text(calendar.account!),
                      ),
                ],
              ),
            ),
          ],
          const Divider(height: WeftSpace.xl),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: PrivacyGatedTitle(
              title: l10n.integrationsCalendarForAiTitle,
              warning: l10n.integrationsCalendarForAiWarning,
            ),
            subtitle: Text(l10n.integrationsCalendarForAiSubtitle),
            value: settings?.getBool(WeftSettings.calendarNativeForAi) ?? false,
            onChanged: (on) => save(
              (s) => s.setBool(WeftSettings.calendarNativeForAi, value: on),
            ),
          ),
        ],
      ),
      AsyncError() => SettingsMessage(
        message: l10n.deviceCalendarLoadFailed,
        onRetry: () => ref.invalidate(deviceCalendarsProvider),
      ),
      _ => const Padding(
        padding: EdgeInsets.all(WeftSpace.lg),
        child: Center(child: CircularProgressIndicator()),
      ),
    };
  }

  Widget? _subtitle(BuildContext context, DeviceCalendarInfo calendar) {
    final parts = [
      ?calendar.account,
      if (calendar.readOnly) context.l10n.deviceCalendarReadOnly,
    ];
    return parts.isEmpty ? null : Text(parts.join(' · '));
  }
}

/// The calendar's own colour, as the system calendar shows it.
class _Swatch extends StatelessWidget {
  const _Swatch(this.hex);

  final String? hex;

  @override
  Widget build(BuildContext context) {
    final value = int.tryParse((hex ?? '').replaceFirst('#', ''), radix: 16);
    return ExcludeSemantics(
      child: CircleAvatar(
        radius: 8,
        backgroundColor: value == null
            ? context.colors.outlineVariant
            : Color(0xFF000000 | (value & 0xFFFFFF)),
      ),
    );
  }
}
