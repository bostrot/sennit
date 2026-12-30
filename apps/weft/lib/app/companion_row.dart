import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import 'companion_providers.dart';
import 'intents.dart';
import 'labels.dart';
import 'providers.dart';
import 'snooze.dart';
import 'stores.dart';

/// Where the AI's chat stands in the chat list: the user's two choices, and
/// what the filters make of them. Nothing here touches the conversation.

/// Whether the user hid it from the list.
final companionHiddenProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  return storesOrNull(ref)?.settings.getBool(WeftSettings.inboxAiChatHidden) ??
      false;
});

/// Whether it is kept above the other chats, as it is until the user says
/// otherwise.
final companionKeptOnTopProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  return !(storesOrNull(
        ref,
      )?.settings.getBool(WeftSettings.inboxAiChatNotOnTop) ??
      false);
});

/// Whether the list has it at all, under whichever filter.
final companionListedProvider = Provider<bool>(
  (ref) =>
      ref.watch(companionOnProvider) && !ref.watch(companionHiddenProvider),
);

/// Whether the list shows it now. It is on no network, has no label, is never
/// archived or snoozed, and is neither a group nor a person.
final companionShownProvider = Provider<bool>((ref) {
  if (!ref.watch(companionListedProvider)) return false;
  // It cannot be selected: nothing in the bar works on it.
  ref.watch(chatSelectionProvider);
  if (ref.read(chatSelectionProvider.notifier).isActive) return false;
  if (ref.watch(networkFilterProvider).isNotEmpty ||
      ref.watch(labelFilterProvider) != null ||
      ref.watch(showArchivedProvider) ||
      ref.watch(showSnoozedProvider)) {
    return false;
  }
  return switch (ref.watch(inboxQuickFilterProvider)) {
    null => true,
    InboxQuickFilter.unread => ref.watch(
      companionStateProvider.select((s) => s.unreadCount > 0),
    ),
    InboxQuickFilter.drafts => ref.watch(
      companionStateProvider.select((s) => s.draft.trim().isNotEmpty),
    ),
    InboxQuickFilter.groups ||
    InboxQuickFilter.people ||
    InboxQuickFilter.needsReply => false,
  };
});

/// Where among [visibleChatsProvider] its row goes: before the chat at this
/// index. Null while it is not among them, because it is on top or not shown.
///
/// Below the pinned chats, by its last message, like any chat.
final companionSlotProvider = Provider<int?>((ref) {
  if (!ref.watch(companionShownProvider) ||
      ref.watch(companionKeptOnTopProvider)) {
    return null;
  }
  final chats = ref.watch(visibleChatsProvider);
  if (chats.isEmpty) return null;
  final at = ref.watch(
    companionStateProvider.select((s) => s.conversation.lastOrNull?.at),
  );
  if (at == null) return chats.length;
  final returned = ref.watch(snoozeViewProvider).returned;
  final slot = chats.indexWhere((chat) {
    if (chat.pinned) return false;
    final other = snoozeSortTime(chat, returned[chat.id]);
    return other == null || other.isBefore(at);
  });
  return slot < 0 ? chats.length : slot;
});

/// Whether it stands above the chats: kept there, or the only one shown.
final companionAtTopProvider = Provider<bool>(
  (ref) =>
      ref.watch(companionShownProvider) &&
      (ref.watch(companionKeptOnTopProvider) ||
          ref.watch(visibleChatsProvider.select((chats) => chats.isEmpty))),
);

/// Its unread messages as far as the list's totals go: none while hidden.
final companionUnreadProvider = Provider<int>(
  (ref) => ref.watch(companionListedProvider)
      ? ref.watch(companionStateProvider.select((s) => s.unreadCount))
      : 0,
);

/// Stores one of the two choices. Takes the container and not a widget's ref:
/// "Undo" is pressed after the row is gone.
void setCompanionHidden(ProviderContainer container, {required bool hidden}) =>
    _write(container, WeftSettings.inboxAiChatHidden, hidden);

void setCompanionKeptOnTop(ProviderContainer container, {required bool kept}) =>
    _write(container, WeftSettings.inboxAiChatNotOnTop, !kept);

void _write(ProviderContainer container, String key, bool value) {
  container.read(storesProvider).settings.setBool(key, value: value);
  container.read(settingsRevisionProvider.notifier).bump();
}

/// Opens its chat from a feature that does not import it.
final companionOpenerProvider = Provider<VoidCallback>((ref) {
  final intents = ref.watch(weftIntentsProvider);
  return () => intents.onLink?.call(const OpenCompanionLink());
});
