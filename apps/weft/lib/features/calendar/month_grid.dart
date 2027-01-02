import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/native_calendar_providers.dart';
import '../../services/agenda/native_calendar.dart';
import 'calendar_screen.dart' show calendarColours, deletedDeviceEventsProvider;

/// Midnight of [day].
DateTime dateOnly(DateTime day) => DateTime(day.year, day.month, day.day);

/// The Monday of the week [day] is in, at midnight.
DateTime mondayOf(DateTime day) =>
    DateTime(day.year, day.month, day.day - (day.weekday - DateTime.monday));

/// Whole days from [from] to [to], both taken as dates: daylight saving
/// never makes a day 23 hours here.
int daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

/// The ISO 8601 week number of [day]: weeks start on Monday, and week 1 is
/// the one with the year's first Thursday.
int isoWeekNumber(DateTime day) {
  final thursday = DateTime.utc(day.year, day.month, day.day + 4 - day.weekday);
  final dayOfYear = thursday.difference(DateTime.utc(thursday.year)).inDays;
  return dayOfYear ~/ 7 + 1;
}

/// The last day [event] covers: its end is exclusive, so an event ending at
/// midnight does not reach into the next day.
DateTime lastDayOf(DeviceEvent event) {
  final first = dateOnly(event.start);
  if (!event.end.isAfter(event.start)) return first;
  final last = dateOnly(event.end.subtract(const Duration(microseconds: 1)));
  return last.isBefore(first) ? first : last;
}

/// One event placed in a week row: from column [start] (0 is Monday) over
/// [span] days, in lane [lane] counted from the top.
@immutable
class WeekSlot {
  const WeekSlot({
    required this.event,
    required this.start,
    required this.span,
    required this.lane,
    required this.continuesBefore,
    required this.continuesAfter,
  });

  final DeviceEvent event;
  final int start;
  final int span;
  final int lane;

  /// The event began before this week, or ends after it: the bar's edge on
  /// that side is square, as if it ran on.
  final bool continuesBefore;
  final bool continuesAfter;

  int get end => start + span - 1;

  bool covers(int column) => column >= start && column <= end;
}

/// [events] laid out over the week from [monday]: events over several days
/// first, as bars in the top lanes, then the rest of each day under them in
/// the order given. Each takes the lowest lane free on all its days.
List<WeekSlot> layoutWeek(List<DeviceEvent> events, DateTime monday) {
  final placed =
      <({DeviceEvent event, int start, int end, bool multi, int order})>[];
  var order = 0;
  for (final event in events) {
    final first = daysBetween(monday, event.start);
    final last = daysBetween(monday, lastDayOf(event));
    if (last < 0 || first > 6) continue;
    placed.add((
      event: event,
      start: math.max(first, 0),
      end: math.min(last, 6),
      multi: last > first,
      order: order++,
    ));
  }
  placed.sort((a, b) {
    if (a.multi != b.multi) return a.multi ? -1 : 1;
    if (a.multi) {
      if (a.start != b.start) return a.start.compareTo(b.start);
      final length = (b.end - b.start).compareTo(a.end - a.start);
      if (length != 0) return length;
    }
    return a.order.compareTo(b.order);
  });

  final lanes = <List<bool>>[];
  final slots = <WeekSlot>[];
  for (final item in placed) {
    var lane = 0;
    while (lane < lanes.length &&
        lanes[lane].sublist(item.start, item.end + 1).any((taken) => taken)) {
      lane++;
    }
    if (lane == lanes.length) lanes.add(List.filled(7, false));
    for (var column = item.start; column <= item.end; column++) {
      lanes[lane][column] = true;
    }
    final first = daysBetween(monday, item.event.start);
    final last = daysBetween(monday, lastDayOf(item.event));
    slots.add(
      WeekSlot(
        event: item.event,
        start: item.start,
        span: item.end - item.start + 1,
        lane: lane,
        continuesBefore: first < 0,
        continuesAfter: last > 6,
      ),
    );
  }
  return slots;
}

