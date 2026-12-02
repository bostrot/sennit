import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:kalender/kalender.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/native_calendar_providers.dart';
import '../../services/agenda/native_calendar.dart';
import '../settings/device_calendar_screen.dart';

/// How far ahead the agenda lists from the chosen day.
const Duration kAgendaSpan = Duration(days: 30);

/// The phone's calendar, read-only, next to the chats: a month strip, the
/// agenda from the chosen day, and that day hour by hour.
///
/// Sennit shows what is there and offers no editing of its own — a tap opens
/// the event in the system calendar, which already does that well. Events
/// that came from a chat invitation carry a chat mark. Phones only: there is
/// no device calendar on desktop or the web, and the entry to this screen is
/// not offered there (see `docs/architecture/calendar.md`).
class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key, this.initialDay});

  /// The day selected when the screen opens; today when null.
  final DateTime? initialDay;

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

enum _Mode { agenda, day }

class _CalendarScreenState extends ConsumerState<CalendarScreen> {
  late DateTime _day;
  late DateTime _month;
  var _mode = _Mode.agenda;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _select(widget.initialDay ?? DateTime.now());
    // An event added in the system calendar meanwhile shows on return.
    _lifecycle = AppLifecycleListener(onResume: _reload);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _reload() {
    ref.invalidate(nativeCalendarAccessProvider);
    ref.invalidate(deviceEventsProvider);
  }

  void _select(DateTime day) {
    _day = DateTime(day.year, day.month, day.day);
    _month = DateTime(day.year, day.month);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final access = ref.watch(nativeCalendarAccessProvider).value;

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(l10n.calendarTitle),
        actions: [
          TextButton(
            onPressed: () => setState(() => _select(DateTime.now())),
            child: Text(l10n.calendarToday),
          ),
        ],
      ),
      body: switch (access) {
        null => const Center(child: CircularProgressIndicator()),
        CalendarAccess(canRead: false) => _NoAccess(
          onOpen: () async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const DeviceCalendarScreen(),
              ),
            );
            _reload();
          },
        ),
        _ => Column(
          children: [
            MonthStrip(
              month: _month,
              selected: _day,
              onSelect: (day) => setState(() => _select(day)),
              onMonth: (month) => setState(() => _month = month),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: WeftSpace.lg,
                vertical: WeftSpace.sm,
              ),
              child: SegmentedButton<_Mode>(
                segments: [
                  ButtonSegment(
                    value: _Mode.agenda,
                    icon: const Icon(Icons.view_agenda_outlined),
                    label: Text(l10n.calendarAgenda),
                  ),
                  ButtonSegment(
                    value: _Mode.day,
                    icon: const Icon(Icons.view_day_outlined),
                    label: Text(l10n.calendarDay),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (mode) =>
                    setState(() => _mode = mode.single),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: switch (_mode) {
                _Mode.agenda => AgendaList(from: _day),
                _Mode.day => DayTimeline(key: ValueKey(_day), day: _day),
              },
            ),
          ],
        ),
      },
    );
  }
}

class _NoAccess extends StatelessWidget {
  const _NoAccess({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(WeftSpace.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.event_note_outlined,
            size: 48,
            color: context.colors.onSurfaceVariant,
          ),
          const SizedBox(height: WeftSpace.md),
          Text(context.l10n.calendarAccessNeeded, textAlign: TextAlign.center),
          const SizedBox(height: WeftSpace.md),
          FilledButton(
            onPressed: onOpen,
            child: Text(context.l10n.deviceCalendarTitle),
          ),
        ],
      ),
    ),
  );
}

/// One month as a compact grid: a dot under every day with events, the
/// chosen day filled, today outlined.
class MonthStrip extends ConsumerWidget {
  const MonthStrip({
    super.key,
    required this.month,
    required this.selected,
    required this.onSelect,
    required this.onMonth,
  });

