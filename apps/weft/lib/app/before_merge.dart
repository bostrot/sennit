import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../data/chat_nicknames.dart';
import 'occasion_providers.dart' show ChatBirthdays;

/// What a chat had of its own before it was merged, kept under its room for as
/// long as the merge lasts. A merge writes what both have under every room, so
/// without this nobody could tell afterwards what was whose.
///
/// Not the unsent text: that is sent or changed, and no copy of it stays.
@immutable
class BeforeMerge {
  const BeforeMerge({
    this.labels = const {},
    this.notifications = const ChatNotificationOverride(),
    this.calendarPin,
    this.snoozedUntil,
    this.reminderExcluded = false,
    this.todoExcluded = false,
    this.retention = RetentionPolicy.off,
    this.names = const {},
  });

  final Set<String> labels;
  final ChatNotificationOverride notifications;
  final String? calendarPin;
  final DateTime? snoozedUntil;
  final bool reminderExcluded;
  final bool todoExcluded;
  final RetentionPolicy retention;

  /// The nickname, the picture and the birthday, by their prefix in
  /// [namePrefixes].
  final Map<String, String> names;

  /// What a merged chat writes under every room it has.
  static const List<String> namePrefixes = [
    ChatNicknames.namePrefix,
    ChatNicknames.photoPrefix,
    ChatBirthdays.prefix,
  ];

  static Map<String, String> namesOf(SettingsStore settings, String room) => {
    for (final prefix in namePrefixes)
      prefix: ?settings.getString('$prefix$room'),
  };

  /// Whether both have a label, a sound, a calendar, a name or the way through
  /// quiet hours that is the same. After a merge that looks like this under
  /// every room, so it may be either's.
  bool sharesWith(BeforeMerge other) =>
      labels.any(other.labels.contains) ||
      notifications.bypassQuietHours && other.notifications.bypassQuietHours ||
      notifications.sound != null &&
          notifications.sound == other.notifications.sound ||
      calendarPin != null && calendarPin == other.calendarPin ||
      names.entries.any((e) => other.names[e.key] == e.value);

  static String _key(String room) => '${WeftSettings.beforeMergePrefix}$room';

  /// Null where nobody has kept it.
  static BeforeMerge? of(SettingsStore settings, String room) {
    final json = settings.getJson(_key(room));
    if (json == null) return null;
    final until = json['snoozed'];
    return BeforeMerge(
      labels: {
        if (json['labels'] case final List<Object?> labels)
          ...labels.whereType<String>(),
      },
      notifications:
          ChatNotificationOverride.fromJson(json['notifications']) ??
          const ChatNotificationOverride(),
      calendarPin: switch (json['calendar']) {
        final String id => id,
        _ => null,
      },
      snoozedUntil: until is int
          ? DateTime.fromMillisecondsSinceEpoch(until)
          : null,
      reminderExcluded: json['noReminders'] == true,
      todoExcluded: json['noTodos'] == true,
      retention:
          RetentionPolicy.fromJson(json['retention']) ?? RetentionPolicy.off,
      names: {
        if (json['names'] case final Map<Object?, Object?> names)
          for (final prefix in namePrefixes)
            if (names[prefix] case final String value) prefix: value,
      },
    );
  }

  static void keep(SettingsStore settings, String room, BeforeMerge? own) {
    if (own == null) {
      if (settings.getString(_key(room)) != null) settings.remove(_key(room));
      return;
    }
    settings.setJson(_key(room), {
      if (own.labels.isNotEmpty) 'labels': own.labels.toList()..sort(),
      if (own.notifications != const ChatNotificationOverride())
        'notifications': own.notifications.toJson(),
      'calendar': ?own.calendarPin,
      'snoozed': ?own.snoozedUntil?.millisecondsSinceEpoch,
      if (own.reminderExcluded) 'noReminders': true,
      if (own.todoExcluded) 'noTodos': true,
      if (own.retention.isActive) 'retention': own.retention.toJson(),
      if (own.names.isNotEmpty) 'names': own.names,
    });
  }
}
