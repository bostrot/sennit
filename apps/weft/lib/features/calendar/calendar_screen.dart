import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:kalender/kalender.dart' hide MonthGrid;
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/calendar_labels.dart';
import '../../app/calendar_providers.dart' show icsCalendarProvider;
import '../../app/native_calendar_providers.dart';
import '../../app/settings_paths.dart';
import '../../app/stores.dart';
import '../../services/agenda/device_calendar.dart';
import '../../services/agenda/event_deletion.dart';
import '../../services/agenda/native_calendar.dart';
import '../settings/device_calendar_screen.dart';
import 'month_grid.dart';

/// How far ahead the agenda lists from the chosen day.
const Duration kAgendaSpan = Duration(days: 30);

/// The phone's calendar next to the chats: the month as a full-height grid
/// that scrolls on through the weeks, or the agenda from a chosen day, or that
/// day hour by hour.
///
/// A tap on an event shows it with "Open in calendar app", which edits it,
/// and "Delete"; a tap on a day lists that day's events, with "New event".
/// A swipe in the agenda deletes too. Events in a read-only calendar say why
/// they cannot be deleted here. Events that came from a chat invitation carry
/// a chat mark. The shared (ICS) calendars' events show next to the device's,
/// read only. Phones only: there is no device calendar on desktop or the
/// web, and the entry to this screen is not offered there (see
/// `docs/architecture/calendar.md`).
class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key, this.initialDay, this.today});

  /// The day selected when the screen opens; today when null.
  final DateTime? initialDay;

  /// Today, for tests and goldens; the clock's when null.
  @visibleForTesting
  final DateTime? today;

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

enum _Mode { month, agenda, day }

class _CalendarScreenState extends ConsumerState<CalendarScreen> {
  late DateTime _day;
  late DateTime _month;

  /// The month the grid shows, which follows its scrolling.
  late DateTime _gridMonth;
  var _mode = _Mode.month;
  final _grid = GlobalKey<MonthGridState>();
  late final AppLifecycleListener _lifecycle;

  DateTime get _today => widget.today ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _select(widget.initialDay ?? _today);
    _gridMonth = _month;
    // An event added or changed in the calendar app meanwhile shows on
    // return.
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
    // Refetched only when the copy in memory is old, see [IcsCalendar].
    ref.invalidate(sharedCalendarReadProvider);
  }

  void _select(DateTime day) {
    _day = DateTime(day.year, day.month, day.day);
    _month = DateTime(day.year, day.month);
  }

  void _showToday() {
    final today = _today;
    setState(() => _select(today));
    _grid.currentState?.showMonth(today);
  }

  /// Opens the calendar app's editor for a new event on [day]: at the next
  /// full hour today, at nine on another day. It shows here on return.
  Future<void> _newEvent(DateTime day) async {
    final l10n = context.l10n;
    final now = _today;
    final start = daysBetween(now, day) == 0
        ? DateTime(now.year, now.month, now.day, now.hour + 1)
        : DateTime(day.year, day.month, day.day, 9);
    try {
      await addToDeviceCalendar(
        title: '',
        start: start,
        end: start.add(const Duration(hours: 1)),
      );
    } on Object catch (error) {
      if (mounted) {
        showWeftMessage(context, l10n.chatAgendaCalendarFailed('$error'));
      }
    }
  }

  void _openDay(DateTime day) {
    setState(() => _day = dateOnly(day));
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => DaySheet(
          day: day,
          screen: context,
          onNew: () => unawaited(_newEvent(day)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final access = ref.watch(nativeCalendarAccessProvider).value;
    // Shared calendars show without access to the phone's.
    final shared = ref.watch(icsCalendarProvider) != null;
    final today = _today;
    return Scaffold(
      appBar: WeftAppBar(
        title: Text(l10n.calendarTitle),
        actions: [
          IconButton(
            tooltip: l10n.calendarToday,
            onPressed: _showToday,
            icon: _TodayIcon(today: today),
          ),
          IconButton(
            tooltip: l10n.calendarNewEvent,
            icon: const Icon(Icons.add_rounded),
            onPressed: () => unawaited(_newEvent(_day)),
          ),
          PopupMenuButton<_Mode>(
            tooltip: l10n.calendarView,
            icon: const Icon(Icons.calendar_view_month_outlined),
            initialValue: _mode,
            onSelected: (mode) => setState(() {
              if (_mode == _Mode.month && mode != _Mode.month) {
                _month = _gridMonth;
              }
              if (mode == _Mode.month) _gridMonth = _month;
              _mode = mode;
            }),
            itemBuilder: (_) => [
              for (final (mode, icon, label) in [
                (
                  _Mode.month,
                  Icons.calendar_view_month_outlined,
                  l10n.calendarMonth,
                ),
                (_Mode.agenda, Icons.view_agenda_outlined, l10n.calendarAgenda),
                (_Mode.day, Icons.view_day_outlined, l10n.calendarDay),
              ])
                PopupMenuItem(
                  value: mode,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(icon),
                    title: Text(label),
                    trailing: mode == _mode
                        ? const Icon(Icons.check_rounded)
                        : null,
                  ),
                ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          const SharedCalendarNotice(),
          Expanded(
            child: switch (access) {
              null => const Center(child: CircularProgressIndicator()),
              CalendarAccess(canRead: false) when !shared => _NoAccess(
                onOpen: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const DeviceCalendarScreen(),
                    ),
                  );
                  _reload();
                },
              ),
              _ when _mode == _Mode.month => MonthGrid(
                key: _grid,
                initialMonth: _gridMonth,
                today: today,
                onDay: _openDay,
                onEvent: (event) =>
                    unawaited(showDeviceEventSheet(context, event)),
                onMonth: (month) => setState(() => _gridMonth = month),
              ),
              _ => Column(
                children: [
                  MonthStrip(
                    month: _month,
                    selected: _day,
                    onSelect: (day) => setState(() => _select(day)),
                    onMonth: (month) => setState(() => _month = month),
                  ),
                  Expanded(
                    child: switch (_mode) {
                      _Mode.day => _FadeOverBar(
                        child: DayTimeline(key: ValueKey(_day), day: _day),
                      ),
                      _ => AgendaList(from: _day),
                    },
                  ),
                ],
              ),
            },
          ),
        ],
      ),
    );
  }
}

