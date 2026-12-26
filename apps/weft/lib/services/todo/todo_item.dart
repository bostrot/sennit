import 'package:flutter/foundation.dart';

import 'todo_marks.dart';

/// The easiest a to-do can be: a minute's work.
const int kTodoMinDifficulty = 1;

/// The hardest: something that takes a day or more.
const int kTodoMaxDifficulty = 5;

/// What an entry nobody rated counts as: most things on a list made from
/// chats are small.
const int kTodoDefaultDifficulty = 2;

/// [value] as a difficulty, or null for anything that is not one.
int? todoDifficultyFrom(Object? value) {
  final number = switch (value) {
    int() => value,
    double() when value == value.roundToDouble() => value.toInt(),
    String() => int.tryParse(value.trim()),
    _ => null,
  };
  if (number == null) return null;
  if (number < kTodoMinDifficulty || number > kTodoMaxDifficulty) return null;
  return number;
}

/// The most source messages one entry keeps; past it, the oldest go.
const int kTodoMaxSources = 5;

/// A message a to-do came from: the room it is in and its event id.
///
/// The room rather than the chat, because a merged chat's id names a contact,
/// not a network: the room is what still finds the message after the person
/// is merged or unmerged, and on whichever network it was written. Never the
/// message's words — the row is synced, and the chat already has them.
@immutable
class TodoSource {
  const TodoSource({
    required this.roomId,
    required this.eventId,
    required this.at,
  });

  final String roomId;
  final String eventId;

  /// When the message was sent, so the latest of several can be opened.
  final DateTime at;

  Map<String, Object?> toJson() => {
    'room': roomId,
    'event': eventId,
    'at': at.toUtc().toIso8601String(),
  };

