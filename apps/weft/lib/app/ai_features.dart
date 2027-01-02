import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_notify/weft_notify.dart' show ReplyReminderSettings;
import 'package:weft_store/weft_store.dart';

import '../services/companion/companion.dart' show kCompanionEnabledKey;
import 'ai_sources.dart';
import 'billing_providers.dart' show sennitAiEnabledProvider;
import 'llm_settings.dart';
import 'outgoing_tools_providers.dart' show readCompanionToolSettings;
import 'session_providers.dart' show kRemoteClient;
import 'stores.dart';
import 'todo_providers.dart' show readTodoExcludedChats;

/// What an AI feature needs from where the AI runs.
enum AiNeed {
  /// A chat model: Sennit AI, the model on this device, or the user's
  /// server.
  chat,

  /// A chat model that can see pictures.
  vision,

  /// A chat model that reads enough at once — see [kAiLongContextTokens].
  /// Not a hard need: without it the feature is off until the user turns it
  /// on, and says why.
  longContext,

  /// A search model, on this device or the server.
  search,

  /// A speech model, on this device or the server.
  voice,
}

/// The context window, in tokens, below which a feature that reads whole
/// conversations starts off: a model on the phone has half of it, and learns
/// from a few dozen messages at most.
const int kAiLongContextTokens = 8192;

/// What the AI set up here can do, as far as the settings say.
@immutable
class AiAbilities {
  const AiAbilities({
    this.freeRequests = false,
    this.chat = false,
    this.vision = false,
    this.longContext = false,
    this.search = false,
    this.voice = false,
  });

  /// Read from [settings]. [remoteClient] is Sennit Web, where the phone's
  /// model counts as set up: the browser cannot run it, but the phone answers
  /// for it.
  factory AiAbilities.of(
    SettingsStore settings, {
    bool sennitAiEnabled = SennitAi.enabled,
    bool remoteClient = false,
  }) {
    final (:baseUrl, :model) = llmEndpointOf(
      settings,
      sennitAiEnabled: sennitAiEnabled,
    );
    final endpoint = baseUrl.isNotEmpty && model.isNotEmpty;
    final chat =
        endpoint ||
        remoteClient &&
            (settings.getString(WeftSettings.onDeviceLlmModel) ?? '')
                .isNotEmpty;
    final context = endpoint
        ? LlmBudget.resolve(
            baseUrl,
            llmModelSettingsOf(settings, baseUrl: baseUrl, model: model),
          ).contextTokens
        : 0;
    return AiAbilities(
      freeRequests: sennitAiOnFreeRequests(settings, enabled: sennitAiEnabled),
      chat: chat,
      vision:
          visionEndpointOf(settings, sennitAiEnabled: sennitAiEnabled) != null,
      longContext: chat && (!endpoint || context >= kAiLongContextTokens),
      search:
          aiEffectiveSourceOf(
            settings,
            AiCapability.search,
            sennitAiEnabled: sennitAiEnabled,
          ) !=
          AiSource.off,
      voice:
          aiEffectiveSourceOf(
            settings,
            AiCapability.voice,
            sennitAiEnabled: sennitAiEnabled,
          ) !=
          AiSource.off,
    );
  }

  /// Whether chat runs on Sennit AI's free requests, where the features in
  /// [kSennitAiFreeOff] stay off.
  final bool freeRequests;

  final bool chat;
  final bool vision;
  final bool longContext;
  final bool search;
  final bool voice;

  /// Whether [need] is met in full.
  bool has(AiNeed need) => switch (need) {
    AiNeed.chat => chat,
    AiNeed.vision => vision,
    AiNeed.longContext => longContext,
    AiNeed.search => search,
    AiNeed.voice => voice,
  };

  /// Whether a feature needing [need] can run at all: a small context window
  /// still runs, only not as well.
  bool canRun(AiNeed need) => need == AiNeed.longContext ? chat : has(need);

  @override
  bool operator ==(Object other) =>
      other is AiAbilities &&
      other.freeRequests == freeRequests &&
      other.chat == chat &&
      other.vision == vision &&
      other.longContext == longContext &&
      other.search == search &&
      other.voice == voice;

  @override
  int get hashCode =>
      Object.hash(freeRequests, chat, vision, longContext, search, voice);

  @override
  String toString() =>
      'AiAbilities(free $freeRequests, chat $chat, vision $vision, '
      'long $longContext, search $search, voice $voice)';
}

