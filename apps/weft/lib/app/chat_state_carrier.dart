import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../data/name_merges.dart';
import '../services/contacts/separated_chats.dart';
import '../services/todo/todo_store.dart';
import 'before_merge.dart';
import 'draft_providers.dart';
import 'drafts_apart.dart';
import 'labels.dart';
import 'native_calendar_providers.dart' show saveCalendarPin;
import 'notification_providers.dart';
import 'providers.dart';
import 'reply_reminder_providers.dart';
import 'retention_providers.dart';
import 'separated_cleanup.dart' show takeBackKept;
import 'snooze.dart';
import 'stores.dart';
import 'taken_out.dart';

/// Everything Sennit itself keeps about one conversation, by its chat id.
///
/// What Matrix keeps — a push rule, a pin, the archive tag, read receipts —
/// belongs to the rooms and needs no carrying: a merged chat reads it off
/// every room it has, and each room still has its own after a separation.
@immutable
class ChatState {
  const ChatState({
    this.draft,
    this.labels = const {},
    this.notifications = const ChatNotificationOverride(),
    this.snoozedUntil,
    this.reminderExcluded = false,
    this.todoExcluded = false,
    this.calendarPin,
    this.retention = RetentionPolicy.off,
  });

  final String? draft;
  final Set<String> labels;
  final ChatNotificationOverride notifications;
  final DateTime? snoozedUntil;
  final bool reminderExcluded;
  final bool todoExcluded;
  final String? calendarPin;
  final RetentionPolicy retention;

  /// What the conversation made of [parts] keeps, the first one leading.
  ///
  /// Nothing the user chose is dropped where keeping it does no harm: every
  /// draft, every label, a mute, and being left out of the assistant. Two are
  /// kept only when every part has them. Snoozed, because it would hide a chat
  /// that is in use. And deleting itself, because it would delete the history
  /// of a chat nobody asked that of, for good.
  static ChatState combine(List<ChatState> parts) {
    if (parts.length == 1) return parts.single;
    T? first<T extends Object>(T? Function(ChatState) read) =>
        parts.map(read).nonNulls.firstOrNull;

    final drafts = <String>{
      for (final part in parts)
        if (part.draft?.trim() case final text? when text.isNotEmpty) text,
    };
    final snoozes = [for (final p in parts) ?p.snoozedUntil];
    final snoozed = snoozes.length == parts.length
        ? snoozes.reduce((a, b) => a.isAfter(b) ? a : b)
        : null;
    final mutes = [
      for (final part in parts)
        // Not the mute that came with a snooze that ends here.
        if (part.notifications.mutedUntil case final until?
            when snoozed != null || until != part.snoozedUntil)
          until,
    ];
    final retention = parts.first.retention;
    return ChatState(
      draft: drafts.isEmpty ? null : drafts.join('\n'),
      labels: {for (final part in parts) ...part.labels},
      notifications: ChatNotificationOverride(
        muted: parts.any((p) => p.notifications.muted),
        mutedUntil: mutes.isEmpty
            ? null
            : mutes.reduce((a, b) => a.isAfter(b) ? a : b),
        mentionsOnly: first((p) => p.notifications.mentionsOnly),
        bypassQuietHours: parts.any((p) => p.notifications.bypassQuietHours),
        silent: parts.any((p) => p.notifications.silent),
        sound: first((p) => p.notifications.sound),
      ),
      snoozedUntil: snoozed,
      reminderExcluded: parts.any((p) => p.reminderExcluded),
      todoExcluded: parts.any((p) => p.todoExcluded),
      calendarPin: first((p) => p.calendarPin),
      retention: parts.every((p) => p.retention == retention)
          ? retention
          : RetentionPolicy.off,
    );
  }

  /// This state for one of several chats: without the unsent text, and with a
  /// self-deletion of its own.
  ChatState _shared(RetentionPolicy retention) => ChatState(
    labels: labels,
    notifications: notifications,
    snoozedUntil: snoozedUntil,
    reminderExcluded: reminderExcluded,
    todoExcluded: todoExcluded,
    calendarPin: calendarPin,
    retention: retention,
  );