  /// Null for anything that is not a source.
  static TodoSource? fromJson(Object? json) {
    if (json is! Map) return null;
    final room = json['room'];
    final event = json['event'];
    if (room is! String || room.isEmpty || event is! String || event.isEmpty) {
      return null;
    }
    final at = json['at'] is String
        ? DateTime.tryParse(json['at'] as String)?.toLocal()
        : null;
    return TodoSource(
      roomId: room,
      eventId: event,
      at: at ?? DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TodoSource && other.roomId == roomId && other.eventId == eventId;

  @override
  int get hashCode => Object.hash(roomId, eventId);
}

/// [current] and [added] together, each message once, oldest first, at most
/// [kTodoMaxSources] of the newest.
List<TodoSource> mergeTodoSources(
  List<TodoSource> current,
  Iterable<TodoSource> added,
) {
  final byKey = <TodoSource, TodoSource>{
    for (final source in current) source: source,
  };
  for (final source in added) {
    byKey.putIfAbsent(source, () => source);
  }
  final merged = byKey.values.toList()..sort((a, b) => a.at.compareTo(b.at));
  return List.unmodifiable(
    merged.length > kTodoMaxSources
        ? merged.sublist(merged.length - kTodoMaxSources)
        : merged,
  );
}

/// One entry on the user's to-do list.
///
/// Small on purpose: a title, an optional day it is due, whether it is done,
/// and — for the entries the assistant wrote — the conversation it came from,
/// so the list can say *why* something is on it and the assistant can be shown
/// only the open entries of the chat it is reading.
@immutable
class TodoItem {
  const TodoItem({
    required this.id,
    required this.title,
    required this.createdAt,
    this.due,
    this.done = false,
    this.doneAt,
    this.chatId,
    this.chatTitle,
    this.fromAi = false,
    this.difficulty,
    this.sources = const [],
    this.changedAt,
    this.marks = const TodoMarks(),
  });

  final String id;
  final String title;
  final DateTime createdAt;

  /// The day it is due, date only. Null for "whenever".
  final DateTime? due;

  final bool done;
  final DateTime? doneAt;

  /// The conversation the entry came from, when it came from one.
  final String? chatId;
  final String? chatTitle;

  /// Whether the assistant wrote it rather than the user.
  final bool fromAi;

  /// How much work it is, [kTodoMinDifficulty] to [kTodoMaxDifficulty]: set
  /// by the assistant, the AI when one is on, or by hand. Null until any of
  /// them did — see [effectiveDifficulty].
  final int? difficulty;

  /// The messages it came from, oldest first. Empty for entries typed by
  /// hand, and for assistant entries from before sources were kept — those
  /// still have [chatId].
  final List<TodoSource> sources;

  /// When the title, the day or the tick last changed after it was added.
  /// Decides between two changes to the same entry, here and in Apple
  /// Reminders. Null on an entry never changed, or changed by a build from
  /// before this was kept.
  final DateTime? changedAt;

  /// Its priority by hand, its places and what the messages said. Not part of
  /// [toJson]: `TodoStore` keeps these in rows of their own.
  final TodoMarks marks;

  /// The latest time this entry is known to have been written.
  DateTime get touchedAt =>
      [createdAt, ?doneAt, ?changedAt].reduce((a, b) => b.isAfter(a) ? b : a);

  /// [difficulty], or [kTodoDefaultDifficulty] when nobody rated it.
  int get effectiveDifficulty => difficulty ?? kTodoDefaultDifficulty;

  /// The message a tap opens: the newest one it came from.
  TodoSource? get latestSource => sources.isEmpty ? null : sources.last;

  /// Whether a tap has somewhere to go: a message, or at least the chat.
  bool get hasOrigin => sources.isNotEmpty || chatId != null;

  TodoItem copyWith({
    String? title,
    DateTime? due,
    bool clearDue = false,
    bool? done,
    int? difficulty,
    List<TodoSource>? sources,
    DateTime? doneAt,
    DateTime? changedAt,
    TodoMarks? marks,
  }) {
    final nextTitle = title ?? this.title;
    final nextDue = clearDue ? null : (due ?? this.due);
    final nextDone = done ?? this.done;
    final changed =
        nextTitle != this.title || nextDue != this.due || nextDone != this.done;
    return TodoItem(
      id: id,
      title: nextTitle,
      createdAt: createdAt,
      due: nextDue,
      done: nextDone,
      // Stamped on the transition and dropped on the way back, so an entry
      // ticked by mistake does not keep a completion date it never earned.
      // [doneAt] says when, for a tick made elsewhere.
      doneAt: nextDone
          ? (this.done ? this.doneAt : (doneAt ?? DateTime.now()))
          : null,
      chatId: chatId,
      chatTitle: chatTitle,
      fromAi: fromAi,
      difficulty: difficulty ?? this.difficulty,
      sources: sources ?? this.sources,
      changedAt: changed ? (changedAt ?? DateTime.now()) : this.changedAt,
      marks: marks ?? this.marks,
    );
  }

  /// The same entry under [newId].
  TodoItem withId(String newId) => TodoItem(
    id: newId,
    title: title,
    createdAt: createdAt,
    due: due,
    done: done,
    doneAt: doneAt,
    chatId: chatId,
    chatTitle: chatTitle,
    fromAi: fromAi,
    difficulty: difficulty,
    sources: sources,
    changedAt: changedAt,
    marks: marks,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'created': createdAt.toUtc().toIso8601String(),
    if (due != null) 'due': formatTodoDate(due!),
    if (done) 'done': true,
    if (doneAt != null) 'done_at': doneAt!.toUtc().toIso8601String(),
    if (chatId != null) 'chat': chatId,
    if (chatTitle != null) 'chat_title': chatTitle,
    if (fromAi) 'ai': true,
    if (difficulty != null) 'difficulty': difficulty,
    if (sources.isNotEmpty)
      'sources': [for (final source in sources) source.toJson()],
    if (changedAt != null) 'changed': changedAt!.toUtc().toIso8601String(),
  };

  /// Null for anything that is not an entry — never throws, so one bad row
  /// from a newer build costs that row rather than the list.
  static TodoItem? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final title = json['title'];
    if (id is! String || id.isEmpty || title is! String || title.isEmpty) {
      return null;
    }
    DateTime? time(Object? value) =>
        value is String ? DateTime.tryParse(value)?.toLocal() : null;
    return TodoItem(
      id: id,
      title: title,
      createdAt: time(json['created']) ?? DateTime.now(),
      due: json['due'] is String ? parseTodoDate(json['due'] as String) : null,
      done: json['done'] == true,
      doneAt: time(json['done_at']),
      chatId: json['chat'] is String ? json['chat'] as String : null,
      chatTitle: json['chat_title'] is String
          ? json['chat_title'] as String
          : null,
      fromAi: json['ai'] == true,
      difficulty: todoDifficultyFrom(json['difficulty']),
      // Absent on rows from builds before sources: those open the chat.
      sources: json['sources'] is List
          ? mergeTodoSources(const [], [
              for (final entry in json['sources'] as List)
                ?TodoSource.fromJson(entry),
            ])
          : const [],
      changedAt: time(json['changed']),
    );
  }

  static List<TodoItem> listFromJson(Object? json) {
    if (json is! List) return const [];
    return [for (final entry in json) ?TodoItem.fromJson(entry)];
  }

  static List<Object?> listToJson(List<TodoItem> items) => [
    for (final item in items) item.toJson(),
  ];
}

/// `YYYY-MM-DD`, the one date format the list, the model and Home Assistant
/// all agree on.
String formatTodoDate(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

/// The inverse of [formatTodoDate], as a local midnight; null for anything
/// else, including a real-looking date that does not exist.
DateTime? parseTodoDate(String text) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(text.trim());
  if (match == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime(year, month, day);
  // DateTime rolls 2026-02-30 over into March; that is not what was meant.
  if (date.month != month || date.day != day) return null;
  return date;
}