/// Says on top of the calendar that shared (ICS) calendars are missing from
/// it: some could not be loaded, or this device lost their links. Without it
/// a calendar whose server is down looks like one that was removed.
class SharedCalendarNotice extends ConsumerWidget {
  const SharedCalendarNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(settingsRevisionProvider);
    final lost =
        ref.watch(storesBootstrapProvider).value?.calendarLinksLost ?? false;
    final read = ref.watch(sharedCalendarReadProvider);
    final failed = read.value?.failed ?? 0;
    if (!lost && failed == 0) return const SizedBox.shrink();
    return WeftNoticeCard(
      child: Row(
        children: [
          Icon(
            Icons.sync_problem_rounded,
            size: 20,
            color: context.colors.error,
          ),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
              child: Text(
                lost
                    ? l10n.calendarSharedLinksLost(
                        SettingsPaths.integrations(l10n),
                      )
                    : l10n.calendarSharedFailed(failed),
                style: context.text.bodyMedium,
              ),
            ),
          ),
          if (!lost)
            TextButton(
              onPressed: read.isLoading
                  ? null
                  : () => ref.invalidate(sharedCalendarReadProvider),
              child: Text(l10n.settingsTryAgain),
            ),
        ],
      ),
    );
  }
}

/// Today's date in an outlined rounded box: the button back to today.
class _TodayIcon extends StatelessWidget {
  const _TodayIcon({required this.today});

  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final colour = IconTheme.of(context).color ?? context.colors.onSurface;
    return Container(
      height: 24,
      constraints: const BoxConstraints(minWidth: 24),
      padding: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(
        border: Border.all(color: colour, width: 1.6),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Center(
        widthFactor: 1,
        child: Text(
          DateFormat.d(
            Localizations.localeOf(context).toLanguageTag(),
          ).format(today),
          style: context.text.labelMedium?.copyWith(
            color: colour,
            fontWeight: FontWeight.w700,
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// One day's events, from a tap on the day in the month grid, with "New
/// event". A tap on an event closes this and shows the event, which can be
/// opened in the calendar app or deleted.
class DaySheet extends ConsumerWidget {
  const DaySheet({
    super.key,
    required this.day,
    required this.screen,
    required this.onNew,
  });

  final DateTime day;

  /// The screen under the sheet, where the event's own sheet opens.
  final BuildContext screen;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final from = dateOnly(day);
    final hidden = ref.watch(deletedDeviceEventsProvider);
    final events = [
      for (final event
          in ref
                  .watch(
                    calendarEventsProvider((
                      from: from,
                      to: DateTime(from.year, from.month, from.day + 1),
                    )),
                  )
                  .value ??
              const <DeviceEvent>[])
        if (!hidden.contains(event.id)) event,
    ];
    final colours = calendarColours(ref);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                0,
                WeftSpace.lg,
                WeftSpace.sm,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  DateFormat.MMMMEEEEd(locale).format(from),
                  style: context.text.titleLarge,
                ),
              ),
            ),
            if (events.isEmpty)
              Padding(
                padding: const EdgeInsets.all(WeftSpace.lg),
                child: Text(
                  l10n.calendarNothing,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final event in events)
                      EventRow(
                        event: event,
                        colour: colours[event.calendarId],
                        swipeToDelete: false,
                        onTap: () {
                          Navigator.of(context).pop();
                          unawaited(showDeviceEventSheet(screen, event));
                        },
                      ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(WeftSpace.lg),
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.add_rounded),
                label: Text(l10n.calendarNewEvent),
                onPressed: () {
                  Navigator.of(context).pop();
                  onNew();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoAccess extends StatelessWidget {
  const _NoAccess({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding:
          const EdgeInsets.all(WeftSpace.xl) +
          EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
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

/// One month as a compact grid in the header card: under every day a dot in
/// the colour of each calendar with an event on it, the chosen day filled,
/// today outlined.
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
    final events = ref.watch(calendarEventsProvider(range)).value ?? const [];
    final calendars = calendarColours(ref);
    final counts = <int, int>{};
    final marks = <int, Set<Color>>{};
    for (final event in events) {
      final colour = calendars[event.calendarId] ?? context.colors.primary;
      // An event spanning days marks each of them.
      var d = DateTime(event.start.year, event.start.month, event.start.day);
      final last = lastDayOf(event);
      while (!d.isAfter(last) && d.isBefore(next)) {
        if (!d.isBefore(first)) {
          counts[d.day] = (counts[d.day] ?? 0) + 1;
          (marks[d.day] ??= {}).add(colour);
        }
        d = DateTime(d.year, d.month, d.day + 1);
      }
    }
    final today = DateTime.now();
    final narrow = DateFormat.E(locale);
    final full = DateFormat.MMMMEEEEd(locale);

    return WeftHeroCard(
      padding: const EdgeInsets.all(WeftSpace.sm),
      builder: (context, hero) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                color: hero.ink,
                tooltip: l10n.calendarPreviousMonth,
                icon: const Icon(Icons.chevron_left_rounded),
                onPressed: () => onMonth(DateTime(month.year, month.month - 1)),
              ),
              Expanded(
                child: Text(
                  DateFormat.yMMMM(locale).format(month),
                  textAlign: TextAlign.center,
                  style: context.text.titleLarge?.copyWith(
                    color: hero.ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                color: hero.ink,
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
                      style: context.text.labelSmall?.copyWith(color: hero.ink),
                    ),
                  ),
              ],
            ),
          ),
          GridView(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              mainAxisExtent: _DayCell.circleOf(context) + 12,
            ),
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            physics: const NeverScrollableScrollPhysics(),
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
                  marks: marks[d] ?? const {},
                  hero: hero,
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
    required this.marks,
    required this.hero,
    required this.label,
    required this.onTap,
  });

  final DateTime day;
  final bool selected;
  final bool today;

  /// The colours of the calendars with something on this day.
  final Set<Color> marks;
  final WeftHeroInk hero;
  final String label;
  final ValueChanged<DateTime> onTap;

  static const double _dot = 7;

  /// The circle around a date, as large as the text needs and no wider than a
  /// seventh of a phone.
  static double circleOf(BuildContext context) =>
      (MediaQuery.textScalerOf(context).scale(12) + 18).clamp(30, 44);

  @override
  Widget build(BuildContext context) {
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
              width: circleOf(context),
              height: circleOf(context),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? hero.chosen : null,
                border: today && !selected ? Border.all(color: hero.ink) : null,
              ),
              child: Text(
                // The locale's own digits, as the rest of the date reads.
                DateFormat.d(
                  Localizations.localeOf(context).toLanguageTag(),
                ).format(day),
                style: context.text.bodySmall?.copyWith(
                  color: selected ? hero.onChosen : hero.ink,
                  fontWeight: today || selected ? FontWeight.w700 : null,
                ),
              ),
            ),
            const SizedBox(height: 2),
            SizedBox(
              height: _dot,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final colour in marks.take(3))
                    Container(
                      width: _dot,
                      height: _dot,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colour,
                        // The colour is the calendar's own; the ring is what
                        // sets it off from the card.
                        border: Border.all(color: hero.ink),
                      ),
                    ),
                ],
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
    final hidden = ref.watch(deletedDeviceEventsProvider);
    final events = ref
        .watch(calendarEventsProvider(range))
        .whenData(
          (list) => [
            for (final event in list)
              if (!hidden.contains(event.id)) event,
          ],
        );
    final colours = calendarColours(ref);
    final heading = DateFormat.MMMMEEEEd(locale);

    return switch (events) {
      AsyncData(value: final list) when list.isEmpty => Center(
        child: Text(context.l10n.calendarNothing),
      ),
      AsyncData(value: final list) => ListView(
        padding: EdgeInsets.only(
          bottom: WeftSpace.xl + MediaQuery.paddingOf(context).bottom,
        ),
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
                    color: context.todoColors.heading,
                    fontWeight: FontWeight.w700,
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

/// The colour of the shared (ICS) calendars' events.
const kSharedCalendarColour = Color(0xFF00897B);

/// The calendars' own colours, by id, and the shared calendars'.
Map<String, Color> calendarColours(WidgetRef ref) => {
  for (final calendar in ref.watch(deviceCalendarsProvider).value ?? const [])
    if (int.tryParse((calendar.colorHex ?? '').replaceFirst('#', ''), radix: 16)
        case final value?)
      calendar.id: Color(0xFF000000 | (value & 0xFFFFFF)),
  kSharedCalendarId: kSharedCalendarColour,
};

/// One event in the agenda, as a card in its calendar's colour: time, title,
/// place, and a chat mark for one that came from an invitation. A tap or a long press shows it, with
/// "Open in calendar app" and "Delete"; a swipe deletes it, after asking,
/// unless its calendar is read-only.
class EventRow extends ConsumerWidget {
  const EventRow({
    super.key,
    required this.event,
    this.colour,
    this.swipeToDelete = true,
    this.onTap,
  });

  final DeviceEvent event;
  final Color? colour;

  /// Whether a swipe deletes, as in the agenda.
  final bool swipeToDelete;

  /// Instead of showing the event's sheet.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final time = clockFormat(locale);
    final tone = cardTone(context, colour ?? context.colors.primary);
    final timeStyle = context.text.labelLarge?.copyWith(
      color: tone.strong,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // In large text there is no room for a column of times.
    final beside = MediaQuery.textScalerOf(context).scale(10) <= 13;
    final span = '${time.format(event.start)} – ${time.format(event.end)}';
    final below = [
      if (event.allDay) l10n.eventSheetAllDay else if (!beside) span,
      ?event.location,
    ].join(' · ');
    void open() => unawaited(showDeviceEventSheet(context, event));
    final radius = context.design.card.radius;
    final tile = Material(
      color: tone.card,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: tone.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: MergeSemantics(
        child: Semantics(
          button: true,
          child: InkWell(
            onTap: onTap ?? open,
            onLongPress: onTap ?? open,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 60),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.md,
                  vertical: WeftSpace.sm,
                ),
                child: Row(
                  children: [
                    if (beside && !event.allDay) ...[
                      Semantics(
                        label: span,
                        excludeSemantics: true,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(time.format(event.start), style: timeStyle),
                            Text(
                              time.format(event.end),
                              style: context.text.bodySmall?.copyWith(
                                color: tone.mutedInk,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: WeftSpace.md),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            event.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.bodyLarge?.copyWith(
                              color: tone.ink,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (below.isNotEmpty)
                            Text(
                              below,
                              maxLines: beside ? 1 : 3,
                              overflow: TextOverflow.ellipsis,
                              style: context.text.bodySmall?.copyWith(
                                color: tone.mutedInk,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (event.inviteUid != null) ...[
                      const SizedBox(width: WeftSpace.sm),
                      Tooltip(
                        message: l10n.calendarFromChat,
                        child: Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 18,
                          color: tone.mutedInk,
                          semanticLabel: l10n.calendarFromChat,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    const margin = EdgeInsets.symmetric(
      horizontal: WeftSpace.lg,
      vertical: WeftSpace.xs,
    );
    if (!swipeToDelete ||
        isSharedCalendarEvent(event) ||
        (_calendarOf(ref, event)?.readOnly ?? false)) {
      return Padding(padding: margin, child: tile);
    }
    final colors = context.colors;
    return Dismissible(
      key: ValueKey('event-${event.id}'),
      // Towards the start of the line: right to left, mirrored in RTL.
      direction: DismissDirection.endToStart,
      background: Container(
        margin: margin,
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: radius,
        ),
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsetsDirectional.only(end: WeftSpace.lg),
        child: Icon(
          Icons.delete_outline_rounded,
          color: colors.onErrorContainer,
          semanticLabel: l10n.calendarEventDelete,
        ),
      ),
      // Deleted (and read back) before the row goes; a refusal keeps it.
      confirmDismiss: (_) => confirmAndDeleteDeviceEvent(context, event),
      child: Padding(padding: margin, child: tile),
    );
  }
}

/// Ids of events deleted on this screen, left out until the calendar is
/// read again — so a swiped row never comes back for a frame.
final deletedDeviceEventsProvider =
    NotifierProvider.autoDispose<DeletedDeviceEvents, Set<String>>(
      DeletedDeviceEvents.new,
    );

class DeletedDeviceEvents extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void hide(String id) => state = {...state, id};

  void show(String id) => state = {...state}..remove(id);
}

/// The calendar [event] is in, when the device lists it.
DeviceCalendarInfo? _calendarOf(WidgetRef ref, DeviceEvent event) =>
    _calendarIn(ref.watch(deviceCalendarsProvider).value, event);

DeviceCalendarInfo? _calendarIn(
  List<DeviceCalendarInfo>? calendars,
  DeviceEvent event,
) {
  for (final calendar in calendars ?? const <DeviceCalendarInfo>[]) {
    if (calendar.id == event.calendarId) return calendar;
  }
  return null;
}

/// Opens [event] in the system calendar, saying so on [context] if it
/// cannot.
Future<void> _open(BuildContext context, DeviceEvent event) async {
  final failed = context.l10n.chatCalendarOpenFailed;
  final store = ProviderScope.containerOf(context).read(nativeCalendarProvider);
  try {
    await store.open(event.id);
  } on Object catch (error) {
    debugPrint('weft: event did not open in the calendar: $error');
    if (context.mounted) showWeftMessage(context, failed);
  }
}

/// Shows [event]: when, where, which calendar, with "Open in calendar app"
/// and "Delete" — or, in a read-only calendar, why it cannot be deleted
/// here.
Future<void> showDeviceEventSheet(BuildContext context, DeviceEvent event) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => DeviceEventSheet(event: event, screen: context),
    );

/// The sheet behind [showDeviceEventSheet].
class DeviceEventSheet extends ConsumerWidget {
  const DeviceEventSheet({
    super.key,
    required this.event,
    required this.screen,
  });

  final DeviceEvent event;

  /// The screen under the sheet, which outlives it: messages after a delete
  /// show there.
  final BuildContext screen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final calendar = _calendarOf(ref, event);
    // A shared calendar's event is not in the phone's calendar app at all.
    final shared = isSharedCalendarEvent(event);
    final readOnly = calendar?.readOnly ?? false;
    final time = clockFormat(locale);
    final day = DateFormat.MMMMEEEEd(locale);
    final when = event.allDay
        ? '${day.format(event.start)} · ${l10n.eventSheetAllDay}'
        : '${day.format(event.start)} · '
              '${time.format(event.start)} – ${time.format(event.end)}';
    final muted = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.lg,
          0,
          WeftSpace.lg,
          WeftSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(event.title, style: context.text.titleLarge),
            const SizedBox(height: WeftSpace.sm),
            Text(when, style: muted),
            if (event.location case final place?) Text(place, style: muted),
            if (calendar != null)
              Text(calendarPickerLabel(calendar, l10n), style: muted),
            if (shared) ...[
              const SizedBox(height: WeftSpace.md),
              Text(l10n.calendarSharedReadOnly),
            ] else if (readOnly) ...[
              const SizedBox(height: WeftSpace.md),
              Text(l10n.calendarReadOnly),
            ],
            if (!shared) ...[
              const SizedBox(height: WeftSpace.lg),
              OutlinedButton.icon(
                icon: const Icon(Icons.open_in_new_rounded),
                label: Text(l10n.eventSheetOpenApp),
                onPressed: () {
                  Navigator.of(context).pop();
                  unawaited(_open(screen, event));
                },
              ),
              if (!readOnly) ...[
                const SizedBox(height: WeftSpace.sm),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: context.colors.error,
                    foregroundColor: context.colors.onError,
                  ),
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: Text(l10n.calendarEventDelete),
                  // The sheet closes first, so the question and what comes of
                  // it (Undo, "Open in calendar app") are on the screen.
                  onPressed: () {
                    Navigator.of(context).pop();
                    unawaited(confirmAndDeleteDeviceEvent(screen, event));
                  },
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// Asks, deletes [event] from the device calendar, reads it back and says
/// how it went on [context]'s screen — with Undo for a one-off event, and
/// "Open in calendar app" when the calendar kept it. True when it is gone.
///
/// [context] is the screen, not a sheet over it: the messages and Undo
/// outlive the sheet.
Future<bool> confirmAndDeleteDeviceEvent(
  BuildContext context,
  DeviceEvent event,
) async {
  final l10n = context.l10n;
  final container = ProviderScope.containerOf(context);
  final sure = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(l10n.calendarDeleteConfirmTitle),
      content: Text(
        [
          l10n.calendarDeleteConfirmBody(event.title),
          if (event.recurring) l10n.calendarDeleteConfirmOccurrence,
        ].join('\n\n'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(false),
          child: Text(l10n.commonCancel),
        ),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: dialog.colors.error),
          onPressed: () => Navigator.of(dialog).pop(true),
          child: Text(l10n.commonDelete),
        ),
      ],
    ),
  );
  if (sure != true || !context.mounted) return false;

  final store = container.read(nativeCalendarProvider);
  final outcome = await deleteDeviceEvent(
    store,
    event,
    calendar: _calendarIn(container.read(deviceCalendarsProvider).value, event),
  );
  if (!context.mounted) return outcome == EventDeleteOutcome.deleted;
  final openApp = SnackBarAction(
    label: l10n.eventSheetOpenApp,
    onPressed: () => unawaited(_open(context, event)),
  );
  switch (outcome) {
    case EventDeleteOutcome.deleted:
      container.read(deletedDeviceEventsProvider.notifier).hide(event.id);
      container.invalidate(deviceEventsProvider);
      showWeftMessage(
        context,
        l10n.calendarEventDeleted,
        action: event.recurring
            ? null
            : SnackBarAction(
                label: l10n.calendarUndo,
                onPressed: () => unawaited(
                  _restore(
                    container,
                    store,
                    event,
                    ScaffoldMessenger.maybeOf(context),
                    l10n.calendarRestoreFailed,
                  ),
                ),
              ),
      );
      return true;
    case EventDeleteOutcome.readOnly:
      showWeftMessage(context, l10n.calendarReadOnly, action: openApp);
      return false;
    case EventDeleteOutcome.failed:
      showWeftMessage(context, l10n.calendarDeleteFailed, action: openApp);
      return false;
  }
}

/// Writes [event] back after a delete: the snack bar's Undo. Takes what it
/// needs up front — a swiped row is gone by the time Undo is pressed.
Future<void> _restore(
  ProviderContainer container,
  NativeCalendar store,
  DeviceEvent event,
  ScaffoldMessengerState? messenger,
  String failed,
) async {
  try {
    await restoreDeviceEvent(store, event);
  } on Object catch (error) {
    debugPrint('weft: deleted event could not be put back: $error');
    messenger?.showSnackBar(SnackBar(content: Text(failed)));
  }
  container.invalidate(deviceEventsProvider);
}

/// A device event as `kalender` draws it.
class _Tile extends KalenderEvent {
  _Tile(this.source)
    : super(
        start: source.start,
        // A moment has no length; it is drawn a quarter of an hour long.
        end: source.end.isAfter(source.start)
            ? source.end
            : source.start.add(const Duration(minutes: 15)),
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

/// One day hour by hour, through `kalender`: no dragging, no resizing, no
/// creating. A tap shows the event, as in the agenda.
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
      calendarEventsProvider((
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
    final colours = calendarColours(ref);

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
            unawaited(showDeviceEventSheet(context, (event as _Tile).source)),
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

/// A day's hours above a floating bar. They cannot run on behind it, as the
/// view has no room after its last hour, so they fade out over it as long as
/// there is more to scroll to.
class _FadeOverBar extends StatefulWidget {
  const _FadeOverBar({required this.child});

  final Widget child;

  @override
  State<_FadeOverBar> createState() => _FadeOverBarState();
}

class _FadeOverBarState extends State<_FadeOverBar> {
  bool _more = true;

  bool _update(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return false;
    final more = metrics.extentAfter > 0;
    if (more != _more) setState(() => _more = more);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final covered = MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: covered),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _update(n.metrics),
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) => _update(n.metrics),
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [
                _more && covered > 0 ? Colors.transparent : Colors.black,
                Colors.black,
              ],
              stops: [0, (WeftSpace.xxl / bounds.height).clamp(0, 1)],
            ).createShader(bounds),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