  /// This state with [draft] as its unsent text.
  ChatState withDraft(String? draft) => _with(draft);

  ChatState _with(String? draft) => ChatState(
    draft: draft,
    labels: labels,
    notifications: notifications,
    snoozedUntil: snoozedUntil,
    reminderExcluded: reminderExcluded,
    todoExcluded: todoExcluded,
    calendarPin: calendarPin,
    retention: retention,
  );

  @override
  bool operator ==(Object other) =>
      other is ChatState &&
      other.draft == draft &&
      setEquals(other.labels, labels) &&
      other.notifications == notifications &&
      other.snoozedUntil == snoozedUntil &&
      other.reminderExcluded == reminderExcluded &&
      other.todoExcluded == todoExcluded &&
      other.calendarPin == calendarPin &&
      other.retention == retention;

  @override
  int get hashCode => Object.hash(
    draft,
    Object.hashAllUnordered(labels),
    notifications,
    snoozedUntil,
    reminderExcluded,
    todoExcluded,
    calendarPin,
    retention,
  );
}

/// Takes what Sennit keeps about a conversation along when it is merged or
/// separated.
///
/// All of it is filed under the chat id, and merging gives a chat another one:
/// a draft, a label, a timed mute or a self-deletion set before was still in
/// the database afterwards, under a name nothing asked for any more. This
/// follows the inbox rather than the merge button, so a merge from another
/// device, from Sennit Web or an automatic one keeps everything too.
///
/// A merged chat's id differs from device to device, its rooms do not. So the
/// combined state is also written under the rooms, where another device that
/// makes the same merge finds it.
///
/// Coming apart, all of it stays with the contact. Whoever was taken out gets
/// nothing of it (see [takenOutProvider]), and as long as nobody has said who
/// that is, neither side does.
class ChatStateCarrier {
  ChatStateCarrier(this._ref);

  final Ref _ref;

  /// Counts the times what each chat had was put back, for the composer that
  /// shows one of them.
  final ValueNotifier<int> restored = ValueNotifier(0);

  /// Counts the times everything typed has to be stored: what comes next
  /// reads it.
  final ValueNotifier<int> saving = ValueNotifier(0);
  void saveTyped() => saving.value++;

  /// The merged chats of the inbox this last looked at, and its chat for each
  /// room.
  Map<String, List<String>>? _merged;
  Map<String, String> _chatOfRoom = const {};
  List<Chat>? _seen;

