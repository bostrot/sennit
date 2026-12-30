import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

/// When a label's chats are "on": a set of weekdays and a time of day, say
/// Work on Monday to Friday from 09:00 to 18:00.
///
/// Outside those hours the label's chats can leave the inbox ([hideOutside]),
/// stop notifying ([muteOutside]), or both.
///
/// Held like `QuietHours`: minutes since local midnight plus the UTC offset of
/// the device that last wrote it, so a push decided in a background isolate —
/// which may not know the user's timezone at all — reaches the same verdict as
/// the inbox drawn in the foreground.
@immutable
class LabelSchedule {
  LabelSchedule({
    Set<int> days = const {
      DateTime.monday,
      DateTime.tuesday,
      DateTime.wednesday,
      DateTime.thursday,
      DateTime.friday,
    },
    this.startMinute = 9 * 60,
    this.endMinute = 18 * 60,
    this.offsetMinutes = 0,
    this.hideOutside = true,
    this.muteOutside = true,
  }) : days = Set.unmodifiable({
         for (final day in days)
           if (day >= DateTime.monday && day <= DateTime.sunday) day,
       });

  /// The weekdays the hours apply on, [DateTime.monday] (1) to
  /// [DateTime.sunday] (7). A day not in the set is off all day.
  final Set<int> days;

  /// Start of the active hours, minutes since local midnight (09:00 → 540).
  final int startMinute;

  /// End of the active hours, exclusive (18:00 → 1080). Before [startMinute]
  /// the hours run past midnight, and belong to the day they started on: a
  /// Friday 22:00 → 02:00 shift is still on at 01:00 on Saturday.
  final int endMinute;

  /// The user's UTC offset in minutes when the schedule was last written or
  /// checked. See `QuietHours.offsetMinutes`.
  final int offsetMinutes;

  /// Outside the hours the label's chats leave the inbox's main list. Still
  /// reachable by picking the label, and by search.
  final bool hideOutside;

  /// Outside the hours the label's chats do not notify, as if muted — so a
  /// mention still gets through when mentions break through mutes.
  final bool muteOutside;

  static const int _minutesPerDay = 24 * 60;

  /// Whether the label is in its active hours at [now], in any timezone.
  ///
  /// Equal start and end mean the whole of each chosen day, the reading
  /// "Mon–Fri, all day" needs; `QuietHours` reads it as "never" because there
  /// an empty window is the safe default, and here it is a full one.
  bool isActiveAt(DateTime now) {
    final local = now.toUtc().add(Duration(minutes: offsetMinutes));
    final minute = local.hour * 60 + local.minute;
    final today = local.weekday;
    final yesterday = today == DateTime.monday ? DateTime.sunday : today - 1;
    final start = startMinute % _minutesPerDay;
    final end = endMinute % _minutesPerDay;
    if (start == end) return days.contains(today);
    if (start < end) {
      return days.contains(today) && minute >= start && minute < end;
    }
    return (days.contains(today) && minute >= start) ||
        (days.contains(yesterday) && minute < end);
  }

  LabelSchedule copyWith({
    Set<int>? days,
    int? startMinute,
    int? endMinute,
    int? offsetMinutes,
    bool? hideOutside,
    bool? muteOutside,
  }) {
    return LabelSchedule(
      days: days ?? this.days,
      startMinute: startMinute ?? this.startMinute,
      endMinute: endMinute ?? this.endMinute,
      offsetMinutes: offsetMinutes ?? this.offsetMinutes,
      hideOutside: hideOutside ?? this.hideOutside,
      muteOutside: muteOutside ?? this.muteOutside,
    );
  }

  Map<String, Object?> toJson() => {
    'days': days.toList()..sort(),
    'startMinute': startMinute,
    'endMinute': endMinute,
    'offsetMinutes': offsetMinutes,
    'hideOutside': hideOutside,
    'muteOutside': muteOutside,
  };

  /// Reads a schedule back, or null when the blob is not one. Lenient, like
  /// `NotificationPolicy.fromJson`: what fails to parse falls back to "no
  /// schedule", which hides and mutes nothing.
  static LabelSchedule? fromJson(Object? json) {
    if (json is! Map) return null;
    final start = _asInt(json['startMinute']);
    final end = _asInt(json['endMinute']);
    final days = json['days'];
    if (start == null || end == null || days is! List) return null;
    return LabelSchedule(
      days: {for (final day in days) ?_asInt(day)},
      startMinute: start,
      endMinute: end,
      offsetMinutes: _asInt(json['offsetMinutes']) ?? 0,
      hideOutside: json['hideOutside'] == true,
      muteOutside: json['muteOutside'] == true,
    );
  }

  static const SetEquality<int> _days = SetEquality();