/// Every AI feature, with its own switch, in the order the settings list
/// them.
///
/// Each switch is what the user chose, or — until they choose — on whenever
/// the AI it needs is set up ([aiFeatureOn]). Several are older settings
/// that keep their keys, so a choice made before this list existed stands.
enum AiFeatureSwitch {
  /// The reply chips, on notifications and above the composer.
  replySuggestions(
    AiNeed.chat,
    setting: WeftSettings.notifySmartReplies,
    prompt: AiPrompt.smartReplies,
  ),

  /// The composer's AI button.
  replyDraft(
    AiNeed.chat,
    setting: WeftSettings.aiComposerButton,
    prompt: AiPrompt.replyDraft,
  ),

  /// Quick messages in the attach menu.
  quickMessages(AiNeed.chat, setting: 'ai.feature.quick_messages'),

  /// Birthday and holiday greetings written from the chat. Without it, or
  /// without an AI, they come from the user's templates.
  greetings(
    AiNeed.chat,
    setting: 'ai.feature.greetings',
    prompt: AiPrompt.greeting,
  ),

  /// The AI companion: a chat with an AI that writes first now and then. Off
  /// until the user turns it on, whatever is set up: it starts conversations
  /// by itself, which nobody should get without asking for it.
  companion(
    AiNeed.chat,
    setting: kCompanionEnabledKey,
    prompt: AiPrompt.companion,
    defaultOn: false,
  ),

  /// Auto-reply rules. A rule still answers only once it is switched on
  /// itself; this pauses all of them.
  autoReply(
    AiNeed.chat,
    setting: 'ai.feature.auto_reply',
    prompt: AiPrompt.autoReply,
  ),

  /// Translating a message from its menu.
  translation(AiNeed.chat, setting: 'ai.feature.translate'),

  /// Reply reminders' check whether a message needs an answer. Its switch is
  /// [ReplyReminderSettings.askAi], inside the reminders' own settings.
  replyCheck(
    AiNeed.chat,
    setting: WeftSettings.notifyReplyReminders,
    prompt: AiPrompt.replyCheck,
  ),

  /// One line about each busy group on the Now start tab. Off until the user
  /// turns it on: it reads groups nobody opened, by itself.
  goodToKnow(AiNeed.chat, setting: 'ai.feature.good_to_know', defaultOn: false),

  /// Naming a calendar entry from the chat around the date.
  calendarEvents(
    AiNeed.chat,
    setting: 'ai.feature.calendar_events',
    prompt: AiPrompt.calendarEvent,
  ),

  /// The to-do assistant. The key is `TodoSettings.aiEnabled`'s.
  todo(AiNeed.chat, setting: 'todo.ai_enabled', prompt: AiPrompt.todo),

  /// Rating how much work a to-do typed by hand is, for its points.
  todoDifficulty(
    AiNeed.chat,
    setting: 'ai.feature.todo_difficulty',
    prompt: AiPrompt.todoDifficulty,
  ),

  /// Describing a picture and reading its text.
  imageDescriptions(AiNeed.vision, setting: 'ai.feature.describe_images'),

  /// What is remembered about people, in every AI feature's prompt.
  personMemory(AiNeed.chat, setting: WeftSettings.personMemoryInAi),

  /// Keeping that memory, and how everyone writes, up to date by itself.
  memoryLearning(
    AiNeed.longContext,
    setting: WeftSettings.personMemoryAutoLearn,
    prompt: AiPrompt.memoryLearning,
  ),

  /// Shortening a person's notes to the lines that matter.
  noteSummaries(
    AiNeed.chat,
    setting: 'ai.feature.note_summaries',
    prompt: AiPrompt.noteSummary,
  ),

  /// Voice messages as text.
  transcription(AiNeed.voice, setting: 'ai.feature.transcription'),

  /// Finding messages by meaning.
  smartSearch(AiNeed.search, setting: 'ai.feature.smart_search');

  const AiFeatureSwitch(
    this.need, {
    required this.setting,
    this.prompt,
    this.defaultOn = true,
  });

  /// What it needs from where the AI runs.
  final AiNeed need;

  /// Where the user's choice is stored.
  final String setting;

  /// The prompt it runs, when the user may edit one.
  final AiPrompt? prompt;

  /// Whether the feature is on as soon as the AI it needs is set up, without
  /// the user choosing. False for [companion] and [goodToKnow], which stay
  /// off until the user turns them on.
  final bool defaultOn;

