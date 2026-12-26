import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import '../occasions/occasions.dart' show CalendarDay;
import '../todo/todo_item.dart';
import 'now_marks.dart';

/// Why somebody is on the page "Nobody forgotten", in the page's order.
enum NowOwedKind {
  /// The user asked something and has no answer.
  answer,

  /// An open to-do from the chat with them.
  todo,

  /// Their birthday is within a week.
  birthday,

  /// Somebody pinned, or with a birthday soon, and no message for long.
  quiet,
}

/// One row of the page.
@immutable
class NowOwed {
  const NowOwed(this.kind, this.chat, {this.todo, this.birthday});

  final NowOwedKind kind;
  final Chat chat;

  /// What is to do, for [NowOwedKind.todo].
  final TodoItem? todo;

  /// The day of the birthday, also on a [NowOwedKind.quiet] row that has one.
  final CalendarDay? birthday;

  /// What the row is kept apart by.
  String get id => switch (todo) {
    final todo? => '$_about${todo.id}',
    _ => '$_about${chat.id}',
  };

  /// Not a room alone: that is the mark of a question on the start tab.
  String get _about => '${kind.name}/';

  /// What the row is put away under, the same on every device.
  String get markId => switch (todo) {
    final todo? => '$_about${todo.id}',
    _ => NowMarkStore.idFor(
      chat,
      about: _about,
      message: kind == NowOwedKind.answer,
    ),
  };

  NowMark? _markIn(Map<String, NowMark> marks) => todo == null
      ? NowMarkStore.find(marks, chat, about: _about)
      : marks[markId];

  /// Whether the two draw the same row.
  bool sameAs(NowOwed other) =>
      other.kind == kind &&
      other.birthday?.key == birthday?.key &&
      other.todo?.id == todo?.id &&
      other.todo?.title == todo?.title &&
      other.todo?.due == todo?.due &&
      Chat.sameContentList([other.chat], [chat]);
}

/// How long a question is left alone before it counts as unanswered.
const Duration kNowAskedAfter = Duration(days: 1);

/// How old a question may be. Longer than what the user owes others stays on
/// the start tab: whoever has not answered in a week may still do.
const Duration kNowAskedMaxAge = Duration(days: 14);

/// How long there has been no message with somebody when it has been a while.
const Duration kNowQuietAfter = Duration(days: 30);

/// How many days ahead a birthday is mentioned. Under a week, so that the
/// name of the day says which one.
const int kNowBirthdayDays = 6;

/// How many days ahead a to-do is mentioned.
const int kNowTodoDays = 7;

