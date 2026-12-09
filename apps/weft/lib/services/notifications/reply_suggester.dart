import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/ai_features.dart';
import '../../app/llm_settings.dart';
import '../ai/ai_prompts.dart';
import '../ai/battery_budget.dart';
import '../ai/conversation_context.dart';
import '../ai/image_reading.dart';
import '../ai/llm_budget.dart';
import '../ai/on_device/on_device_models.dart' show isOnDeviceLlm;
import '../ai/person_memory.dart' show AiMemory;
import '../ai/smart_replies.dart';
import '../ai/voice_transcripts.dart';

/// What [WeftNotificationService.suggestReplies] is set to.
typedef ReplySuggester =
    Future<List<String>> Function(
      NotificationContent content,
      List<WeftMessage> thread,
    );

/// The model the reply chips ask: the one set for them, or the AI model.
///
/// The model on the phone has no second model beside it: the chips use it
/// too.
String smartReplyModel(SettingsStore settings) {
  final endpoint = llmEndpointOf(settings);
  // Neither the phone's model nor Sennit AI has a second model beside it:
  // the chips use the one there is.
  if (isOnDeviceLlm(endpoint.baseUrl) || sennitAiSelected(settings)) {
    return endpoint.model;
  }
  final own = (settings.getString(WeftSettings.llmSuggestionModel) ?? '')
      .trim();
  return own.isNotEmpty ? own : endpoint.model;
}

/// The AI answer chips for message notifications, for every engine that
/// posts them: the UI's, the sync daemon's and the one a UnifiedPush poke
/// boots headless — the last being the only one on a phone without Google
/// services, and for a long time the one that asked for no chips at all.
///
/// Everything is read per message rather than captured, so flipping a setting
/// needs no restart; every failure path is an empty list, because a
/// notification is not the place for an error. [calendar] and [memory] are
/// what the UI engine adds from its providers; a headless engine has neither
/// and leaves them out, as it does [images], which reads the pictures in the
/// thread. [lowBattery] says when to skip them; by default
/// [batteryTooLowForExtras].
ReplySuggester notificationReplySuggester({
  required SettingsStore? Function() settings,
  required String? Function() apiKey,
  required bool Function() proUnlocked,
  required Set<String> Function() serviceChatIds,
  Future<String?> Function(List<String> transcript)? calendar,
  AiMemory? Function(NotificationContent content, List<WeftMessage> thread)?
  memory,
  ImageReader? Function()? images,
  VoiceTranscripts? Function()? voices,
  Future<bool> Function()? lowBattery,
  @visibleForTesting http.Client? client,
}) {
  final batteryLow = lowBattery ?? batteryTooLowForExtras;
  return (content, thread) async {
    // A bridge bot's login prompts are not a conversation to be witty in.
    if (serviceChatIds().contains(content.groupKey)) return const [];
    final SettingsStore? store;
    try {
      store = settings();
    } on Object {
      return const [];
    }
    if (store == null) return const [];
    if (!proUnlocked()) return const [];
    if (!aiFeatureOn(store, AiFeatureSwitch.replySuggestions)) {
      debugPrint('weft: smart replies: the setting is off');
      return const [];
    }
    // Android is the one platform that draws them: its reply action takes
    // them as choices, and no other platform's notification has a place for
    // them. Anywhere else the completion would be spent on nothing.
    if (defaultTargetPlatform != TargetPlatform.android) return const [];
    // Battery Saver, or nearly empty and not charging: the notification is
    // what matters, and a model run is the most expensive thing it could add.
    if (await batteryLow()) {
      debugPrint('weft: smart replies: skipped, the battery is low');
      return const [];
    }
    final baseUrl = llmEndpointOf(store).baseUrl;
    final model = smartReplyModel(store);
    if (baseUrl.trim().isEmpty || model.isEmpty) {
      debugPrint('weft: smart replies: no LLM endpoint is configured');
      return const [];
    }
    // Bounded by the service's own buffer — `kAiContextMessages` decides how
    // many messages leave the device — and then by the share of the model's
    // window the chips get, which keeps them fast. Projected by the same
    // function the auto-reply transcript goes through, so the two features
    // send the one endpoint the same shape of conversation.
    final budget = LlmBudget.resolve(
      baseUrl,
      llmModelSettingsOf(store, baseUrl: baseUrl, model: model),
    );
    final reader = images?.call();
    await reader?.readRecent(thread, wait: kImageReadWait);
    // A voice note is what most of these notifications are about: its words,
    // not "[voice message]", are what the chips answer.
    VoiceTranscripts? heard;
    try {
      heard = voices?.call();
    } on Object {
      heard = null;
    }
    final conversation = await heardMessages(heard, thread);
    final transcript = fitTranscript(
      transcriptLinesFor(conversation, seen: reader?.textOf),
      budget.forFeature(AiFeature.smartReplies).transcriptChars,
    );
    return suggestSmartReplies(
      baseUrl: baseUrl,
      model: model,
      apiKey: apiKey(),
      budget: budget,
      chatTitle: content.title,
      transcript: transcript,
      calendar: await calendar?.call(transcript),
      memory: memory?.call(content, conversation),
      client: client,
      promptTemplate: aiPromptOverride(store, AiPrompt.smartReplies),
    );
  };
}