  /// Looks at the inbox as it is now and moves what has to move. Cheap and
  /// harmless to call again.
  void follow() {
    final chats = _ref.read(chatsProvider).value;
    if (chats == null || identical(chats, _seen)) return;
    _seen = chats;
    final merged = <String, List<String>>{};
    final chatOfRoom = <String, String>{};
    for (final chat in chats) {
      if (chat.isMerged) merged[chat.id] = chat.roomIds;
      for (final room in chat.roomIds) {
        chatOfRoom[room] = chat.id;
      }
    }
    final before = _merged ?? merged;
    final beforeOfRoom = _merged == null ? chatOfRoom : _chatOfRoom;
    _merged = merged;
    _chatOfRoom = chatOfRoom;
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return;
    final separated = SeparatedChats(settings);
    final waiting = separated.waiting;
    if (waiting.isEmpty && _sameChats(before, merged)) return;

    // Everything is read before anything is written: a chat can both lose a
    // network and gain one in a single step.
    final writes = <String, ChatState>{};
    final gone = <String>{};
    final takenOut = _ref.read(takenOutProvider);

    /// The chats a merged one goes on as: what it has is theirs. Null while
    /// nobody has said who of them left.
    Set<String>? goesOnAs(String id, List<String> rooms) {
      final parts = {for (final room in rooms) ?chatOfRoom[room]};
      // The chats are still on their way, right after the start.
      if (parts.isEmpty) return waiting.containsKey(id) ? null : parts;
      Set<String>? said() {
        final repository = _ref.read(chatRepositoryProvider);
        if (repository is! SeparationAnswerer) return null;
        final chat = repository.chatForRoom(id);
        return chat != null && parts.contains(chat.id) ? {chat.id} : null;
      }

      if (parts.length == 1) {
        if (rooms.every(chatOfRoom.containsKey)) return parts;
        // One is not here any more. Whoever is left may be the one who was
        // taken out.
        if (said() case final chat?) return chat;
        final open = {for (final pair in separated.open.values) ...pair};
        return waiting.containsKey(id) ||
                rooms.any(
                  (room) =>
                      chatOfRoom.containsKey(room) &&
                      (takenOut.contains(room) || open.contains(room)),
                )
            ? null
            : parts;
      }
      bool all(String part, bool Function(String room) test) =>
          rooms.where((room) => chatOfRoom[room] == part).every(test);
      final left = {
        for (final part in parts)
          if (!all(part, takenOut.contains)) part,
      };
      return left.length == 1 ||
              left.isNotEmpty &&
                  left.every((part) => all(part, takenOut.isUnsure))
          ? left
          // Said on an earlier run.
          : said();
    }

    for (final MapEntry(key: id, value: rooms) in merged.entries) {
      final from = {
        if (before.containsKey(id)) id,
        for (final room in rooms)
          if (beforeOfRoom[room] case final old?
              when old == id ||
                  !before.containsKey(old) ||
                  (goesOnAs(old, before[old]!)?.contains(id) ?? false))
            old,
      };
      if (from.isEmpty || (from.length == 1 && from.single == id)) continue;
      final state = ChatState.combine([
        for (final old in from) read(old),
        // Combined on another device, and here before the merge was.
        if (!from.contains(id)) read(id),
      ]);
      writes[id] = state;
      // Together again: who was taken out once is not any more.
      takenOut.remove(rooms);
      for (final room in rooms) {
        if (from.contains(room)) {
          final own = read(room);
          _typedBefore[room] = own.draft;
          if (BeforeMerge.of(settings, room) == null) {
            final kept = _own(own, settings, room);
            // An older Sennit writes what both have under both, and that can
            // be here before its verdict: then nobody knows whose it was.
            final shared = from
                .where((other) => other != room)
                .any(
                  (other) =>
                      kept.sharesWith(_own(read(other), settings, other)),
                );
            if (!shared) BeforeMerge.keep(settings, room, kept);
          }
        }
        // A self-deletion moves with the chat. One that was not taken over
        // stays filed under its room, to be there again after a separation.
        writes[room] = state._shared(
          state.retention.isActive
              ? RetentionPolicy.off
              : _ref.read(retentionPoliciesProvider).forChat(room),
        );
      }
      gone.addAll(from.where((old) => old != id && !rooms.contains(old)));
    }

    final open = <String, List<String>>{};
    var settled = false;
    for (final MapEntry(key: id, value: rooms) in {
      ...waiting,
      ...before,
    }.entries) {
      if (merged.containsKey(id)) continue;
      final next = goesOnAs(id, rooms);
      if (next == null) {
        // Copying now could hand a contact's labels, or the way through the
        // quiet hours, to a stranger. All of it stays where it is until the
        // word about who left has come.
        open[id] = rooms;
        continue;
      }
      if (next.isEmpty) continue;
      final late = waiting.containsKey(id);
      settled |= late;
      final state = read(id);
      for (final chat in next) {
        if (merged.containsKey(chat)) {
          // That was seen to above, unless it was not known then.
          if (late) writes[chat] = ChatState.combine([read(chat), state]);
          continue;
        }
        final own = read(chat);
        writes[chat] = (late ? ChatState.combine([own, state]) : state)._shared(
          state.retention.isActive ? state.retention : own.retention,
        );
        BeforeMerge.keep(settings, chat, null);
        _typedBefore.remove(chat);
      }
      gone.add(id);
      // The unsent text goes to one of them. It may be there already: whoever
      // took a chat out moved it on with the contact.
      final heir = next.first;
      if (merged.containsKey(heir)) continue;
      final own = read(heir).draft;
      writes[heir] = writes[heir]!._with(
        late
            ? ChatState.combine([ChatState(draft: own), state]).draft
            : state.draft ?? own,
      );
    }
    if (open.isNotEmpty || waiting.isNotEmpty) separated.waiting = open;
    writes.forEach(write);
    for (final id in gone.difference(writes.keys.toSet())) {
      write(id, const ChatState());
    }
    if (settled) restored.value++;
    if (!setEquals(open.keys.toSet(), waiting.keys.toSet())) _tell();
  }

