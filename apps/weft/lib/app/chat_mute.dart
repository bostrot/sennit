import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_sms/weft_sms.dart';

import 'localisation.dart';
import 'notification_providers.dart';
import 'providers.dart';

/// Whether Sennit's own policy has [chatId] muted right now.
///
/// A mute lives in one of two places. `Chat.muted` is the homeserver's push
/// rule, written by the inbox menu and the profile; the policy holds the ones
/// Matrix cannot express — "Mute for 1 hour" from a notification, which has an
/// end. The inbox only read the first, so a chat muted from a notification
/// kept looking unmuted, and its menu offered "Mute" on a chat that was.
///
/// Rebuilds itself at the moment a timed mute lapses: nothing is written to the
/// policy then, so without the timer the row would stay marked muted until
/// something else happened to change.
final policyMutedProvider = Provider.autoDispose.family<bool, String>((
  ref,
  chatId,
) {
  final override = ref.watch(
    notificationPolicyProvider.select((p) => p.overrideFor(chatId)),
  );
  final now = clock.now();
  if (!override.isMutedAt(now)) return false;
  final until = override.mutedUntil;
  if (!override.muted && until != null) {
    final lapse = Timer(until.difference(now), ref.invalidateSelf);
    ref.onDispose(lapse.cancel);
  }
  return true;
});

/// When the timed mute on [chatId] ends, or null when it has none in force.
///
/// Only a mute with an end has one to tell: a chat muted until it is turned
/// back on — in Sennit's policy or by the homeserver's push rule — answers
/// null, and a caller showing "Muted until …" also checks `Chat.muted`, since
/// a push rule outlasts any timed mute laid over it. Rebuilds to null at the
/// moment the mute lapses, like [policyMutedProvider].
final timedMuteEndProvider = Provider.autoDispose.family<DateTime?, String>((
  ref,
  chatId,
) {
  final override = ref.watch(
    notificationPolicyProvider.select((p) => p.overrideFor(chatId)),
  );
  final until = override.mutedUntil;
  if (override.muted || until == null) return null;
  final now = clock.now();
  if (!override.isMutedAt(now)) return null;
  final lapse = Timer(until.difference(now), ref.invalidateSelf);
  ref.onDispose(lapse.cancel);
  return until.toLocal();
});

/// "Muted until 15:30", or "Muted until Mon, 21 Dec 15:30" when [until] is not
/// today, in the reader's clock and date format.
String mutedUntilLabel(AppL10n l10n, DateTime until, {DateTime? now}) {
  final today = (now ?? clock.now()).toLocal();
  final end = until.toLocal();
  final sameDay =
      end.year == today.year &&
      end.month == today.month &&
      end.day == today.day;
  return sameDay
      ? l10n.chatMutedUntilTime(clockFormat().format(end))
      : l10n.chatMutedUntilDate(DateFormat.MMMEd().addClock().format(end));
}

/// Whether [chat] is muted in either place, for a menu deciding which verb to
/// offer. A row that has to *stay* right watches [policyMutedProvider] instead.
bool isChatMuted(WidgetRef ref, Chat chat) =>
    chat.muted ||
    ref
        .read(notificationPolicyProvider)
        .overrideFor(chat.id)
        .isMutedAt(clock.now());

/// [ChatMuter.unmute], for a widget.
Future<void> unmuteChatEverywhere(
  WidgetRef ref,
  String chatId, {
  required bool onServer,
}) => ref.read(chatMuterProvider).unmute(chatId, onServer: onServer);

/// [ChatMuter.mute], for a widget.
Future<void> muteChatFor(
  WidgetRef ref,
  String chatId, {
  required Duration? duration,
}) => ref.read(chatMuterProvider).mute(chatId, duration: duration);

final chatMuterProvider = Provider<ChatMuter>(ChatMuter.new);

/// Mutes a chat and lifts the mute, in the place that can hold it.
class ChatMuter {
  const ChatMuter(this._ref);

  final Ref _ref;

  /// Lifts the mute on [chatId] wherever it is, not wherever it was easiest
  /// to find.
  ///
  /// A chat muted both ways — silenced from the menu and then again for an
  /// hour from a notification action — has to lose both, or "Unmute" is a
  /// button that visibly does nothing.
  ///
  /// False when the server kept its rule: the chat is still muted then.
  Future<bool> unmute(String chatId, {required bool onServer}) async {
    if (_ref
        .read(notificationPolicyProvider)
        .overrideFor(chatId)
        .isMutedAt(clock.now())) {
      _ref.read(notificationPolicyProvider.notifier).unmuteChat(chatId);
    }
    if (onServer) {
      try {
        await _ref.read(chatRepositoryProvider).setMuted(chatId, muted: false);
      } on Object catch (error) {
        debugPrint(
          'weft: a chat stays muted on the server (${error.runtimeType})',
        );
        return false;
      }
    }
    return true;
  }

  /// Mutes [chatId] for [duration], or until it is unmuted when that is null.
  ///
  /// The two land in different places, for the reason the notification's "Mute
  /// for 1 hour" already gives: a Matrix push rule cannot expire, so a timed
  /// mute is Sennit's own and stays on this device, while an open-ended one is
  /// the homeserver's push rule and silences the chat in every app on the
  /// account. A chat that is only texts has no room to put a rule on: its mute
  /// stays here.
  Future<void> mute(String chatId, {required Duration? duration}) async {
    if (duration == null) {
      final chats = _ref.read(chatsProvider).value ?? const <Chat>[];
      final chat = chats.where((c) => c.id == chatId).firstOrNull;
      final rooms = chat?.roomIds ?? [chatId];
      if (rooms.every(isSmsRoomId)) {
        _ref.read(notificationPolicyProvider.notifier).muteChat(chatId);
        return;
      }
      await _ref.read(chatRepositoryProvider).setMuted(chatId, muted: true);
      return;
    }
    _ref
        .read(notificationPolicyProvider.notifier)
        .muteChat(chatId, until: clock.now().add(duration));
  }
}
