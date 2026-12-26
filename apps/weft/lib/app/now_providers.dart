import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart'
    show answeredByReaction, expectsAnswer;

import '../services/now/now_forgotten.dart';
import '../services/now/now_marks.dart';
import '../services/now/now_queue.dart';
import '../services/occasions/occasions.dart';
import '../services/status/status_feed.dart';
import 'labels.dart';
import 'occasion_providers.dart';
import 'providers.dart';
import 'reply_reminder_providers.dart';
import 'snooze.dart';
import 'stores.dart';
import 'thread_attention.dart';
import 'todo_order_providers.dart';

/// Who has been put off or put away on the start tab, here or on another
/// device; see [NowMarkStore.find].
final nowMarksProvider = Provider.autoDispose<Map<String, NowMark>>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  return settings == null ? const {} : NowMarkStore.read(settings);
});

/// The round so far. Beside the notifier, which is made anew whenever the
/// chats change.
class _RoundMemo {
  NowRound? round;
  DateTime? began;
}

final _roundMemo = Provider.autoDispose((ref) => _RoundMemo());

/// Which chats the start tab says nothing about, for reasons that are not in
/// the chat itself: snoozed, notifications turned off ([chatNotifies]), a
/// service room, a status feed, a label outside its hours or a network hidden
/// from the list.
bool Function(Chat chat) nowLeftOut(Ref ref, DateTime now) {
  final notifies = watchChatNotifies(ref, now);
  final snoozes = ref.watch(snoozeViewProvider);
  final service = ref.watch(chatRepositoryProvider).serviceChatIds;
  final statuses = ref.watch(statusChatIdsProvider);
  final hidden = ref.watch(hiddenFromAllProvider);
  // Chats of a label outside its hours are out of the list, and so of here.
  final offDuty = ref.watch(hiddenLabelsProvider);
  ref.watch(chatLabelsProvider);
  final labels = ref.read(chatLabelsProvider.notifier);
  return (chat) =>
      snoozes.isSnoozed(chat.id) ||
      // Asked about the leg the last message came by.
      !notifies(
        chat,
        source: switch (chat.lastMessage) {
          final last? => chat.sourceFor(last.network),
          null => null,
        },
      ) ||
      service.contains(chat.id) ||
      statuses.contains(chat.id) ||
      isStatusBroadcastChat(chat) ||
      labelsOffDuty(labels.ofChat(chat.id), offDuty) ||
      (hidden.isNotEmpty &&
          chat.networks.isNotEmpty &&
          chat.networks.every(hidden.contains));
}

/// The start tab's round: who is waiting for the user, and how many have been
/// dealt with since it began. Null until the chats have loaded.
///
/// Watched by the start tab alone, so with a design that has none nothing here
/// runs. A round lasts until the day is over or the app is closed; what was
/// put off or put away is in the marks and outlives it.
class NowRoundNotifier extends Notifier<NowRound?> {
  @override
  NowRound? build() {
    final memo = ref.watch(_roundMemo);
    final chats = watchAttentionChats(ref);
    if (chats == null) return memo.round;
    final now = ref.watch(clockProvider)();
    final marks = ref.watch(nowMarksProvider);
    final leftOut = nowLeftOut(ref, now);
    final reactionsCount = ref.watch(
      replyReminderSettingsProvider.select((s) => s.reactionsCountAsReply),
    );

    final queue = nowQueue(
      chats,
      now: now,
      marks: marks,
      reactionsCount: reactionsCount,
      leftOut: leftOut,
    );
    if (queue.next case final next?) {
      // At least once a minute, as for a snooze: a timer does not run while
      // the app is suspended.
      var wait = next.difference(now);
      if (wait > const Duration(minutes: 1)) wait = const Duration(minutes: 1);
      final timer = Timer(wait, ref.invalidateSelf);
      ref.onDispose(timer.cancel);
    }

    final today = DateTime(now.year, now.month, now.day);
    final before = memo.began == today ? memo.round : null;
    memo.began = today;
    bool settled(String id) {
      final chat = ChatContent.find(chats, id)?.chat;
      final last = chat?.lastMessage;
      if (chat == null || last == null) return false;
      return last.isOwn ||
          (reactionsCount && answeredByReaction(chat)) ||
          (NowMarkStore.find(marks, chat)?.holds(last, now) ?? false);
    }

    return memo.round = (before ?? const NowRound()).moveTo(
      queue,
      settled: settled,
    );
  }

  /// Every sync hands out new chats, mostly the same ones.
  @override
  bool updateShouldNotify(NowRound? previous, NowRound? next) =>
      previous == null ||
      next == null ||
      previous.queue.later != next.queue.later ||
      !setEquals(previous.done, next.done) ||
      !Chat.sameContentList(previous.queue.waiting, next.queue.waiting);
}

final nowRoundProvider =
    NotifierProvider.autoDispose<NowRoundNotifier, NowRound?>(
      NowRoundNotifier.new,
    );