/// What a week row with room for [lanes] lanes draws of [slots]: the slots
/// shown, and for each day with more than fits how many it hides — shown as
/// "+n" in the day's last lane.
({List<WeekSlot> shown, List<int> hidden}) fitWeek(
  List<WeekSlot> slots,
  int lanes,
) {
  final full = List.filled(7, false);
  for (final slot in slots) {
    if (slot.lane < lanes) continue;
    for (var column = slot.start; column <= slot.end; column++) {
      full[column] = true;
    }
  }
  // A day that overflows gives its last lane to "+n"; a bar over it that
  // sat in that lane is hidden, which can make its other days overflow too.
  bool hides(WeekSlot slot) {
    for (var column = slot.start; column <= slot.end; column++) {
      if (slot.lane >= (full[column] ? lanes - 1 : lanes)) return true;
    }
    return false;
  }

  var changed = true;
  while (changed) {
    changed = false;
    for (final slot in slots) {
      if (!hides(slot)) continue;
      for (var column = slot.start; column <= slot.end; column++) {
        if (!full[column]) changed = full[column] = true;
      }
    }
  }
  final hidden = List.filled(7, 0);
  final shown = <WeekSlot>[];
  for (final slot in slots) {
    if (!hides(slot)) {
      shown.add(slot);
      continue;
    }
    for (var column = slot.start; column <= slot.end; column++) {
      hidden[column]++;
    }
  }
  return (shown: shown, hidden: hidden);
}

/// How many weeks the grid scrolls each way from where it opened.
const int _kWeeksEachWay = 600;

/// The width of the week number column.
const double _kWeekColumn = 30;

/// The gap between the header card and the window's edge.
const double _kHeaderMargin = WeftSpace.xs;

/// The month as a full-height grid, scrolling on through the weeks: Monday
/// first, the ISO week number beside each row, every event a coloured chip
/// on its day and an event over several days one bar across them.
///
/// Events past are muted, a light chip with the calendar's colour as a bar
/// at its start; today's and later ones are filled with it. Days of the
/// months around the one in view are greyed. Rows are built as they scroll
/// in, each reading only its own week of events.
class MonthGrid extends ConsumerStatefulWidget {
  const MonthGrid({
    super.key,
    required this.initialMonth,
    required this.today,
    required this.onDay,
    required this.onEvent,
    this.onMonth,
  });

  /// The month at the top when the grid opens.
  final DateTime initialMonth;
  final DateTime today;

  /// A tap on a day, outside its events.
  final ValueChanged<DateTime> onDay;
  final ValueChanged<DeviceEvent> onEvent;

  /// The month in view changed, as the user scrolls.
  final ValueChanged<DateTime>? onMonth;

  @override
  ConsumerState<MonthGrid> createState() => MonthGridState();
}

class MonthGridState extends ConsumerState<MonthGrid> {
  final _forward = UniqueKey();
  final _scroll = ScrollController();
  late DateTime _anchor;
  late DateTime _month;
  double _rowHeight = 0;

  /// How much of the view's bottom a bar lies over.
  double _covered = 0;

  /// The month in view.
  DateTime get month => _month;

