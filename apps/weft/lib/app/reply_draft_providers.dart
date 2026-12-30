import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import '../data/remote_chat_repository.dart';
import '../services/ai/auto_reply_writer.dart'
    show AutoReplyDraft, AutoReplyOutcome;
import '../services/ai/conversation_context.dart';
import '../services/ai/reply_draft.dart';
import '../services/ai/reply_prompt.dart' show replyLanguage;
import '../services/ai/smart_replies.dart';
import '../services/billing/entitlements.dart';
import '../services/notifications/reply_suggester.dart' show smartReplyModel;
import 'ai_features.dart';
import 'auto_reply_providers.dart';
import 'billing_providers.dart';
import 'llm_settings.dart';
import 'person_memory_providers.dart';
import 'providers.dart';
import 'session_providers.dart' show kRemoteClient;
import 'stores.dart';

/// Where the composer's AI button stands.
enum AiComposerState {
  /// The user switched the button off.
  hidden,

  /// A build that charges, without Pro: the button is there, badged, and
  /// opens the Pro screen.
  locked,

  /// No model is set up: the button is there, dimmed, and says where to add
  /// one.
  noProvider,

  /// Ready to write.
  ready,
}

/// Whether the user wants the composer's AI button: what they set, or —
/// until they set anything — whether a model is set up, so someone who never
/// configured AI is not shown a button for it in every chat.
bool aiComposerButtonWanted(SettingsStore settings) => aiFeatureOn(
  settings,
  AiFeatureSwitch.replyDraft,
  AiAbilities.of(settings, remoteClient: kRemoteClient),
);

/// Whether a model is set up. In Sennit Web the model on the phone counts
/// too: the browser cannot run it, but the phone writes the drafts.
bool _modelSetUp(SettingsStore settings) =>
    AiAbilities.of(settings, remoteClient: kRemoteClient).chat;

/// The composer's AI button, read from the settings on every revision so
/// switching it, or setting up a model, shows at once.
final aiComposerStateProvider = Provider<AiComposerState>((ref) {
  ref.watch(settingsRevisionProvider);
  final SettingsStore settings;
  try {
    settings = ref.read(storesProvider).settings;
  } on Object {
    return AiComposerState.hidden;
  }
  if (!aiComposerButtonWanted(settings)) return AiComposerState.hidden;
  if (!proUnlocked(ref, ProFeature.aiReplies)) return AiComposerState.locked;
  if (kRemoteClient) {
    return _modelSetUp(settings)
        ? AiComposerState.ready
        : AiComposerState.noProvider;
  }
  return ref.watch(autoReplyEndpointProvider) == null
      ? AiComposerState.noProvider
      : AiComposerState.ready;
});

/// Whether the composer offers reply chips: the button's switch, a model,
/// and the reply-chip switch the notifications already ask under — the one
/// place the user agreed to incoming messages going to the model without a
/// tap.
final aiComposerChipsProvider = Provider<bool>((ref) {
  if (ref.watch(aiComposerStateProvider) != AiComposerState.ready) {
    return false;
  }
  try {
    return aiFeatureOn(
      ref.read(storesProvider).settings,
      AiFeatureSwitch.replySuggestions,
      const AiAbilities(chat: true),
    );
  } on Object {
    return true;
  }
});

/// The AI client drafts and chips are asked through; null for a fresh one
/// per request. A seam for tests, which answer for the model.
final replyDraftClientProvider = Provider<LlmClient?>((ref) => null);

/// One draft to ask for: everything the prompt needs, already out of the
/// widgets, so it can cross to the phone from Sennit Web.
@immutable
class ReplyDraftJob {
  const ReplyDraftJob({
    required this.chatId,
    required this.mode,
    required this.transcript,
    required this.language,
    this.typed = '',
    this.recipient,
    this.groupName,
  });

  /// The chat's id, for its memory.
  final String chatId;
  final ReplyDraftMode mode;