/// Everyone who could be forgotten in [chats] at [now], without asking a
/// model. Only people, never a group.
///
/// * An answer is missing when the last thing said is the user's own, asks
///   something ([expectsAnswer]), and is from between [kNowAskedAfter] and
///   [kNowAskedMaxAge] ago. A reaction from them answers it.
/// * A to-do counts when it came from a chat with one person and is due
///   within [kNowTodoDays], late, or has no day.
///   [todos] come in the order of the to-do list, and stay in it.
/// * [birthdays] are by chat id, already within [kNowBirthdayDays].
/// * It has been a while with somebody the user has pinned, or whose birthday
///   it is, when the last message is older than [kNowQuietAfter]. Not with
///   everybody else: most old chats are over, not forgotten.
///
/// [leftOut] is what only the app knows, as for `nowQueue`.
List<NowOwed> nowForgotten(
  Iterable<Chat> chats, {
  required DateTime now,
  Iterable<TodoItem> todos = const [],
  Map<String, CalendarDay> birthdays = const {},
  Map<String, NowMark> marks = const {},
  bool Function(Chat chat)? leftOut,
}) {
  final people = [
    for (final chat in chats)
      if (!chat.isGroup &&
          !chat.isNoteToSelf &&
          !chat.archived &&
          !chat.muted &&
          !chat.isPendingRequest &&
          !looksAutomated(chat) &&
          !(leftOut?.call(chat) ?? false))
        chat,
  ];
  final byId = {
    for (final chat in people)
      for (final id in [...chat.roomIds, chat.id]) id: chat,
  };
  final rows = <NowOwed>[
    for (final chat in people)
      if (_unanswered(chat, now)) NowOwed(NowOwedKind.answer, chat),
    for (final todo in todos)
      if (!todo.done && _near(todo, now))
        if (byId[todo.latestSource?.roomId] ?? byId[todo.chatId]
            case final chat?)
          NowOwed(NowOwedKind.todo, chat, todo: todo),
  ];
  for (final chat in people) {
    final birthday = birthdays[chat.id];
    final last = chat.lastMessage?.timestamp;
    final quiet = last != null && now.difference(last) > kNowQuietAfter;
    if (birthday == null && !(quiet && chat.pinned)) continue;
    rows.add(
      NowOwed(
        quiet ? NowOwedKind.quiet : NowOwedKind.birthday,
        chat,
        birthday: birthday,
      ),
    );
  }
  final place = {for (final (index, todo) in todos.indexed) todo.id: index};
  rows
    ..removeWhere((row) => _putAway(row, row._markIn(marks), now))
    ..sort((a, b) {
      final byKind = a.kind.index.compareTo(b.kind.index);
      if (byKind != 0) return byKind;
      final byUrgency = _urgency(a, place).compareTo(_urgency(b, place));
      return byUrgency != 0 ? byUrgency : a.id.compareTo(b.id);
    });
  return List.unmodifiable(rows);
}

bool _unanswered(Chat chat, DateTime now) {
  final last = chat.lastMessage;
  if (last == null || !last.isOwn) return false;
  final age = now.difference(last.timestamp);
  if (age < kNowAskedAfter || age > kNowAskedMaxAge) return false;
  final reaction = chat.lastReaction;
  return last.deliveryState != DeliveryState.failed &&
      !(reaction != null &&
          !reaction.isOwn &&
          !reaction.timestamp.isBefore(last.timestamp)) &&
      expectsAnswer(last);
}

bool _near(TodoItem todo, DateTime now) {
  final due = todo.due;
  return due == null ||
      CalendarDay.of(now.toLocal()).daysUntil(CalendarDay.of(due)) <=
          kNowTodoDays;
}

/// A question stays put away until they write; the rest for a time, since
/// nothing else would bring it back.
bool _putAway(NowOwed row, NowMark? mark, DateTime now) {
  if (mark == null) return false;
  final last = row.chat.lastMessage;
  return row.kind == NowOwedKind.answer && last != null
      ? mark.holds(last, now)
      : mark.until?.isAfter(now) ?? false;
}

/// When a row put away at [now] may come back; null for "once they write".
DateTime? nowOwedBack(NowOwedKind kind, DateTime now) => switch (kind) {
  NowOwedKind.answer => null,
  NowOwedKind.todo || NowOwedKind.birthday => now.add(const Duration(days: 7)),
  NowOwedKind.quiet => now.add(kNowLongestLater),
};

/// The smaller, the sooner on the page: the longest wait, the earliest day,
/// a to-do by its [place] in the list. What has no day comes after what has
/// one.
int _urgency(NowOwed row, Map<String, int> place) {
  const never = 1 << 52;
  final last = row.chat.lastMessage?.timestamp.millisecondsSinceEpoch ?? 0;
  int day(CalendarDay? day) => day == null
      ? never
      : DateTime.utc(day.year, day.month, day.day).millisecondsSinceEpoch;
  return switch (row.kind) {
    NowOwedKind.answer => last,
    NowOwedKind.todo => place[row.todo!.id] ?? never,
    NowOwedKind.birthday => day(row.birthday),
    NowOwedKind.quiet =>
      row.birthday == null ? never + last : day(row.birthday),
  };
}
