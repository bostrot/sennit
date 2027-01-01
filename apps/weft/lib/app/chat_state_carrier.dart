import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../services/todo/todo_store.dart';
import 'draft_providers.dart';
import 'labels.dart';
import 'native_calendar_providers.dart' show saveCalendarPin;
import 'notification_providers.dart';
import 'providers.dart';
import 'reply_reminder_providers.dart';
import 'retention_providers.dart';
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
/// A chat that Sennit took out of a contact again, because nothing but a name
/// had put it there, gets nothing: what the contact has is not for somebody
/// who only goes by that name (see [takenOutProvider]).
class ChatStateCarrier {
  ChatStateCarrier(this._ref);

  final Ref _ref;

  /// The room the user is separating by hand right now: what is unsent stays
  /// with the others.
  String? leaving;

  /// Counts the times a merge was undone and what each chat had was put back,
  /// for the composer that shows one of them.
  final ValueNotifier<int> restored = ValueNotifier(0);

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
    final before = _merged;
    final beforeOfRoom = _chatOfRoom;
    _merged = merged;
    _chatOfRoom = chatOfRoom;
    if (before == null || _sameChats(before, merged)) return;
    if (storesOrNull(_ref) == null) return;

    // Everything is read before anything is written: a chat can both lose a
    // network and gain one in a single step.
    final writes = <String, ChatState>{};
    final gone = <String>{};
    final takenOut = _ref.read(takenOutProvider);
    for (final MapEntry(key: id, value: rooms) in merged.entries) {
      final from = {
        if (before.containsKey(id)) id,
        for (final room in rooms) ?beforeOfRoom[room],
      };
      if (from.isEmpty || (from.length == 1 && from.single == id)) continue;
      if (!before.containsKey(id) && rooms.every(takenOut.contains)) continue;
      final state = ChatState.combine([
        for (final old in from) read(old),
        // Combined on another device, and here before the merge was.
        if (!from.contains(id)) read(id),
      ]);
      writes[id] = state;
      for (final room in rooms) {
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
    for (final MapEntry(key: id, value: rooms) in before.entries) {
      final state = read(id);
      final apart = [
        for (final room in rooms)
          if (chatOfRoom[room] case final now?
              when now != id &&
                  !merged.containsKey(now) &&
                  !takenOut.contains(room))
            now,
      ];
      if (apart.isEmpty) continue;
      for (final chat in apart) {
        writes[chat] = state._shared(
          state.retention.isActive
              ? state.retention
              : _ref.read(retentionPoliciesProvider).forChat(chat),
        );
      }
      if (merged.containsKey(id)) continue;
      // The unsent text goes to one of them, not to both. It may be there
      // already: whoever took a chat out moved it on with the contact.
      final heir =
          apart.where((chat) => chat != leaving).firstOrNull ?? apart.first;
      writes[heir] = writes[heir]!._with(state.draft ?? read(heir).draft);
      gone.add(id);
    }
    writes.forEach(write);
    for (final id in gone.difference(writes.keys.toSet())) {
      write(id, const ChatState());
    }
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
  ref.onDispose(carrier.restored.dispose);
  ref.listen(chatsProvider, (_, _) => carrier.follow(), fireImmediately: true);
  return carrier;
});