  /// What the user chose, or null when they never did.
  bool? choiceIn(SettingsStore settings) {
    if (this == replyCheck) {
      final json = settings.getJson(setting);
      if (json == null || !json.containsKey('askAi')) return null;
      return ReplyReminderSettings.fromJson(json).askAi;
    }
    if (settings.getString(setting) == null) return null;
    return settings.getBool(setting);
  }

  /// Stores the user's choice.
  void write(SettingsStore settings, {required bool on}) {
    if (this == replyCheck) {
      final current = ReplyReminderSettings.fromJson(settings.getJson(setting));
      settings.setJson(setting, current.copyWith(askAi: on).toJson());
      return;
    }
    settings.setBool(setting, value: on);
  }
}

/// The features that stay off on Sennit AI's free requests whatever was
/// chosen: they run by themselves with nothing on the screen, read the most
/// of a chat, and would use up a month's free requests before the user saw
/// a single reply. The gateway refuses their requests on a free key too.
const Set<AiFeatureSwitch> kSennitAiFreeOff = {
  AiFeatureSwitch.memoryLearning,
  AiFeatureSwitch.replyCheck,
  AiFeatureSwitch.goodToKnow,
};

/// Whether [feature] is on: what the user chose, or, until they choose,
/// whether what it needs is set up. So connecting an AI turns features on,
/// except those with [AiFeatureSwitch.defaultOn] false; one that needs
/// pictures or a long read comes on only when the model can.
///
/// A choice to turn it on stands even while nothing is set up: the feature
/// simply has no model to ask until there is one.
bool aiFeatureOn(
  SettingsStore settings,
  AiFeatureSwitch feature, [
  AiAbilities? abilities,
]) {
  final can = abilities ?? AiAbilities.of(settings);
  if (can.freeRequests && kSennitAiFreeOff.contains(feature)) return false;
  final choice = feature.choiceIn(settings);
  if (choice != null) return choice;
  return feature.defaultOn && can.has(feature.need);
}

/// What the AI set up here can do, rebuilt when the settings change.
final aiAbilitiesProvider = Provider<AiAbilities>((ref) {
  ref.watch(settingsRevisionProvider);
  final stores = storesOrNull(ref);
  if (stores == null) return const AiAbilities();
  return AiAbilities.of(
    stores.settings,
    sennitAiEnabled: ref.watch(sennitAiEnabledProvider),
    remoteClient: kRemoteClient,
  );
});

/// [aiFeatureOn] for the screens and providers: false before the stores are
/// up, the direction a gate fails in.
final aiFeatureOnProvider = Provider.family<bool, AiFeatureSwitch>((
  ref,
  feature,
) {
  ref.watch(settingsRevisionProvider);
  final stores = storesOrNull(ref);
  if (stores == null) return false;
  return aiFeatureOn(stores.settings, feature, ref.watch(aiAbilitiesProvider));
});

/// Whether the user switched [feature] off under AI features — what an entry
/// point that already asks for its model goes by, so it still shows, and
/// still leads to setting one up, while nothing is.
final aiFeatureSwitchedOffProvider = Provider.family<bool, AiFeatureSwitch>((
  ref,
  feature,
) {
  ref.watch(settingsRevisionProvider);
  final stores = storesOrNull(ref);
  return stores != null && feature.choiceIn(stores.settings) == false;
});

/// Whether what goes to the chat model or the vision model goes to Sennit AI.
bool aiIsSennitAi(Ref ref, SettingsStore settings) =>
    sennitAiSelected(settings, enabled: ref.read(sennitAiEnabledProvider));

/// Whether a chat is kept from AI, under any of [ids], or by its [network]:
/// left out of the to-do assistant, which is where the user says the AI does
/// not read a chat, or of the companion; or a room of a bridge's own, where
/// sign-in codes go by.
bool Function(Iterable<String> ids, String network) keptFromAi(
  SettingsStore settings,
  Set<String> serviceChats,
) {
  final chats = {
    ...readTodoExcludedChats(settings),
    ...readCompanionToolSettings(settings).excludedChats,
    ...serviceChats,
  };
  final networks = settings.getJson(
    WeftSettings.remoteExcludedNetworks,
  )?['networks'];
  return (ids, network) =>
      ids.any(chats.contains) || networks is List && networks.contains(network);
}
