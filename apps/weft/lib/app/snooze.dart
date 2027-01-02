import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:intl/intl.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'localisation.dart';
import 'notification_providers.dart';
import 'providers.dart';
import 'stores.dart';

/// Snoozed chats: out of the inbox and quiet until a chosen time, then back at
/// the top of it, marked as back, with their notifications on again.
///
/// One settings row per chat ([WeftSettings.snoozePrefix] + chat id), so
/// device sync carries a snooze to the user's other devices — through the
/// sealed document in Matrix account data — and two devices snoozing different
/// chats at once keep both. With device sync off a snooze stays on the device
/// it was set on.
///
/// The row outlives the snooze on purpose: past its time it is what marks the
/// chat "Back from snooze", until the chat is opened.
///
/// The quiet half is a timed mute in the notification policy for the same
/// span, so every place that already honours a timed mute — the notification
/// rules on and off the main isolate, the push-rule sync, reply reminders —
/// honours a snooze without knowing about it.
@immutable
class SnoozeView {
  const SnoozeView({this.active = const {}, this.returned = const {}});

  /// Chats snoozed right now, and when each comes back.
  final Map<String, DateTime> active;

  /// Chats whose snooze ran out and that have not been opened since, and when
  /// each came back.
  final Map<String, DateTime> returned;

  bool isSnoozed(String chatId) => active.containsKey(chatId);

  @override
  bool operator ==(Object other) =>
      other is SnoozeView &&
      mapEquals(other.active, active) &&
      mapEquals(other.returned, returned);

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(active.entries.map((e) => (e.key, e.value))),
    Object.hashAllUnordered(returned.entries.map((e) => (e.key, e.value))),
  );
}

/// Every snooze row as stored: chat id → when it ends (UTC).
final chatSnoozesProvider = Provider<Map<String, DateTime>>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const {};
  return readSnoozes(settings);
});

/// How long a chat back from snooze keeps its mark and its place on top when
/// it is not opened: after that it is an ordinary row again.
const Duration kSnoozeReturnedFor = Duration(days: 3);