  @override
  bool operator ==(Object other) =>
      other is LabelSchedule &&
      _days.equals(other.days, days) &&
      other.startMinute == startMinute &&
      other.endMinute == endMinute &&
      other.offsetMinutes == offsetMinutes &&
      other.hideOutside == hideOutside &&
      other.muteOutside == muteOutside;

  @override
  int get hashCode => Object.hash(
    _days.hash(days),
    startMinute,
    endMinute,
    offsetMinutes,
    hideOutside,
    muteOutside,
  );

  @override
  String toString() =>
      'LabelSchedule($days $startMinute→$endMinute, +${offsetMinutes}m, '
      'hide: $hideOutside, mute: $muteOutside)';
}

/// Every label's schedule, with the labels each chat carries — what the inbox
/// and the notification rules need to ask "is this chat off right now?".
///
/// A chat is off only when *every* label it carries is outside its hours with
/// that choice on. A chat labelled Work and Family stays in the inbox in the
/// evening if Family has no schedule: one label going off duty must not hide a
/// conversation another label still wants seen. A chat with no labels is never
/// off.
@immutable
class LabelSchedules {
  LabelSchedules({
    Map<String, Set<String>> labelsByChat = const {},
    Map<String, LabelSchedule> schedules = const {},
  }) : labelsByChat = Map.unmodifiable(labelsByChat),
       schedules = Map.unmodifiable(schedules);

  /// No schedules at all: nothing is ever hidden or muted.
  static final LabelSchedules none = LabelSchedules();

  final Map<String, Set<String>> labelsByChat;
  final Map<String, LabelSchedule> schedules;

  bool get isEmpty => schedules.isEmpty;

  /// Whether [chatId] is out of the inbox at [now].
  bool isHiddenAt(String chatId, DateTime now) =>
      _offAt(chatId, now, (s) => s.hideOutside);

  /// Whether [chatId] is muted by its labels' hours at [now].
  bool isMutedAt(String chatId, DateTime now) =>
      _offAt(chatId, now, (s) => s.muteOutside);

  /// The hours that mute [chatId]: it is muted while none of them is active.
  /// Empty when no hour can, because it has no label or one label never mutes.
  List<LabelSchedule> mutingHours(String chatId) {
    final hours = <LabelSchedule>[];
    for (final label in labelsByChat[chatId] ?? const <String>{}) {
      final schedule = schedules[label];
      if (schedule == null || !schedule.muteOutside) return const [];
      hours.add(schedule);
    }
    return hours;
  }

  /// The labels outside their hours at [now] with [hideOutside] on.
  Set<String> hiddenLabelsAt(DateTime now) => {
    for (final entry in schedules.entries)
      if (entry.value.hideOutside && !entry.value.isActiveAt(now)) entry.key,
  };

  bool _offAt(
    String chatId,
    DateTime now,
    bool Function(LabelSchedule schedule) applies,
  ) {
    if (schedules.isEmpty) return false;
    final labels = labelsByChat[chatId];
    if (labels == null || labels.isEmpty) return false;
    for (final label in labels) {
      final schedule = schedules[label];
      if (schedule == null || !applies(schedule)) return false;
      if (schedule.isActiveAt(now)) return false;
    }
    return true;
  }

  /// The schedules blob (`labels.schedules`): label name to schedule.
  static Map<String, LabelSchedule> schedulesFromJson(Object? json) {
    if (json is! Map) return const {};
    return {
      for (final entry in json.entries)
        if (entry.key is String)
          entry.key as String: ?LabelSchedule.fromJson(entry.value),
    };
  }

  static Map<String, Object?> schedulesToJson(
    Map<String, LabelSchedule> schedules,
  ) => {
    for (final label in schedules.keys.toList()..sort())
      label: schedules[label]!.toJson(),
  };

  /// The labels blob (`labels.by_chat`): `{"chats": {chatId: [label…]}}`.
  static Map<String, Set<String>> labelsFromJson(Object? json) {
    final byChat = json is Map ? json['chats'] : null;
    if (byChat is! Map) return const {};
    return {
      for (final entry in byChat.entries)
        if (entry.key is String && entry.value is List)
          entry.key as String: {
            for (final label in entry.value as List)
              if (label is String && label.isNotEmpty) label,
          },
    };
  }

  /// Both blobs as the settings store holds them, for a caller with no
  /// Riverpod container — the background push isolate.
  static LabelSchedules fromJson({
    required Object? labels,
    required Object? schedules,
  }) {
    final parsed = schedulesFromJson(schedules);
    if (parsed.isEmpty) return none;
    return LabelSchedules(
      labelsByChat: labelsFromJson(labels),
      schedules: parsed,
    );
  }
}

int? _asInt(Object? value) => switch (value) {
  final int v => v,
  final num v => v.round(),
  _ => null,
};