  @override
  void initState() {
    super.initState();
    _month = DateTime(widget.initialMonth.year, widget.initialMonth.month);
    _anchor = mondayOf(_month);
    _scroll.addListener(_followScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  DateTime _week(int index) =>
      DateTime(_anchor.year, _anchor.month, _anchor.day + 7 * index);

  /// The month of the row in the middle of the view — read off its Thursday,
  /// as ISO counts a week to the month that has most of it.
  void _followScroll() {
    if (_rowHeight <= 0 || !_scroll.hasClients) return;
    final position = _scroll.position;
    final middle =
        position.pixels + (position.viewportDimension - _covered) / 2;
    final week = _week((middle / _rowHeight).floor());
    final thursday = DateTime(week.year, week.month, week.day + 3);
    final month = DateTime(thursday.year, thursday.month);
    if (month == _month) return;
    setState(() => _month = month);
    widget.onMonth?.call(month);
  }

  /// Scrolls so that [month]'s first week is at the top.
  void showMonth(DateTime month) {
    final first = DateTime(month.year, month.month);
    final index = daysBetween(_anchor, mondayOf(first)) ~/ 7;
    if (!_scroll.hasClients || _rowHeight <= 0) return;
    final target = index * _rowHeight;
    final distance = (target - _scroll.offset).abs();
    if (distance > _scroll.position.viewportDimension * 3) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colours = calendarColours(ref);
    final hidden = ref.watch(deletedDeviceEventsProvider);
    Widget row(int index) => _WeekRow(
      monday: _week(index),
      month: _month,
      today: widget.today,
      colours: colours,
      hidden: hidden,
      onDay: widget.onDay,
      onEvent: widget.onEvent,
    );

    return Column(
      children: [
        _MonthHeader(month: _month, today: widget.today),
        const SizedBox(height: WeftSpace.sm),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              // Six weeks fill the screen above a bar, so every month fits
              // whole; a short window keeps rows tall enough for a few events.
              _covered = MediaQuery.paddingOf(context).bottom;
              _rowHeight = math.max(
                MediaQuery.textScalerOf(context).scale(96),
                (box.maxHeight - _covered) / 6,
              );
              return CustomScrollView(
                controller: _scroll,
                center: _forward,
                slivers: [
                  SliverFixedExtentList(
                    itemExtent: _rowHeight,
                    delegate: SliverChildBuilderDelegate(
                      (_, i) => row(-1 - i),
                      childCount: _kWeeksEachWay,
                    ),
                  ),
                  SliverFixedExtentList(
                    key: _forward,
                    itemExtent: _rowHeight,
                    delegate: SliverChildBuilderDelegate(
                      (_, i) => row(i),
                      childCount: _kWeeksEachWay,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

/// The month in view and the weekday letters over the grid, Monday first and
/// today's marked, as the screen's header card.
class _MonthHeader extends StatelessWidget {
  const _MonthHeader({required this.month, required this.today});

  final DateTime month;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final narrow = DateFormat.EEEEE(locale);
    final title = month.year == today.year
        ? DateFormat.MMMM(locale)
        : DateFormat.yMMMM(locale);
    return WeftHeroCard(
      // Nearly to the window's edges, so each letter stands over its column.
      margin: const EdgeInsets.symmetric(horizontal: _kHeaderMargin),
      padding: const EdgeInsets.symmetric(vertical: WeftSpace.md),
      builder: (context, hero) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
            child: Semantics(
              header: true,
              child: Text(
                title.format(month),
                style:
                    WeftHeroCard.largeType(context) ??
                    context.text.headlineSmall?.copyWith(
                      color: hero.ink,
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
          ),
          const SizedBox(height: WeftSpace.sm),
          ExcludeSemantics(
            child: Row(
              children: [
                const SizedBox(width: _kWeekColumn - _kHeaderMargin),
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Center(
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 26),
                        padding: const EdgeInsets.symmetric(
                          horizontal: WeftSpace.xs,
                          vertical: WeftSpace.xxs,
                        ),
                        decoration: today.weekday == i + 1
                            ? BoxDecoration(
                                color: hero.chosen,
                                borderRadius: WeftRadius.pill,
                              )
                            : null,
                        child: Text(
                          // 2024-01-01 was a Monday.
                          narrow.format(DateTime(2024, 1, 1 + i)),
                          textAlign: TextAlign.center,
                          style: context.text.labelMedium?.copyWith(
                            color: today.weekday == i + 1
                                ? hero.onChosen
                                : hero.ink,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One week: the week number, seven days, and the week's events over them.
class _WeekRow extends ConsumerWidget {
  const _WeekRow({
    required this.monday,
    required this.month,
    required this.today,
    required this.colours,
    required this.hidden,
    required this.onDay,
    required this.onEvent,
  });

  final DateTime monday;

  /// The month in view: days outside it are greyed.
  final DateTime month;
  final DateTime today;
  final Map<String, Color> colours;
  final Set<String> hidden;
  final ValueChanged<DateTime> onDay;
  final ValueChanged<DeviceEvent> onEvent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = context.colors;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final range = (
      from: monday,
      to: DateTime(monday.year, monday.month, monday.day + 7),
    );
    final events = [
      for (final event
          in ref.watch(calendarEventsProvider(range)).value ??
              const <DeviceEvent>[])
        if (!hidden.contains(event.id)) event,
    ];
    final slots = layoutWeek(events, monday);
    final counts = List.filled(7, 0);
    for (final slot in slots) {
      for (var column = slot.start; column <= slot.end; column++) {
        counts[column]++;
      }
    }
    final scaler = MediaQuery.textScalerOf(context);
    final chipHeight = scaler.scale(16) + 2;
    const gap = 2.0;
    final header = scaler.scale(14) + 14;
    final full = DateFormat.MMMMEEEEd(locale);
    final number = DateFormat.d(locale);
    final week = isoWeekNumber(monday);

    return LayoutBuilder(
      builder: (context, box) {
        final cell = (box.maxWidth - _kWeekColumn) / 7;
        final lanes = math.max(
          1,
          ((box.maxHeight - header - gap) / (chipHeight + gap)).floor(),
        );
        final (:shown, hidden: more) = fitWeek(slots, lanes);
        double top(int lane) => header + lane * (chipHeight + gap);

        return Stack(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: _kWeekColumn,
                  child: Semantics(
                    label: l10n.calendarWeekNumber(week),
                    excludeSemantics: true,
                    child: Align(
                      alignment: AlignmentDirectional.topCenter,
                      child: Container(
                        margin: const EdgeInsets.only(top: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          NumberFormat.decimalPattern(locale).format(week),
                          style: context.text.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                for (var i = 0; i < 7; i++)
                  SizedBox(
                    width: cell,
                    child: _DayCell(
                      day: DateTime(monday.year, monday.month, monday.day + i),
                      number: number,
                      inMonth:
                          DateTime(
                            monday.year,
                            monday.month,
                            monday.day + i,
                          ).month ==
                          month.month,
                      today: today,
                      headerHeight: header,
                      label: l10n.calendarDaySemantics(
                        full.format(
                          DateTime(monday.year, monday.month, monday.day + i),
                        ),
                        counts[i],
                      ),
                      onTap: onDay,
                    ),
                  ),
              ],
            ),
            for (final slot in shown)
              PositionedDirectional(
                start: _kWeekColumn + slot.start * cell + 2,
                top: top(slot.lane),
                width: slot.span * cell - 4,
                height: chipHeight,
                child: _EventChip(
                  slot: slot,
                  colour: colours[slot.event.calendarId] ?? colors.primary,
                  past: lastDayOf(slot.event).isBefore(dateOnly(today)),
                  untitled: l10n.calendarMirrorUntitled,
                  onTap: () => onEvent(slot.event),
                ),
              ),
            for (var i = 0; i < 7; i++)
              if (more[i] > 0)
                PositionedDirectional(
                  start: _kWeekColumn + i * cell + 2,
                  top: top(lanes - 1),
                  width: cell - 4,
                  height: chipHeight,
                  child: ExcludeSemantics(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onDay(
                        DateTime(monday.year, monday.month, monday.day + i),
                      ),
                      child: Text(
                        l10n.calendarMoreEvents(more[i]),
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        softWrap: false,
                        style: context.text.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }
}

/// One day of the grid: its lines, its date at the top — filled when it
/// is today, greyed outside the month in view — and a tap for the day.
class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.number,
    required this.inMonth,
    required this.today,
    required this.headerHeight,
    required this.label,
    required this.onTap,
  });

  final DateTime day;
  final DateFormat number;
  final bool inMonth;
  final DateTime today;
  final double headerHeight;
  final String label;
  final ValueChanged<DateTime> onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isToday = daysBetween(today, day) == 0;
    final line = BorderSide(color: colors.outlineVariant, width: 0.5);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        onTap: () => onTap(day),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: BorderDirectional(start: line, bottom: line),
          ),
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: headerHeight,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  decoration: isToday
                      ? BoxDecoration(
                          color: colors.primary,
                          borderRadius: BorderRadius.circular(6),
                        )
                      : null,
                  child: Text(
                    number.format(day),
                    style: context.text.bodyMedium?.copyWith(
                      color: isToday
                          ? colors.onPrimary
                          : inMonth
                          ? colors.onSurface
                          : colors.onSurfaceVariant.withValues(alpha: 0.6),
                      fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// An event in the grid: a rounded pill with the title cut at its edge.
/// Past ones are muted, with the colour as a bar at the start.
class _EventChip extends StatelessWidget {
  const _EventChip({
    required this.slot,
    required this.colour,
    required this.past,
    required this.untitled,
    required this.onTap,
  });

  final WeekSlot slot;
  final Color colour;
  final bool past;
  final String untitled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    const round = Radius.circular(4);
    final radius = BorderRadiusDirectional.horizontal(
      start: slot.continuesBefore ? Radius.zero : round,
      end: slot.continuesAfter ? Radius.zero : round,
    );
    final ink = past
        ? colors.onSurfaceVariant
        : colour.computeLuminance() > 0.5
        ? Colors.black
        : Colors.white;
    final title = slot.event.title.trim().isEmpty ? untitled : slot.event.title;
    // The day's semantics carry the events; the day sheet lists them for a
    // screen reader, each with its own actions.
    return ExcludeSemantics(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          clipBehavior: Clip.hardEdge,
          decoration: BoxDecoration(
            color: past ? colors.surfaceContainerHighest : colour,
            borderRadius: radius,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (past) Container(width: 3, color: colour),
              Expanded(
                child: Container(
                  alignment: AlignmentDirectional.centerStart,
                  padding: const EdgeInsetsDirectional.only(start: 3, end: 1),
                  child: Text(
                    title,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.clip,
                    style: context.text.labelSmall?.copyWith(
                      color: ink,
                      fontWeight: FontWeight.w500,
                      height: 1.1,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