/// [chatSnoozesProvider] split by the clock into what is snoozed and what has
/// come back.
///
/// Rebuilds itself when the next snooze ends — and at least once a minute
/// while any is set, since a timer does not run while the app is suspended and
/// the first minute back has to catch up. A rebuild that changes nothing
/// notifies nobody: [SnoozeView] compares by value.
final snoozeViewProvider = Provider<SnoozeView>((ref) {
  final snoozes = ref.watch(chatSnoozesProvider);
  if (snoozes.isEmpty) return const SnoozeView();
  final now = clock.now();
  final active = <String, DateTime>{};
  final returned = <String, DateTime>{};
  DateTime? next;
  for (final MapEntry(key: id, value: until) in snoozes.entries) {
    if (now.isBefore(until)) {
      active[id] = until;
      if (next == null || until.isBefore(next)) next = until;
    } else if (now.difference(until) < kSnoozeReturnedFor) {
      returned[id] = until;
    }
  }
  if (next != null) {
    var wait = next.difference(now);
    if (wait > const Duration(minutes: 1)) wait = const Duration(minutes: 1);
    final timer = Timer(wait, ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  // Opening a chat that came back is seeing it: the mark has done its job.
  ref.listen(selectedChatProvider, (_, id) {
    if (id != null && returned.containsKey(id)) {
      clearReturnedSnooze(ref, id);
    }
  });
  return SnoozeView(active: active, returned: returned);
});

/// When [chat] sorts in the inbox: its last activity, or the moment it came
/// back from snooze ([returnedAt]) when that is later.
DateTime? snoozeSortTime(Chat chat, DateTime? returnedAt) {
  final last = chat.lastActivityAt;
  if (returnedAt == null) return last;
  return last == null || returnedAt.isAfter(last) ? returnedAt : last;
}

/// Whether the inbox is showing the snoozed chats instead of the others.
class ShowSnoozedNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void toggle() {
    state = !state;
    // One alternative view at a time: the archive and the snoozed list each
    // replace the inbox, and both at once would be neither.
    if (state && ref.read(showArchivedProvider)) {
      ref.read(showArchivedProvider.notifier).toggle();
    }
  }
}

final showSnoozedProvider = NotifierProvider<ShowSnoozedNotifier, bool>(
  ShowSnoozedNotifier.new,
);

/// The snooze rows in [settings], chat id → end (UTC). A row this build cannot
/// read is skipped rather than guessed at.
Map<String, DateTime> readSnoozes(SettingsStore settings) {
  const prefix = WeftSettings.snoozePrefix;
  final out = <String, DateTime>{};
  for (final MapEntry(:key, :value) in settings.all().entries) {
    if (!key.startsWith(prefix)) continue;
    final until = _untilOf(value);
    if (until != null) out[key.substring(prefix.length)] = until;
  }
  return out;
}

DateTime? _untilOf(String raw) {
  try {
    final json = jsonDecode(raw);
    if (json is! Map) return null;
    final ms = json['until'];
    if (ms is! int) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  } on FormatException {
    return null;
  }
}

/// Files [until] as the end of [chatId]'s snooze, or takes the snooze away.
void writeSnooze(SettingsStore settings, String chatId, DateTime? until) {
  final key = WeftSettings.snoozePrefix + chatId;
  if (until == null) {
    settings.remove(key);
  } else {
    settings.setString(
      key,
      jsonEncode({'until': until.millisecondsSinceEpoch}),
    );
  }
}

/// Snoozes each of [chatIds] until [until].
///
/// Also mutes each for the same span, unless it is already muted for longer:
/// a chat muted for a week and snoozed for an hour stays muted for the week.
void snoozeChatsIn(
  ProviderContainer container,
  Iterable<String> chatIds,
  DateTime until,
) => _snooze(container.read, chatIds, until);

/// [snoozeChats] from a widget.
void snoozeChatsFrom(WidgetRef ref, Iterable<String> chatIds, DateTime until) =>
    _snooze(ref.read, chatIds, until);

/// Ends the snooze on each of [chatIds] now, and the mute that came with it.
void unsnoozeChatsFrom(WidgetRef ref, Iterable<String> chatIds) =>
    _unsnooze(ref.read, chatIds);

/// [unsnoozeChatsFrom] for a caller that may outlive its widget — a snack
/// bar's Undo, pressed after the sheet's row has gone.
void unsnoozeChatsIn(ProviderContainer container, Iterable<String> chatIds) =>
    _unsnooze(container.read, chatIds);

/// Drops the "Back from snooze" mark from [chatId].
void clearReturnedSnooze(Ref ref, String chatId) {
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return;
  final until = readSnoozes(settings)[chatId];
  if (until == null || clock.now().isBefore(until)) return;
  settings.remove(WeftSettings.snoozePrefix + chatId);
  ref.read(settingsRevisionProvider.notifier).bump();
}

typedef _Read = T Function<T>(ProviderListenable<T> provider);

void _snooze(_Read read, Iterable<String> chatIds, DateTime until) {
  final settings = read(storesProvider).settings;
  // To the millisecond, as the row stores it, so Unsnooze can tell the mute
  // this set from one set by hand.
  final end = DateTime.fromMillisecondsSinceEpoch(
    until.millisecondsSinceEpoch,
    isUtc: true,
  );
  final policy = read(notificationPolicyProvider.notifier);
  for (final id in chatIds.toList()) {
    writeSnooze(settings, id, end);
    final override = read(notificationPolicyProvider).overrideFor(id);
    final mutedUntil = override.mutedUntil;
    final mutedLonger =
        override.muted || (mutedUntil != null && !mutedUntil.isBefore(end));
    if (!mutedLonger) policy.muteChat(id, until: end);
  }
  read(settingsRevisionProvider.notifier).bump();
}

void _unsnooze(_Read read, Iterable<String> chatIds) {
  final settings = read(storesProvider).settings;
  final snoozes = readSnoozes(settings);
  final policy = read(notificationPolicyProvider.notifier);
  for (final id in chatIds.toList()) {
    final until = snoozes[id];
    settings.remove(WeftSettings.snoozePrefix + id);
    if (until == null) continue;
    // Only the mute the snooze set: one the user chose separately, longer or
    // open-ended, is theirs to lift.
    final override = read(notificationPolicyProvider).overrideFor(id);
    if (!override.muted &&
        override.mutedUntil?.millisecondsSinceEpoch ==
            until.millisecondsSinceEpoch) {
      policy.unmuteChat(id);
    }
  }
  read(settingsRevisionProvider.notifier).bump();
}

/// "Snoozed until 18:00", or "Snoozed until Mon, 21 Dec 08:00" when [until] is
/// not today, in the reader's clock and date format.
String snoozedUntilLabel(AppL10n l10n, DateTime until, {DateTime? now}) {
  final today = (now ?? clock.now()).toLocal();
  final end = until.toLocal();
  final sameDay =
      end.year == today.year &&
      end.month == today.month &&
      end.day == today.day;
  return sameDay
      ? l10n.snoozedUntilTime(clockFormat().format(end))
      : l10n.snoozedUntilDate(DateFormat.MMMEd().addClock().format(end));
}

/// The preset times the snooze sheet offers.
enum SnoozePreset { oneHour, thisEvening, tomorrowMorning, nextWeek }

/// The hour "this evening" means.
const int kSnoozeEveningHour = 18;

/// The hour "tomorrow morning" and "next week" mean.
const int kSnoozeMorningHour = 8;

/// When each preset ends if chosen at [now] (local time), in sheet order.
///
/// "This evening" is left out once the evening is less than an hour away —
/// then it is no different from "In 1 hour" — and "Next week" is the coming
/// Monday morning, a full week ahead when today is Monday.
List<(SnoozePreset, DateTime)> snoozePresets(DateTime now) {
  final local = now.toLocal();
  final evening = DateTime(
    local.year,
    local.month,
    local.day,
    kSnoozeEveningHour,
  );
  final tomorrow = DateTime(
    local.year,
    local.month,
    local.day + 1,
    kSnoozeMorningHour,
  );
  final daysToMonday = (DateTime.monday - local.weekday) % 7;
  final monday = DateTime(
    local.year,
    local.month,
    local.day + (daysToMonday == 0 ? 7 : daysToMonday),
    kSnoozeMorningHour,
  );
  return [
    (SnoozePreset.oneHour, local.add(const Duration(hours: 1))),
    if (evening.difference(local) > const Duration(hours: 1))
      (SnoozePreset.thisEvening, evening),
    (SnoozePreset.tomorrowMorning, tomorrow),
    (SnoozePreset.nextWeek, monday),
  ];
}
