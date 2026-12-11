import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import '../../app/chat_mute.dart';
import '../../app/localisation.dart';
import '../../app/notification_providers.dart';
import '../../app/providers.dart';
import 'chat_list_page.dart';

/// Every chat silenced right now, whichever way it was muted, sorted by title.
///
/// A mute lives in the policy (Sennit's own, which can expire) or in a
/// homeserver push rule (set from the chat screen); a chat muted both ways is
/// listed once.
({List<String> ids, Map<String, String> titles, Set<String> onServer})
mutedChats(NotificationPolicy policy, List<Chat> chats, DateTime now) {
  final titles = {for (final chat in chats) chat.id: chat.title};
  final onServer = {
    for (final chat in chats)
      if (chat.muted) chat.id,
  };
  final ids = <String>{
    ...policy.chats.entries
        .where((e) => e.value.isMutedAt(now))
        .map((e) => e.key),
    ...onServer,
  }.toList()..sort((a, b) => (titles[a] ?? a).compareTo(titles[b] ?? b));
  return (ids: ids, titles: titles, onServer: onServer);
}

/// The row in notification settings that leads to [MutedChatsScreen].
class MutedChatsRow extends ConsumerWidget {
  const MutedChatsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(notificationPolicyProvider);
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    return ChatListRow(
      title: context.l10n.notificationsMutedChatsTitle,
      count: mutedChats(policy, chats, clock.now()).ids.length,
      icon: Icons.notifications_off_outlined,
      page: (_) => const MutedChatsScreen(),
    );
  }
}

/// Every muted chat, each with an Unmute that lifts every mute on it.
class MutedChatsScreen extends ConsumerWidget {
  const MutedChatsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(notificationPolicyProvider);
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final now = clock.now();
    final (:ids, :titles, :onServer) = mutedChats(policy, chats, now);

    return ChatListPage(
      title: context.l10n.notificationsMutedChatsTitle,
      explanation: context.l10n.notificationsMutedChatsSubtitle,
      empty: context.l10n.notificationsNothingMuted,
      ids: ids,
      titles: titles,
      row: (context, id) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.notifications_off_outlined),
        // A chat the inbox has not resolved — archived, or not yet synced —
        // shows its id rather than vanishing from a list of things that are
        // silencing it.
        title: Text(titles[id] ?? id),
        subtitle: Text(
          _muteDetail(
            context.l10n,
            policy.overrideFor(id),
            onServer: onServer.contains(id),
            now: now,
          ),
        ),
        trailing: TextButton(
          onPressed: () => unawaited(
            unmuteChatEverywhere(ref, id, onServer: onServer.contains(id)),
          ),
          child: Text(context.l10n.commonUnmute),
        ),
      ),
    );
  }
}

/// Why one chat is silent, said once however many mutes are on it.
String _muteDetail(
  AppL10n l10n,
  ChatNotificationOverride override, {
  required bool onServer,
  required DateTime now,
}) {
  final parts = <String>[];
  if (override.muted) {
    parts.add(l10n.notificationsMutedInApp);
  } else if (override.mutedUntil case final until?) {
    parts.add(
      l10n.notificationsMutedFor(_remaining(l10n, until.difference(now))),
    );
  }
  if (onServer) parts.add(l10n.notificationsMutedOnServer);
  return parts.isEmpty ? l10n.notificationsMuted : parts.join(' · ');
}

/// Rounded up, never down: "for another 0 minutes" on a mute that is still in
/// force reads as a bug in the mute.
String _remaining(AppL10n l10n, Duration left) {
  if (left.inHours >= 1) return l10n.notificationsRemainingHours(left.inHours);
  final minutes = left.inMinutes + (left.inSeconds % 60 == 0 ? 0 : 1);
  return l10n.notificationsRemainingMinutes(minutes < 1 ? 1 : minutes);
}