  /// Has whatever shows the waiting ones look again, after this update.
  void _tell() => scheduleMicrotask(() {
    if (_ref.mounted) _ref.read(settingsRevisionProvider.notifier).bump();
  });

  /// Whether something waits under [id], which a merged chat had that came
  /// apart.
  bool waitsUnder(String id) => switch (storesOrNull(_ref)?.settings) {
    final settings? => SeparatedChats(settings).waiting.containsKey(id),
    null => false,
  };

  /// The unsent text that waits under [mergedId] is for nobody. The labels, the
  /// sound and the rest go on waiting: the user was not asked about them.
  void dropWaitingText(String mergedId) {
    write(mergedId, read(mergedId).withDraft(null));
    _tell();
  }

  /// None of those who were in [mergedId] gets the labels, the sound and the
  /// rest that waits under it: each keeps only what it has of its own.
  void dropWaiting(String mergedId) {
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return;
    final separated = SeparatedChats(settings);
    final rooms = separated.waiting[mergedId];
    if (rooms == null) return;
    for (final room in rooms) {
      takeBackKept(settings, (
        rooms: {room},
        contactRooms: {...rooms}..remove(room),
        contactNetworks: const {},
        mergedId: mergedId,
        onlyChat: null,
      ));
    }
    for (final room in rooms) {
      BeforeMerge.keep(settings, room, null);
    }
    _ref.read(settingsRevisionProvider.notifier).bump();
    write(mergedId, const ChatState());
    separated.waiting = separated.waiting..remove(mergedId);
    _tell();
  }

  static BeforeMerge _own(
    ChatState state,
    SettingsStore settings,
    String room,
  ) => BeforeMerge(
    labels: state.labels,
    notifications: state.notifications,
    calendarPin: state.calendarPin,
    snoozedUntil: state.snoozedUntil,
    reminderExcluded: state.reminderExcluded,
    todoExcluded: state.todoExcluded,
    retention: state.retention,
    names: BeforeMerge.namesOf(settings, room),
  );

  /// What each chat that is merged now had unsent before, by room.
  final Map<String, String?> _typedBefore = {};

  /// See [BeforeMerge], for the chats with [rooms].
  Map<String, BeforeMerge?> ownBefore(Iterable<String> rooms) {
    final settings = storesOrNull(_ref)?.settings;
    return {
      if (settings != null)
        for (final room in rooms) room: BeforeMerge.of(settings, room),
    };
  }

  /// What [room], a chat on its own, has now. For a merge made here: then it
  /// is certainly its own.
  BeforeMerge? ownNow(String room) {
    final settings = storesOrNull(_ref)?.settings;
    return settings == null ? null : _own(read(room), settings, room);
  }

  void keepOwnBefore(Map<String, BeforeMerge?> own) {
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return;
    own.forEach((room, before) => BeforeMerge.keep(settings, room, before));
  }

  /// Gives [room] back what it had of its own before it became part of
  /// [mergedId], which it is about to leave. What was set for the merged chat
  /// stays there, and so do its sound, its calendar and its way through the
  /// quiet hours.
  void giveBack(String room, String mergedId) {
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return;
    final contact = read(mergedId);
    final now = read(room);
    final own =
        BeforeMerge.of(settings, room) ??
        // Not known: nothing that could be the contact's, and nothing that
        // lets them in.
        BeforeMerge(
          notifications: ChatNotificationOverride(
            muted: now.notifications.muted,
            mutedUntil: now.notifications.mutedUntil,
            mentionsOnly: now.notifications.mentionsOnly,
            silent: now.notifications.silent,
          ),
          snoozedUntil: now.snoozedUntil,
          reminderExcluded: now.reminderExcluded,
          todoExcluded: now.todoExcluded,
          retention: now.retention,
        );
    BeforeMerge.keep(settings, room, own);

    // The lines typed for them before the merge go along, the rest stays.
    final drafts = DraftsApart(contact.draft ?? '', [_typedBefore[room]]);
    if (drafts.found(0) case final typed when typed.isNotEmpty) {
      write(mergedId, contact._with(drafts.rest.isEmpty ? null : drafts.rest));
      write(room, now._with(typed));
    }
    write(
      room,
      ChatState(
        draft: read(room).draft,
        labels: own.labels,
        notifications: own.notifications,
        snoozedUntil: own.snoozedUntil,
        reminderExcluded: own.reminderExcluded,
        todoExcluded: own.todoExcluded,
        calendarPin: own.calendarPin,
        retention: own.retention,
      ),
    );
  }

