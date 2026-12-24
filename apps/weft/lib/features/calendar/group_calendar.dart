import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/native_calendar_providers.dart';
import '../../app/stores.dart';
import '../settings/device_calendar_screen.dart';
import 'calendar_screen.dart';

/// The row in a group chat's info that links it to a device calendar — the
/// family group to the "Familie" calendar DAVx5 syncs, say.
///
/// Phones only, like everything that reads the device calendar.
class GroupCalendarTile extends ConsumerWidget {
  const GroupCalendarTile({super.key, required this.chat});

  final Chat chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final pinned = ref.watch(calendarPinsProvider)[chat.id];
    final calendars = ref.watch(deviceCalendarsProvider).value ?? const [];
    final name = pinned == null
        ? null
        : calendars.where((c) => c.id == pinned).firstOrNull?.name;
    return ListTile(
      leading: const Icon(Icons.event_note_outlined),
      title: Text(l10n.groupCalendarTitle),
      subtitle: Text(name ?? l10n.groupCalendarNone),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => _pick(context, ref),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final access = await ref.read(nativeCalendarAccessProvider.future);
    if (!context.mounted) return;
    if (!access.canRead) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const DeviceCalendarScreen()),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => _PinSheet(chat: chat),
    );
  }
}

class _PinSheet extends ConsumerWidget {
  const _PinSheet({required this.chat});

  final Chat chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final pinned = ref.watch(calendarPinsProvider)[chat.id];
    final calendars = ref.watch(deviceCalendarsProvider).value ?? const [];

    void choose(String? id) {
      saveCalendarPin(ref.read(storesProvider).settings, chat.id, id);
      ref.read(settingsRevisionProvider.notifier).bump();
      Navigator.of(context).pop();
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: WeftSpace.lg),
        child: RadioGroup<String>(
          groupValue: pinned ?? '',
          onChanged: (id) => choose(id == null || id.isEmpty ? null : id),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
                child: Text(
                  l10n.groupCalendarTitle,
                  style: context.text.titleLarge,
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(WeftSpace.lg),
                child: Text(
                  l10n.groupCalendarExplain,
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
              RadioListTile<String>(
                value: '',
                title: Text(l10n.groupCalendarNone),
              ),
              for (final calendar in calendars)
                if (!calendar.readOnly)
                  RadioListTile<String>(
                    key: ValueKey('pin-${calendar.id}'),
                    value: calendar.id,
                    title: Text(calendar.name),
                    subtitle: calendar.account == null
                        ? null
                        : Text(calendar.account!),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The slim bar under a linked group's header: the linked calendar's next
/// event. Nothing at all for a group without a calendar, or with nothing
/// coming up — an empty bar would only push the chat down.
class GroupNextEventBar extends ConsumerWidget {
  const GroupNextEventBar({super.key, required this.chat});

  final Chat chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // No device calendar here, or no access: the provider says null.
    if (!chat.isGroup) return const SizedBox.shrink();
    final next = ref.watch(groupNextEventProvider(chat.id)).value;
    if (next == null) return const SizedBox.shrink();

    final locale = Localizations.localeOf(context).toLanguageTag();
    final when = next.allDay
        ? DateFormat.MMMEd(locale).format(next.start)
        : DateFormat.MMMEd(locale).addClock().format(next.start);
    final text = context.l10n.groupCalendarNext(next.title, when);
    return WeftNoticeCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => CalendarScreen(initialDay: next.start),
          ),
        ),
        child: Container(
          constraints: const BoxConstraints(minHeight: kWeftMinTapTarget),
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.lg,
            vertical: WeftSpace.sm,
          ),
          child: Row(
            children: [
              Icon(
                Icons.event_rounded,
                size: 16,
                color: context.colors.primary,
              ),
              const SizedBox(width: WeftSpace.sm),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.labelMedium,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