  /// `Name: text` lines, oldest first, before the model's budget cuts them.
  final List<String> transcript;

  /// The app's language. No longer what a draft is written in — that is the
  /// chat's (`replyLanguage`) — but still sent, so a browser and a phone a
  /// release apart understand each other.
  final String language;
  final String typed;
  final String? recipient;
  final String? groupName;

  Map<String, Object?> toJson() => {
    'chat': chatId,
    'mode': mode.name,
    'transcript': transcript,
    'language': language,
    'typed': typed,
    if (recipient != null) 'recipient': recipient,
    if (groupName != null) 'group': groupName,
  };

  static ReplyDraftJob? fromJson(Map<String, Object?> json) {
    final chat = json['chat'];
    final mode = ReplyDraftMode.values
        .where((m) => m.name == json['mode'])
        .firstOrNull;
    final transcript = json['transcript'];
    if (chat is! String || mode == null || transcript is! List) return null;
    String? text(Object? v) => v is String ? v : null;
    return ReplyDraftJob(
      chatId: chat,
      mode: mode,
      transcript: transcript.whereType<String>().toList(),
      language: text(json['language']) ?? 'en',
      typed: text(json['typed']) ?? '',
      recipient: text(json['recipient']),
      groupName: text(json['group']),
    );
  }
}

/// Writes drafts and chips for the composer: here, with this device's model,
/// or — in Sennit Web — on the phone, which holds the endpoint's key, the
/// memory, and the model the browser cannot reach.
abstract class ReplyDrafter {
  /// [onPartial] is called with the draft so far where the answer streams.
  Future<AutoReplyDraft> draft(
    ReplyDraftJob job, {
    void Function(String partial)? onPartial,
    Future<void>? cancel,
  });

  /// One to three short replies to [transcript]; empty on any failure.
  Future<List<String>> suggest(
    String chatId,
    String title,
    List<String> transcript, {
    Future<void>? cancel,
  });
}

final replyDrafterProvider = Provider<ReplyDrafter>((ref) {
  final repository = ref.watch(chatRepositoryProvider);
  if (repository is RemoteChatRepository) {
    return _RemoteReplyDrafter(repository);
  }
  return LocalReplyDrafter(ref);
});

/// [ReplyDrafter] on this device's endpoint.
class LocalReplyDrafter implements ReplyDrafter {
  LocalReplyDrafter(this._ref);

  final Ref _ref;

  Chat? _chat(String chatId) =>
      ChatContent.find(_ref.read(chatsProvider).value, chatId)?.chat;

  @override
  Future<AutoReplyDraft> draft(
    ReplyDraftJob job, {
    void Function(String partial)? onPartial,
    Future<void>? cancel,
  }) async {
    final endpoint = _ref.read(autoReplyEndpointProvider);
    if (endpoint == null) {
      return const AutoReplyDraft.failed(AutoReplyOutcome.notConfigured);
    }
    final room = endpoint.budget.forFeature(AiFeature.quickMessage);
    final transcript = fitTranscript(
      job.transcript.length > room.maxMessages
          ? job.transcript.sublist(job.transcript.length - room.maxMessages)
          : job.transcript,
      room.transcriptChars,
    );
    final chat = _chat(job.chatId);
    return composeReplyDraft(
      baseUrl: endpoint.baseUrl,
      model: endpoint.model,
      apiKey: endpoint.apiKey,
      budget: endpoint.budget,
      mode: job.mode,
      transcript: transcript,
      // The chat's language, never the app's: a reply in the app's language
      // to someone writing in another is the one draft nobody can send.
      language: replyLanguage(transcript, fallback: ''),
      typed: job.typed,
      recipient: job.recipient,
      groupName: job.groupName,
      memory: chat == null
          ? null
          : _ref.read(aiMemoryForPromptProvider)(chat, const []),
      client: _ref.read(replyDraftClientProvider),
      cancel: cancel,
      onPartial: onPartial,
      promptTemplate: endpoint.prompts[AiPrompt.replyDraft],
    );
  }