  static bool _sameChats(
    Map<String, List<String>> a,
    Map<String, List<String>> b,
  ) =>
      a.length == b.length &&
      a.entries.every((e) {
        final other = b[e.key];
        // The order moves with every message.
        return other != null &&
            other.length == e.value.length &&
            other.toSet().containsAll(e.value);
      });

  ChatState read(String chatId) {
    if (storesOrNull(_ref) == null) return const ChatState();
    final settings = _ref.read(storesProvider).settings;
    final pins = settings.getJson(WeftSettings.calendarChatPins);
    return ChatState(
      draft: _ref.read(draftsProvider.notifier).draftFor([chatId]),
      labels: _ref.read(chatLabelsProvider)[chatId] ?? const {},
      notifications: _ref.read(notificationPolicyProvider).overrideFor(chatId),
      snoozedUntil: readSnoozes(settings)[chatId],
      reminderExcluded: _ref
          .read(replyReminderSettingsProvider)
          .isExcluded(chatId),
      todoExcluded: TodoStore.readExcluded(settings).contains(chatId),
      calendarPin: switch (pins?[chatId]) {
        final String id => id,
        _ => null,
      },
      retention: _ref.read(retentionPoliciesProvider).forChat(chatId),
    );
  }

  /// Makes [state] what is kept about [chatId], writing only what differs.
  void write(String chatId, ChatState state) {
    if (storesOrNull(_ref) == null) return;
    final now = read(chatId);
    if (now == state) return;
    final settings = _ref.read(storesProvider).settings;
    if (now.draft != state.draft) {
      _ref.read(draftsProvider.notifier).keep(chatId, state.draft ?? '');
    }
    if (!setEquals(now.labels, state.labels)) {
      _ref.read(chatLabelsProvider.notifier).put(chatId, state.labels);
    }
    if (now.notifications != state.notifications) {
      _ref
          .read(notificationPolicyProvider.notifier)
          .update(
            _ref
                .read(notificationPolicyProvider)
                .withChatOverride(chatId, state.notifications),
          );
    }
    if (now.snoozedUntil != state.snoozedUntil) {
      writeSnooze(settings, chatId, state.snoozedUntil);
    }
    if (now.reminderExcluded != state.reminderExcluded) {
      _ref
          .read(replyReminderSettingsProvider.notifier)
          .setChatExcluded(chatId, excluded: state.reminderExcluded);
    }
    if (now.todoExcluded != state.todoExcluded) {
      TodoStore.setExcluded(settings, chatId, excluded: state.todoExcluded);
    }
    if (now.calendarPin != state.calendarPin) {
      saveCalendarPin(settings, chatId, state.calendarPin);
    }
    if (now.retention != state.retention) {
      _ref
          .read(retentionPoliciesProvider.notifier)
          .setFor(chatId, state.retention);
    }
    _ref.read(settingsRevisionProvider.notifier).bump();
  }
}

/// Follows the inbox for as long as somebody holds it, which the app does from
/// its start.
final chatStateCarrierProvider = Provider<ChatStateCarrier>((ref) {
  final carrier = ChatStateCarrier(ref);
  ref
    ..onDispose(carrier.restored.dispose)
    ..onDispose(carrier.saving.dispose);
  ref.listen(chatsProvider, (_, _) => carrier.follow(), fireImmediately: true);
  return carrier;
});