  /// The first of the month shown.
  final DateTime month;
  final DateTime selected;
  final ValueChanged<DateTime> onSelect;
  final ValueChanged<DateTime> onMonth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final firstWeekday = MaterialLocalizations.of(
      context,
    ).firstDayOfWeekIndex; // 0 = Sunday
    final first = DateTime(month.year, month.month);
    final next = DateTime(month.year, month.month + 1);
    // Leading blanks so the 1st lands under its weekday.
    final lead = (first.weekday % 7 - firstWeekday) % 7;
    final days = next.difference(first).inDays.clamp(28, 31);
    final range = (from: first, to: next);
    final events = ref.watch(deviceEventsProvider(range)).value ?? const [];
    final counts = <int, int>{};
    for (final event in events) {
      // An event spanning days marks each of them.
      var d = DateTime(event.start.year, event.start.month, event.start.day);
      final last = event.end.subtract(const Duration(microseconds: 1));
      while (!d.isAfter(last) && d.isBefore(next)) {
        if (!d.isBefore(first)) counts[d.day] = (counts[d.day] ?? 0) + 1;
        d = DateTime(d.year, d.month, d.day + 1);
      }
    }
    final today = DateTime.now();
    final narrow = DateFormat.E(locale);
    final full = DateFormat.MMMMEEEEd(locale);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: l10n.calendarPreviousMonth,
                icon: const Icon(Icons.chevron_left_rounded),
                onPressed: () => onMonth(DateTime(month.year, month.month - 1)),
              ),
              Expanded(
                child: Text(
                  DateFormat.yMMMM(locale).format(month),
                  textAlign: TextAlign.center,
                  style: context.text.titleMedium,
                ),
              ),
              IconButton(
                tooltip: l10n.calendarNextMonth,
                icon: const Icon(Icons.chevron_right_rounded),
                onPressed: () => onMonth(DateTime(month.year, month.month + 1)),
              ),
            ],
          ),
          ExcludeSemantics(
            child: Row(
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Text(
                      // 2023-01-01 was a Sunday.
                      narrow.format(DateTime(2023, 1, 1 + firstWeekday + i)),
                      textAlign: TextAlign.center,
                      style: context.text.labelSmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          GridView.count(
            crossAxisCount: 7,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: 1.25,
            children: [
              for (var i = 0; i < lead; i++) const SizedBox.shrink(),
              for (var d = 1; d <= days; d++)
                _DayCell(
                  day: DateTime(month.year, month.month, d),
                  selected:
                      selected.year == month.year &&
                      selected.month == month.month &&
                      selected.day == d,
                  today:
                      today.year == month.year &&
                      today.month == month.month &&
                      today.day == d,
                  count: counts[d] ?? 0,
                  label: l10n.calendarDaySemantics(
                    full.format(DateTime(month.year, month.month, d)),
                    counts[d] ?? 0,
                  ),
                  onTap: onSelect,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.selected,
    required this.today,
    required this.count,
    required this.label,
    required this.onTap,
  });

  final DateTime day;
  final bool selected;
  final bool today;
  final int count;
  final String label;
  final ValueChanged<DateTime> onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => onTap(day),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? colors.primary : null,
                border: today && !selected
                    ? Border.all(color: colors.primary)
                    : null,
              ),
              child: Text(
                // The locale's own digits, as the rest of the date reads.
                DateFormat.d(
                  Localizations.localeOf(context).toLanguageTag(),
                ).format(day),
                style: context.text.bodySmall?.copyWith(
                  color: selected ? colors.onPrimary : null,
                  fontWeight: today ? FontWeight.w700 : null,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: count > 0 ? colors.primary : Colors.transparent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The events from [from] on, grouped by day.
class AgendaList extends ConsumerWidget {
  const AgendaList({super.key, required this.from});

  final DateTime from;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final range = (from: from, to: from.add(kAgendaSpan));
    final events = ref.watch(deviceEventsProvider(range));
    final colours = _calendarColours(ref);
    final heading = DateFormat.MMMMEEEEd(locale);

    return switch (events) {
      AsyncData(value: final list) when list.isEmpty => Center(
        child: Text(context.l10n.calendarNothing),
      ),
      AsyncData(value: final list) => ListView(
        padding: const EdgeInsets.only(bottom: WeftSpace.xl),
        children: [
          for (final (day, ofDay) in _byDay(list, from)) ...[
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.md,
                WeftSpace.lg,
                WeftSpace.xs,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  heading.format(day),
                  style: context.text.labelLarge?.copyWith(
                    color: context.colors.primary,
                  ),
                ),
              ),
            ),
            for (final event in ofDay)
              EventRow(event: event, colour: colours[event.calendarId]),
          ],
        ],
      ),
      AsyncError() => Center(
        child: Text(context.l10n.deviceCalendarLoadFailed),
      ),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }

  /// [events] under the days they fall on from [from], an event spanning
  /// days under its first visible one.
  static List<(DateTime, List<DeviceEvent>)> _byDay(
    List<DeviceEvent> events,
    DateTime from,
  ) {
    final days = <DateTime, List<DeviceEvent>>{};
    for (final event in events) {
      final start = event.start.isBefore(from) ? from : event.start;
      final day = DateTime(start.year, start.month, start.day);
      (days[day] ??= []).add(event);
    }
    return [for (final day in days.keys.toList()..sort()) (day, days[day]!)];
  }
}

/// The calendars' own colours, by id.
Map<String, Color> _calendarColours(WidgetRef ref) => {
  for (final calendar in ref.watch(deviceCalendarsProvider).value ?? const [])
    if (int.tryParse((calendar.colorHex ?? '').replaceFirst('#', ''), radix: 16)
        case final value?)
      calendar.id: Color(0xFF000000 | (value & 0xFFFFFF)),
};

/// One event in the agenda: colour, title, time, place, and a chat mark for
/// one that came from an invitation. A tap opens it in the system calendar.
class EventRow extends ConsumerWidget {
  const EventRow({super.key, required this.event, this.colour});

  final DeviceEvent event;
  final Color? colour;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final time = DateFormat.Hm(locale);
    final when = event.allDay
        ? l10n.eventSheetAllDay
        : '${time.format(event.start)} – ${time.format(event.end)}';
    return ListTile(
      leading: Container(
        width: 4,
        height: 36,
        decoration: BoxDecoration(
          color: colour ?? context.colors.primary,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      title: Text(event.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [when, ?event.location].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: event.inviteUid == null
          ? null
          : Tooltip(
              message: l10n.calendarFromChat,
              child: Icon(
                Icons.chat_bubble_outline_rounded,
                size: 18,
                semanticLabel: l10n.calendarFromChat,
              ),
            ),
      onTap: () => unawaited(_open(context, ref, event)),
    );
  }
}

Future<void> _open(
  BuildContext context,
  WidgetRef ref,
  DeviceEvent event,
) async {
  final failed = context.l10n.chatCalendarOpenFailed;
  try {
    await ref.read(nativeCalendarProvider).open(event.id);
  } on Object catch (error) {
    debugPrint('weft: event did not open in the calendar: $error');
    if (context.mounted) showWeftMessage(context, failed);
  }
}

/// A device event as `kalender` draws it.
class _Tile extends KalenderEvent {
  _Tile(this.source)
    : super(
        start: source.start,
        end: source.end,
        isAllDay: source.allDay,
        interaction: EventInteraction.allowNone(),
      );

  final DeviceEvent source;

  @override
  _Tile copyWithData({required DateTime start, required DateTime end}) =>
      _Tile(source);

  @override
  bool operator ==(Object other) =>
      other is _Tile && super == other && other.source.id == source.id;

  @override
  int get hashCode => Object.hash(super.hashCode, source.id);
}

/// One day hour by hour, through `kalender`, read-only: no dragging, no
/// resizing, no creating. A tap opens the event in the system calendar.
class DayTimeline extends ConsumerStatefulWidget {
  const DayTimeline({super.key, required this.day});

  final DateTime day;

  @override
  ConsumerState<DayTimeline> createState() => _DayTimelineState();
}

class _DayTimelineState extends ConsumerState<DayTimeline> {
  final _events = DefaultEventsController();
  late final _controller = KalenderController(
    viewConfiguration: MultiDayViewConfiguration.singleDay(
      initialDateTime: widget.day,
      initialTimeOfDay: const KalenderTime(hour: 7, minute: 0),
    ),
  );

  @override
  void initState() {
    super.initState();
    final day = widget.day;
    // Fed from a listener, not from build: replacing the events notifies the
    // calendar, which must not happen while it is being built.
    ref.listenManual(
      deviceEventsProvider((
        from: day,
        to: DateTime(day.year, day.month, day.day + 1),
      )),
      (_, next) => _events.replaceEvents([
        for (final event in next.value ?? const <DeviceEvent>[]) _Tile(event),
      ]),
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _events.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colours = _calendarColours(ref);

    final tiles = TileComponents(
      tileBuilder: (context, event, _) {
        final source = (event as _Tile).source;
        final colour = colours[source.calendarId] ?? context.colors.primary;
        return Container(
          margin: const EdgeInsets.all(1),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: colour.withValues(alpha: 0.18),
            border: BorderDirectional(
              start: BorderSide(color: colour, width: 3),
            ),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            [source.title, ?source.location].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.text.labelSmall,
          ),
        );
      },
    );

    return KalenderView(
      eventsController: _events,
      kalenderController: _controller,
      // Day and hour names in the app's language, as the rest of the screen.
      locale: Localizations.localeOf(context),
      interaction: KalenderInteraction(
        allowResizing: false,
        allowRescheduling: false,
        allowEventCreation: false,
      ),
      callbacks: KalenderCallbacks(
        onEventTapped: (event) =>
            unawaited(_open(context, ref, (event as _Tile).source)),
      ),
      views: [
        MultiDayViewParts(
          header: MultiDayHeader(tileComponents: tiles),
          body: MultiDayBody(tileComponents: tiles),
        ),
      ],
    );
  }
}