  @override
  Future<List<String>> suggest(
    String chatId,
    String title,
    List<String> transcript, {
    Future<void>? cancel,
  }) async {
    if (transcript.isEmpty || !_ref.read(aiComposerChipsProvider)) {
      return const [];
    }
    final endpoint = _ref.read(autoReplyEndpointProvider);
    if (endpoint == null) return const [];
    SettingsStore? settings;
    try {
      settings = _ref.read(storesProvider).settings;
    } on Object {
      settings = null;
    }
    final own = settings == null ? '' : smartReplyModel(settings);
    final model = own.isEmpty ? endpoint.model : own;
    final budget = settings == null
        ? endpoint.budget
        : LlmBudget.resolve(
            endpoint.baseUrl,
            llmModelSettingsOf(
              settings,
              baseUrl: endpoint.baseUrl,
              model: model,
            ),
          );
    final room = budget.forFeature(AiFeature.smartReplies);
    final chat = _chat(chatId);
    try {
      return await suggestSmartReplies(
        baseUrl: endpoint.baseUrl,
        model: model,
        apiKey: endpoint.apiKey,
        budget: budget,
        chatTitle: title,
        transcript: fitTranscript(
          transcript.length > kAiContextMessages
              ? transcript.sublist(transcript.length - kAiContextMessages)
              : transcript,
          room.transcriptChars,
        ),
        group: chat?.isGroup,
        memory: chat == null
            ? null
            : _ref.read(aiMemoryForPromptProvider)(chat, const []),
        client: _ref.read(replyDraftClientProvider),
        // Not the notification's limit: nobody is waiting on these, and a
        // model loading from disk is still worth the chips it writes.
        timeout: const Duration(minutes: 3),
        promptTemplate: endpoint.prompts[AiPrompt.smartReplies],
        cancel: cancel,
      );
    } on Object {
      return const [];
    }
  }

  /// Answers a browser's [RemoteChatRepository.draftReply].
  Future<Object?> answerDraft(Map<String, Object?> params) async {
    final job = ReplyDraftJob.fromJson(params);
    if (job == null) return {'outcome': AutoReplyOutcome.refused.name};
    final draft = await this.draft(job);
    return {
      'outcome': draft.outcome.name,
      if (draft.text != null) 'text': draft.text,
    };
  }

  /// Answers a browser's [RemoteChatRepository.suggestReplies].
  Future<Object?> answerSuggest(Map<String, Object?> params) async {
    final chat = params['chat'];
    final title = params['title'];
    final transcript = params['transcript'];
    if (chat is! String || transcript is! List) return const <String>[];
    return suggest(
      chat,
      title is String ? title : '',
      transcript.whereType<String>().toList(),
    );
  }
}

class _RemoteReplyDrafter implements ReplyDrafter {
  _RemoteReplyDrafter(this._repository);

  final RemoteChatRepository _repository;

  @override
  Future<AutoReplyDraft> draft(
    ReplyDraftJob job, {
    void Function(String partial)? onPartial,
    Future<void>? cancel,
  }) async {
    final answer = await _repository.draftReply(job.toJson());
    final outcome =
        AutoReplyOutcome.values
            .where((o) => o.name == answer['outcome'])
            .firstOrNull ??
        AutoReplyOutcome.unreachable;
    final text = answer['text'];
    return outcome == AutoReplyOutcome.sent && text is String
        ? AutoReplyDraft.written(text)
        : AutoReplyDraft.failed(
            outcome == AutoReplyOutcome.sent
                ? AutoReplyOutcome.refused
                : outcome,
          );
  }

  @override
  Future<List<String>> suggest(
    String chatId,
    String title,
    List<String> transcript, {
    Future<void>? cancel,
  }) => _repository.suggestReplies({
    'chat': chatId,
    'title': title,
    'transcript': transcript,
  });
}
