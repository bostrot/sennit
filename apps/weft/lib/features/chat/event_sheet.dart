import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/native_calendar_providers.dart';
import '../../app/providers.dart' show chatRepositoryProvider;
import '../../services/agenda/agenda_service.dart';
import '../../services/agenda/device_calendar.dart';
import '../../services/agenda/event_detector.dart';
import '../../services/agenda/invite_calendar.dart';
import '../../services/agenda/native_calendar.dart';

/// The uid an event made from [message] is saved under, so saving it again
/// from the same chip moves one event instead of adding a second.
String messageEventUid(WeftMessage message) =>
    'msg-${message.eventId}@weft.bostrot.com';

/// The confirmation between a date in a chat and an event in a calendar.
///
/// Opens with what the rules found and, where a model is configured, fills in
/// the title — and the place and length when the chat names them — as the
/// model answers. Everything stays editable, and nothing is written until
/// Save: a suggestion is a suggestion. Where Sennit may write the device
/// calendar the event goes there directly; elsewhere Save hands it to the
/// system editor or the share sheet, as the chip always did.
Future<void> showEventSheet(
  BuildContext context, {
  required WeftMessage message,
  required AgendaCandidate candidate,
  Iterable<WeftMessage> conversation = const [],
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => EventSheet(
    message: message,
    candidate: candidate,
    conversation: conversation,
  ),
);

class EventSheet extends ConsumerStatefulWidget {
  const EventSheet({
    super.key,
    required this.message,
    required this.candidate,
    this.conversation = const [],
  });

  final WeftMessage message;
  final AgendaCandidate candidate;
  final Iterable<WeftMessage> conversation;

  @override
  ConsumerState<EventSheet> createState() => _EventSheetState();
}

class _EventSheetState extends ConsumerState<EventSheet> {
  late final TextEditingController _title;
  final _place = TextEditingController();
  late DateTime _start;
  late DateTime _end;
  late bool _allDay;
  String? _calendarId;

  /// Null while the model has not answered; true once it filled something in.
  bool? _suggested;
  bool _saving = false;

  /// Fields the user changed, which a late suggestion must not overwrite.
  bool _titleTouched = false;
  bool _endTouched = false;

  @override
  void initState() {
    super.initState();
    final candidate = widget.candidate;
    _title = TextEditingController(text: candidate.title)
      ..addListener(() => _titleTouched = true);
    _allDay = !candidate.hasTime;
    _start = candidate.start;
    _end = _allDay
        ? DateTime(_start.year, _start.month, _start.day + 1)
        : _start.add(const Duration(hours: 1));
    unawaited(_suggest());
  }

  Future<void> _suggest() async {
    final service = ref.read(agendaServiceProvider);
    if (!service.suggests) {
      _suggested = false;
      return;
    }
    final details = await service.detailsFor(
      widget.message,
      widget.candidate,
      conversation: widget.conversation,
    );
    if (!mounted) return;
    setState(() {
      final changed = details.title != widget.candidate.title;
      if (!_titleTouched && changed) {
        _title.text = details.title;
        _titleTouched = false;
      }
      if (_place.text.isEmpty && details.place != null) {
        _place.text = details.place!;
      }
      if (!_endTouched && !_allDay && details.minutes != null) {
        _end = _start.add(Duration(minutes: details.minutes!));
      }
      _suggested = changed || details.place != null || details.minutes != null;
    });
  }

  /// The chat [EventSheet.message] belongs to, or null when there is no
  /// repository to ask — a widget test, or a session still starting.
  String? _chatId() {
    try {
      return ref
          .read(chatRepositoryProvider)
          .chatForRoom(widget.message.roomId)
          ?.id;
    } on Object {
      return null;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    super.dispose();
  }

  Future<void> _pickStart() async {
    final picked = await _pickDateTime(_start, withTime: !_allDay);
    if (picked == null) return;
    setState(() {
      final length = _end.difference(_start);
      _start = picked;
      _end = picked.add(length);
    });
  }

  Future<void> _pickEnd() async {
    final picked = await _pickDateTime(_end, withTime: !_allDay);
    if (picked == null) return;
    setState(() {
      _endTouched = true;
      _end = picked.isAfter(_start)
          ? picked
          : _start.add(const Duration(hours: 1));
    });
  }

  Future<DateTime?> _pickDateTime(
    DateTime from, {
    required bool withTime,
  }) async {
    final date = await showDatePicker(
      context: context,
      initialDate: from,
      firstDate: DateTime(from.year - 1),
      lastDate: DateTime(from.year + 5),
    );
    if (date == null || !mounted) return null;
    if (!withTime) return DateTime(date.year, date.month, date.day);
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(from),
    );
    if (time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  void _setAllDay(bool allDay) => setState(() {
    _allDay = allDay;
    if (allDay) {
      _start = DateTime(_start.year, _start.month, _start.day);
      _end = DateTime(_start.year, _start.month, _start.day + 1);
    } else {
      _start = DateTime(_start.year, _start.month, _start.day, 9);
      _end = _start.add(const Duration(hours: 1));
    }
  });

  Future<void> _save({required bool direct}) async {
    final l10n = context.l10n;
    final title = _title.text.trim().isEmpty
        ? widget.candidate.title
        : _title.text.trim();
    final place = _place.text.trim().isEmpty ? null : _place.text.trim();
    final uid = messageEventUid(widget.message);
    setState(() => _saving = true);
    try {
      if (direct) {
        final result = await ref
            .read(inviteCalendarProvider)
            ?.saveEvent(
              uid,
              DeviceEventDraft(
                title: title,
                start: _start,
                end: _end,
                allDay: _allDay,
                location: place,
                inviteUid: uid,
              ),
              calendarId: _calendarId,
            );
        if (!mounted) return;
        switch (result?.outcome) {
          case InviteSaveOutcome.created || InviteSaveOutcome.updated:
            final name = result!.calendarName;
            Navigator.of(context).pop();
            showWeftMessage(
              context,
              name == null
                  ? l10n.chatInviteSaved
                  : l10n.chatInviteSavedIn(name),
            );
            return;
          case InviteSaveOutcome.noCalendar:
            showWeftMessage(context, l10n.chatInviteNoCalendar);
            return;
          case InviteSaveOutcome.noAccess || null:
            break; // Access gone meanwhile: the system editor below.
        }
      }
      await addToDeviceCalendar(
        title: title,
        start: _start,
        end: _end,
        allDay: _allDay,
        uid: uid,
      );
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) {
        showWeftMessage(context, l10n.chatAgendaCalendarFailed('$error'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final access = ref.watch(nativeCalendarAccessProvider).value;
    final direct = access?.canWrite ?? false;
    final calendars = (access?.canRead ?? false)
        ? ref.watch(deviceCalendarsProvider).value
        : null;
    final writable = [
      for (final calendar in calendars ?? const <DeviceCalendarInfo>[])
        if (!calendar.readOnly) calendar,
    ];
    // A group linked to a calendar puts its events there; else the chosen
    // calendar.
    final pinned = ref.read(calendarPinsProvider)[_chatId()];
    _calendarId ??= writable.any((c) => c.id == pinned)
        ? pinned
        : ref.read(nativeCalendarChoiceProvider).targetIn(writable)?.id;

    final format = _allDay ? DateFormat.yMMMEd() : DateFormat.yMMMEd().add_Hm();
    final status = switch (_suggested) {
      null => l10n.eventSheetSuggesting,
      true => l10n.eventSheetSuggested,
      false => l10n.eventSheetNotice,
    };

    return Padding(
      padding: EdgeInsets.only(
        left: WeftSpace.lg,
        right: WeftSpace.lg,
        bottom: MediaQuery.viewInsetsOf(context).bottom + WeftSpace.lg,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: Text(
                l10n.chatInviteAddToCalendar,
                style: context.text.titleLarge,
              ),
            ),
            const SizedBox(height: WeftSpace.xs),
            Row(
              children: [
                if (_suggested == null) ...[
                  const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: WeftSpace.sm),
                ] else if (_suggested!) ...[
                  Icon(
                    Icons.auto_awesome_rounded,
                    size: 16,
                    color: context.colors.primary,
                  ),
                  const SizedBox(width: WeftSpace.sm),
                ],
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      status,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.md),
            TextField(
              key: const ValueKey('event-title'),
              controller: _title,
              inputFormatters: const [TabMovesFocusFormatter()],
              textInputAction: TextInputAction.next,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: l10n.eventSheetName),
            ),
            const SizedBox(height: WeftSpace.sm),
            TextField(
              key: const ValueKey('event-place'),
              controller: _place,
              inputFormatters: const [TabMovesFocusFormatter()],
              decoration: InputDecoration(
                labelText: l10n.eventSheetPlace,
                prefixIcon: const Icon(Icons.place_outlined),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.eventSheetAllDay),
              value: _allDay,
              onChanged: _setAllDay,
            ),
            _WhenRow(
              label: l10n.eventSheetStarts,
              value: format.format(_start),
              onTap: _pickStart,
            ),
            _WhenRow(
              label: l10n.eventSheetEnds,
              // An all-day end is exclusive; people read the last day.
              value: format.format(
                _allDay ? _end.subtract(const Duration(days: 1)) : _end,
              ),
              onTap: _pickEnd,
            ),
            if (writable.length > 1) ...[
              const SizedBox(height: WeftSpace.sm),
              DropdownButtonFormField<String>(
                key: const ValueKey('event-calendar'),
                initialValue: _calendarId,
                decoration: InputDecoration(labelText: l10n.eventSheetCalendar),
                items: [
                  for (final calendar in writable)
                    DropdownMenuItem(
                      value: calendar.id,
                      child: Text(calendar.name),
                    ),
                ],
                onChanged: (id) => setState(() => _calendarId = id),
              ),
            ],
            const SizedBox(height: WeftSpace.lg),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  child: Text(l10n.commonCancel),
                ),
                const SizedBox(width: WeftSpace.sm),
                FilledButton.icon(
                  key: const ValueKey('event-save'),
                  onPressed: _saving ? null : () => _save(direct: direct),
                  icon: _saving
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.event_available_rounded, size: 18),
                  label: Text(
                    direct ? l10n.commonSave : l10n.eventSheetOpenApp,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One "Starts … / Ends …" row, tapped to change.
class _WhenRow extends StatelessWidget {
  const _WhenRow({
    required this.label,
    required this.value,
    required this.onTap,
  });

  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    trailing: Text(value, style: context.text.bodyMedium),
    onTap: onTap,
  );
}
