import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../services/ai/conversation_context.dart' show transcriptLinesFor;
import '../services/ai/voice_transcripts.dart';
import '../services/ai/image_reading.dart' show kImageReadWait;
import '../services/ai/reply_needed.dart';
import '../services/notifications/reply_reminders.dart';
import '../services/status/status_feed.dart' show isStatusBroadcastChat;
import 'auto_reply_providers.dart' show autoReplyEndpointProvider;
import 'image_reader_providers.dart';
import 'llm_settings.dart' show sennitAiOnFreeRequests;
import 'localisation.dart';
import 'notification_providers.dart';
import 'person_memory_providers.dart' show PersonMemorySettings;
import 'providers.dart';
import 'stores.dart';
import 'transcription_service.dart';

/// What the user chose about reply reminders, read from and written to
/// [WeftSettings.notifyReplyReminders].
///
/// Free in every edition: reminding someone to answer a message involves no
/// model and no integration, which is what ADR-004 sells.
class ReplyReminderSettingsNotifier extends Notifier<ReplyReminderSettings> {
  @override
  ReplyReminderSettings build() => ReplyReminderSettings.fromJson(
    storesOrNull(ref)?.settings.getJson(WeftSettings.notifyReplyReminders),
  );

  /// Replaces the settings, persists them, and replans at once — switching
  /// reminders off has to cancel the queued ones now, not at the next sync.
  void update(ReplyReminderSettings settings) {
    storesOrNull(
      ref,
    )?.settings.setJson(WeftSettings.notifyReplyReminders, settings.toJson());
    state = settings;
    unawaited(ref.read(replyReminderServiceProvider).replan());
  }

  /// Applies [change] to the settings as they are *now*, so two edits made
  /// before the screen rebuilds do not overwrite each other.
  void edit(ReplyReminderSettings Function(ReplyReminderSettings) change) =>
      update(change(state));

  void setChatExcluded(String chatId, {required bool excluded}) =>
      edit((s) => s.withChatExcluded(chatId, excluded: excluded));
}

final replyReminderSettingsProvider =
    NotifierProvider<ReplyReminderSettingsNotifier, ReplyReminderSettings>(
      ReplyReminderSettingsNotifier.new,
    );

/// Where reminders are queued. Overridden by a test with a fake.
final replyReminderPosterProvider = Provider<ReplyReminderPoster>(
  (ref) => LocalReplyReminderPoster(),
);

/// The AI client the reply check asks through; null for a fresh one per
/// request. A seam for tests, which answer for the model.
final replyReminderAiClientProvider = Provider<LlmClient?>((ref) => null);

/// Whether [chat] must never be sent to the model for a reply check. It is
/// then reminded about as if there were no model.
///
/// An end-to-end encrypted chat, unless the user let encrypted chats be sent
/// to learn from — the rule background memory learning goes by, so the two
/// background AI features agree about what may leave the device. The seam for
/// a chat hidden from AI by hand, too, once there is such a switch.
final replyReminderAiHiddenProvider = Provider<bool Function(Chat chat)>((ref) {
  return (chat) =>
      chat.lastMessage?.encrypted == true && !_encryptedChatsAllowed(ref);
});

bool _encryptedChatsAllowed(Ref ref) {
  try {
    return PersonMemorySettings.fromStore(
      ref.read(storesProvider).settings,
    ).encryptedChats;
  } on Object {
    return false;
  }
}

/// Asks the configured model whether [chat]'s waiting message needs an
/// answer: its last [kReplyCheckMessages] messages, the user's own among
/// them, through [checkReplyNeeded]. Null when it cannot tell.
Future<ReplyVerdict?> askReplyNeeded(Ref ref, Chat chat) async {
  final endpoint = ref.read(autoReplyEndpointProvider);
  if (endpoint == null) return null;
  final timeline = await ref.read(chatRepositoryProvider).timelineFor(chat.id);
  // The view is newest first, the transcript oldest first.
  final recent = timeline
      .view()
      .messages
      .take(kReplyCheckMessages * 2)
      .toList()
      .reversed
      .toList();
  // The last message may not be what is encrypted; nothing of such a chat
  // goes, as with learning.
  if (recent.any((m) => m.encrypted) && !_encryptedChatsAllowed(ref)) {
    return null;
  }
  // A photo waiting for an answer is asked about with what is in it: an
  // invitation needs one, a sunset may not.
  final images = ref.read(imageReaderProvider);
  await images.readRecent(recent, wait: kImageReadWait);
  // A voice note waiting for an answer is asked about with what was said.
  final heard = await heardMessages(
    ref.read(transcriptionServiceProvider),
    recent,
  );
  return checkReplyNeeded(
    baseUrl: endpoint.baseUrl,
    model: endpoint.model,
    apiKey: endpoint.apiKey,
    transcript: transcriptLinesFor(heard, seen: images.textOf),
    language: weftPlatformL10n().localeName.split('_').first,
    group: chat.isGroup,
    thinking: endpoint.budget.thinking,
    client: ref.read(replyReminderAiClientProvider),
    promptTemplate: endpoint.prompts[AiPrompt.replyCheck],
  );
}

/// Keeps the queued reminders in line with the inbox. `main` feeds it every
/// chat list; the settings above poke it when they change.
final replyReminderServiceProvider = Provider<ReplyReminderService>((ref) {
  return ReplyReminderService(
    poster: ref.watch(replyReminderPosterProvider),
    store: storesOrNull(ref)?.settings,
    settings: () => ref.read(replyReminderSettingsProvider),
    policy: () => ref
        .read(notificationPolicyProvider)
        .onClock(clock.now().timeZoneOffset),
    words: () {
      final l10n = weftPlatformL10n();
      return (
        title: l10n.replyReminderTitle,
        hiddenTitle: l10n.replyReminderTitleHidden,
        body: l10n.replyReminderBody,
        summaryTitle: l10n.replyReminderSummaryTitle,
        summaryBody: l10n.replyReminderSummaryBody,
        listSeparator: replyReminderListSeparator(l10n.localeName),
      );
    },
    ai: (
      // Never on Sennit AI's free requests: a check nobody sees would use
      // them up (see `kSennitAiFreeOff`).
      available: () {
        final settings = storesOrNull(ref)?.settings;
        return ref.read(autoReplyEndpointProvider) != null &&
            (settings == null || !sennitAiOnFreeRequests(settings));
      },
      ask: (chat) => askReplyNeeded(ref, chat),
      hidden: (chat) => ref.read(replyReminderAiHiddenProvider)(chat),
    ),
    isServiceChat: (chat) {
      if (isStatusBroadcastChat(chat)) return true;
      try {
        return ref
            .read(chatRepositoryProvider)
            .serviceChatIds
            .contains(chat.id);
      } on Object {
        return false;
      }
    },
  );
});

/// How the chats in a summary reply reminder are listed in [localeName]:
/// Chinese and Japanese list with an ideographic comma, Arabic with its own.
String replyReminderListSeparator(String localeName) =>
    switch (localeName.split(RegExp('[_-]')).first) {
      'zh' || 'ja' => '、',
      'ar' => '، ',
      _ => ', ',
    };
