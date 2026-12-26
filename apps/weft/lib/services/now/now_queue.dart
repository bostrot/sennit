import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import 'now_marks.dart';

/// How old a message may be to be asked about on the start tab. The age reply
/// reminders start from, for the same reason: opening the app for the first
/// time must not dredge up every "thanks!" of the last years.
const Duration kNowMaxAge = kReplyReminderMaxAge;

/// How long one answer is reckoned to take, for "about 2 minutes".
const Duration kNowPerAnswer = Duration(seconds: 20);

/// The people waiting for an answer, and what changes that by itself.
@immutable
class NowQueue {
  const NowQueue({this.waiting = const [], this.later = 0, this.next});

  /// Whom to ask about, in the order to ask.
  final List<Chat> waiting;

  /// How many are put off until later.
  final int later;

  /// When the first of those comes back, or null.
  final DateTime? next;
}

/// Who is waiting for the user in [chats] at [now], without asking any model.
///
/// Someone waits when the last thing said is theirs ([isUnanswered], the rule
/// the "needs reply" filter and the reply reminders go by) and it is not older
/// than [kNowMaxAge]. A group only while a message in it that mentions the
/// user is unread. Never an archived or muted chat, a request, or a sender
/// nobody answers. [leftOut] is what only the app knows: snoozed, muted by its
/// own policy, a service room, a status feed.
///
/// Those who ask something ([expectsAnswer]) come first, and within each half
/// whoever has waited longest.
NowQueue nowQueue(
  Iterable<Chat> chats, {
  required DateTime now,
  Map<String, NowMark> marks = const {},
  bool reactionsCount = true,
  bool Function(Chat chat)? leftOut,
}) {
  final waiting = <Chat>[];
  var later = 0;
  DateTime? next;
  for (final chat in chats) {
    if (!isUnanswered(chat, reactionsCount: reactionsCount) ||
        chat.archived ||
        chat.muted ||
        chat.isPendingRequest ||
        (chat.isGroup && !(chat.unreadCount > 0 && chat.unreadMention))) {
      continue;
    }
    final last = chat.lastMessage!;
    if (now.difference(last.timestamp) > kNowMaxAge ||
        looksAutomated(chat) ||
        (leftOut?.call(chat) ?? false)) {
      continue;
    }
    final mark = NowMarkStore.find(marks, chat);
    if (mark != null && mark.holds(last, now)) {
      if (mark.until case final until? when mark.kind == NowMarkKind.later) {
        later++;
        if (next == null || until.isBefore(next)) next = until;
      }
      continue;
    }
    waiting.add(chat);
  }
  final asks = {for (final chat in waiting) chat.id: _asks(chat)};
  waiting.sort((a, b) {
    if (asks[a.id] != asks[b.id]) return asks[a.id]! ? -1 : 1;
    final byTime = a.lastMessage!.timestamp.compareTo(b.lastMessage!.timestamp);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  });
  return NowQueue(
    waiting: List.unmodifiable(waiting),
    later: later,
    next: next,
  );
}

/// Being named in a group is being asked.
bool _asks(Chat chat) => chat.isGroup || expectsAnswer(chat.lastMessage!);

/// About how many minutes [people] answers take; at least one.
int nowMinutes(int people) {
  final minutes = (kNowPerAnswer * people).inSeconds / 60;
  return minutes < 1 ? 1 : minutes.ceil();
}

/// When something put off at [now] comes back.
///
/// "Tonight" is the hour a snooze calls the evening. Once that is less than an
/// hour away it is [_lateHour], and from an hour before that, tomorrow
/// morning, which is what [tomorrow] says.
({DateTime at, bool tomorrow}) nowLater(DateTime now) {
  final local = now.toLocal();
  DateTime hour(int hour, {int day = 0}) =>
      DateTime(local.year, local.month, local.day + day, hour);
  for (final candidate in [hour(_eveningHour), hour(_lateHour)]) {
    if (candidate.difference(local) >= const Duration(hours: 1)) {
      return (at: candidate, tomorrow: false);
    }
  }
  return (at: hour(_morningHour, day: 1), tomorrow: true);
}

const int _eveningHour = 18;
const int _lateHour = 21;
const int _morningHour = 8;

/// The queue as one sitting: who is next, and how far through it the user is.
@immutable
class NowRound {
  const NowRound({this.queue = const NowQueue(), this.done = const {}});

  final NowQueue queue;

  /// Who has been answered, put off or put away since the round began.
  final Set<String> done;

  Chat? get front => queue.waiting.firstOrNull;
  int get left => queue.waiting.length;
  int get total => left + done.length;

  /// The round once the queue is [next]. [settled] says whether someone who
  /// was waiting has been dealt with, rather than having left some other way,
  /// such as a chat archived on another device.
  ///
  /// Whoever is in front stays there while they wait: a message arriving
  /// elsewhere must not swap the card under the user's finger.
  NowRound moveTo(NowQueue next, {required bool Function(String id) settled}) {
    final waiting = [...next.waiting];
    final at = waiting.indexWhere((chat) => chat.id == front?.id);
    if (at > 0) waiting.insert(0, waiting.removeAt(at));
    final ids = {for (final chat in waiting) chat.id};
    return NowRound(
      queue: NowQueue(
        waiting: List.unmodifiable(waiting),
        later: next.later,
        next: next.next,
      ),
      done: {
        for (final id in {...done, for (final chat in queue.waiting) chat.id})
          if (!ids.contains(id) && (done.contains(id) || settled(id))) id,
      },
    );
  }
}