/// Says [kind] about the message [chat] is waiting with, until [until] for a
/// [NowMarkKind.later]. Returns what takes it back, for an Undo that may be
/// pressed after the card has gone.
VoidCallback markOnNow(
  WidgetRef ref,
  Chat chat,
  NowMarkKind kind, {
  DateTime? until,
}) {
  final message = chat.lastMessage;
  if (message == null) return () {};
  return _mark(
    ref,
    NowMarkStore.idFor(chat),
    NowMark(
      kind: kind,
      eventId: message.eventId,
      sentAt: message.timestamp,
      until: until,
    ),
  );
}

VoidCallback _mark(WidgetRef ref, String id, NowMark mark) {
  final settings = ref.read(storesProvider).settings;
  final revision = ref.read(settingsRevisionProvider.notifier);
  // The one moment the rows are looked at anyway.
  NowMarkStore.tidy(
    settings,
    ref.read(chatsProvider).value ?? const [],
    ref.read(clockProvider)(),
  );
  NowMarkStore.put(settings, id, mark);
  revision.bump();
  return () {
    NowMarkStore.remove(settings, id);
    revision.bump();
  };
}

/// Whose birthday is in the next days, by chat id. Beside the rows, since the
/// address book is asked about every chat and most syncs change none of this.
final _nowBirthdays = Provider.autoDispose<Map<String, CalendarDay>>((ref) {
  ref.watch(chatBirthdaysProvider);
  ref.watch(contactBirthdaysRevisionProvider);
  ref.watch(
    chatsProvider.select(
      (chats) => Object.hashAll([
        for (final chat in chats.value ?? const <Chat>[])
          Object.hash(chat.id, chat.title),
      ]),
    ),
  );
  ref.watch(_nowDay);
  return {
    for (final birthday in upcomingBirthdays(
      today: CalendarDay.of(ref.read(clockProvider)().toLocal()),
      targets: occasionTargets(
        ref,
        ref.read(chatsProvider).value ?? const [],
        ref.read(occasionSettingsProvider),
      ),
      days: kNowBirthdayDays,
    ))
      birthday.chatId: birthday.day,
  };
});

/// Which day it is, read again with every change of the chats.
final _nowDay = Provider.autoDispose<String>((ref) {
  ref.watch(chatsProvider);
  return CalendarDay.of(ref.watch(clockProvider)().toLocal()).key;
});

/// The page "Nobody forgotten". Watched by the start tab and that page alone,
/// so nothing here runs with a design that has neither.
class NowForgottenNotifier extends Notifier<List<NowOwed>> {
  @override
  List<NowOwed> build() {
    final now = ref.watch(clockProvider)();
    return nowForgotten(
      ref.watch(chatsProvider).value ?? const [],
      now: now,
      todos: ref.watch(todosByOrderProvider),
      birthdays: ref.watch(_nowBirthdays),
      marks: ref.watch(nowMarksProvider),
      leftOut: nowLeftOut(ref, now),
    );
  }

  @override
  bool updateShouldNotify(List<NowOwed> previous, List<NowOwed> next) =>
      previous.length != next.length ||
      Iterable<int>.generate(
        next.length,
      ).any((i) => !previous[i].sameAs(next[i]));
}

final nowForgottenProvider =
    NotifierProvider.autoDispose<NowForgottenNotifier, List<NowOwed>>(
      NowForgottenNotifier.new,
    );

/// Takes [row] off the page. Returns what takes that back.
VoidCallback leaveOutOfNow(WidgetRef ref, NowOwed row) {
  final until = nowOwedBack(row.kind, ref.read(clockProvider)());
  final last = row.chat.lastMessage;
  return _mark(
    ref,
    row.markId,
    NowMark(
      kind: until == null ? NowMarkKind.noAnswer : NowMarkKind.later,
      eventId: last?.eventId ?? '',
      sentAt: last?.timestamp ?? ref.read(clockProvider)(),
      until: until,
    ),
  );
}

/// The message in a chat that waits for the user's answer, by its id, or null.
///
/// By the rules of the start tab, which are not asked twice: a question from
/// one person, not too old, not answered and not put away as needing none.
/// Put off until tonight it still waits.
final nowOpenQuestionProvider = Provider.autoDispose.family<String?, String>((
  ref,
  chatId,
) {
  final chat = ref
      .watch(
        chatsProvider.select((chats) => ChatContent.find(chats.value, chatId)),
      )
      ?.chat;
  final last = chat?.lastMessage;
  if (chat == null || last == null || chat.isGroup || !expectsAnswer(last)) {
    return null;
  }
  final now = ref.watch(clockProvider)();
  final waiting = nowQueue(
    [chat],
    now: now,
    marks: {
      if (NowMarkStore.find(ref.watch(nowMarksProvider), chat) case final mark?
          when mark.kind == NowMarkKind.noAnswer)
        chat.id: mark,
    },
    reactionsCount: ref.watch(
      replyReminderSettingsProvider.select((s) => s.reactionsCountAsReply),
    ),
    leftOut: nowLeftOut(ref, now),
  ).waiting;
  return waiting.isEmpty ? null : last.eventId;
});
