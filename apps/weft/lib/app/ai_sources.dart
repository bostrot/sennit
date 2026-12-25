import 'package:weft_ai/weft_ai.dart';
import 'package:weft_store/weft_store.dart';

import '../services/ai/on_device/on_device_models.dart';
import '../services/models/model_catalog.dart';
import 'llm_settings.dart' show sennitAiSubscribed;
import 'stores.dart';

/// Where an AI feature runs.
enum AiSource {
  /// Sennit AI, the subscription's hosted model. Chat and search: it has no
  /// speech model.
  sennitAi('sennit_ai'),

  /// A model downloaded to this device.
  onDevice('on_device'),

  /// The user's own OpenAI-compatible server.
  server('server'),

  /// Not at all. Search and voice messages only: chat with nothing set up is
  /// simply dormant.
  off('off');

  const AiSource(this.id);

  /// What is stored for it.
  final String id;

  static AiSource? fromId(String? id) {
    for (final source in values) {
      if (source.id == id) return source;
    }
    return null;
  }
}

/// What an AI feature does, for the sources it can run on.
enum AiCapability {
  /// Reply suggestions, drafts, auto-replies, memory: everything that writes.
  chat(WeftSettings.aiSourceChat),

  /// Semantic search's embeddings.
  search(WeftSettings.aiSourceSearch),

  /// Voice message transcription.
  voice(WeftSettings.aiSourceVoice);

  const AiCapability(this.setting);

  /// Where its override is stored.
  final String setting;
}

/// The sources [capability] can run on in this build, in the order the
/// settings offer them.
List<AiSource> aiSourcesFor(
  AiCapability capability, {
  bool sennitAiEnabled = SennitAi.enabled,
  bool onDeviceChat = false,
}) => switch (capability) {
  AiCapability.chat => [
    if (sennitAiEnabled) AiSource.sennitAi,
    if (onDeviceChat) AiSource.onDevice,
    AiSource.server,
  ],
  AiCapability.search => [
    if (sennitAiEnabled) AiSource.sennitAi,
    AiSource.onDevice,
    AiSource.server,
    AiSource.off,
  ],
  AiCapability.voice => const [
    AiSource.onDevice,
    AiSource.server,
    AiSource.off,
  ],
};

/// The main choice: where every AI feature runs unless set apart.
///
/// What the user picked, or — until they pick — what the settings from
/// before there was a choice amount to: Sennit AI when it was switched on, a
/// model on this device when one was picked for the AI features, otherwise
/// the server. A stored choice this build cannot honour (Sennit AI in a build
/// without it) is read the old way too.
AiSource aiMainSourceOf(
  SettingsStore settings, {
  bool sennitAiEnabled = SennitAi.enabled,
}) {
  final stored = AiSource.fromId(settings.getString(WeftSettings.aiSource));
  if (stored != null &&
      stored != AiSource.off &&
      _available(stored, AiCapability.chat, sennitAiEnabled: sennitAiEnabled)) {
    return stored;
  }
  if (sennitAiEnabled && settings.getBool(WeftSettings.sennitAi)) {
    return AiSource.sennitAi;
  }
  if (_onDeviceChatModel(settings) != null) return AiSource.onDevice;
  return AiSource.server;
}

/// Whether the user picked the main source themselves.
bool aiMainSourceChosen(SettingsStore settings) =>
    AiSource.fromId(settings.getString(WeftSettings.aiSource)) != null;

/// Where [capability] was set apart to run, or null when it follows the main
/// choice.
AiSource? aiOverrideOf(
  SettingsStore settings,
  AiCapability capability, {
  bool sennitAiEnabled = SennitAi.enabled,
}) {
  final stored = AiSource.fromId(settings.getString(capability.setting));
  if (stored == null) return null;
  return _available(stored, capability, sennitAiEnabled: sennitAiEnabled)
      ? stored
      : null;
}

/// Where chat replies run: their override, or the main choice.
AiSource chatSourceOf(
  SettingsStore settings, {
  bool sennitAiEnabled = SennitAi.enabled,
}) =>
    aiOverrideOf(
      settings,
      AiCapability.chat,
      sennitAiEnabled: sennitAiEnabled,
    ) ??
    aiMainSourceOf(settings, sennitAiEnabled: sennitAiEnabled);

/// Where [capability] — search or voice — may run, most preferred first.
///
/// Set apart, it is that one source alone. Following the main choice, it is
/// both, the main choice's own first: a server picked as the main source puts
/// the server first, anything else puts the device first. Which of the two is
/// used is the first one that is set up — a downloaded model picked for it, or
/// the server switched on — so before the user picks a main source, this is
/// exactly the order there always was: the device's model, then the server.
///
/// Sennit AI, when it is the main choice, searches too, after both: a search
/// model or server the user set up themselves stays in use. It is never
/// there for anyone who picked another source.
///
/// [automatic] leaves the override out: what following the main choice would
/// come to.
List<AiSource> aiSourcesOf(
  SettingsStore settings,
  AiCapability capability, {
  bool sennitAiEnabled = SennitAi.enabled,
  bool automatic = false,
}) {
  assert(capability != AiCapability.chat, 'chat has one source');
  final override = automatic
      ? null
      : aiOverrideOf(settings, capability, sennitAiEnabled: sennitAiEnabled);
  if (override != null) return [override];
  final main = aiMainSourceOf(settings, sennitAiEnabled: sennitAiEnabled);
  if (aiMainSourceChosen(settings) && main == AiSource.server) {
    return const [AiSource.server, AiSource.onDevice];
  }
  return [
    AiSource.onDevice,
    AiSource.server,
    if (main == AiSource.sennitAi && capability == AiCapability.search)
      AiSource.sennitAi,
  ];
}

/// What the user answered to "Search by meaning, too?": which messages may go
/// to Sennit AI for search. It is asked apart from turning Sennit AI on,
/// because search sends the whole history rather than what one request needs.
enum AiSearchConsent {
  /// Every chat not left out of AI, end-to-end encrypted ones included.
  all('all'),

  /// Only chats that are not end-to-end encrypted.
  unencrypted('unencrypted'),

  /// None.
  declined('declined');

  const AiSearchConsent(this.id);

  /// What is stored for it.
  final String id;

  /// Whether search by meaning runs at all.
  bool get given => this != declined;
}

/// The user's answer, or null while they were never asked.
AiSearchConsent? aiSearchConsentOf(SettingsStore settings) {
  final stored = settings.getString(WeftSettings.aiSearchConsent);
  for (final consent in AiSearchConsent.values) {
    if (consent.id == stored) return consent;
  }
  return null;
}

/// Whether search would run on Sennit AI, once the user says yes: it is a
/// source for search, the subscription is live — the free requests do not
/// include it — and nothing of the user's own comes before it.
bool aiSearchOfSennitAi(
  SettingsStore settings, {
  bool sennitAiEnabled = SennitAi.enabled,
}) {
  if (!sennitAiSubscribed(settings)) return false;
  for (final source in aiSourcesOf(
    settings,
    AiCapability.search,
    sennitAiEnabled: sennitAiEnabled,
  )) {
    if (source == AiSource.sennitAi) return true;
    if (aiSourceSetUp(settings, AiCapability.search, source)) return false;
  }
  return false;
}

/// Where [capability] — search or voice — runs now: the first of
/// [aiSourcesOf] that is set up, or [AiSource.off].
///
/// "Set up" as far as the settings say: whether a picked model's files are
/// really on disk is the provider's to find out.
AiSource aiEffectiveSourceOf(
  SettingsStore settings,
  AiCapability capability, {
  bool sennitAiEnabled = SennitAi.enabled,
  bool automatic = false,
}) {
  for (final source in aiSourcesOf(
    settings,
    capability,
    sennitAiEnabled: sennitAiEnabled,
    automatic: automatic,
  )) {
    if (aiSourceSetUp(settings, capability, source)) return source;
  }
  return AiSource.off;
}

/// Whether [source] is set up for [capability] — search or voice: a model
/// picked for it, its server switched on, or Sennit AI subscribed to and
/// allowed to read the messages.
bool aiSourceSetUp(
  SettingsStore settings,
  AiCapability capability,
  AiSource source,
) => switch ((capability, source)) {
  (AiCapability.search, AiSource.onDevice) =>
    _localModel(settings, WeftSettings.embeddingLocalModel) != null,
  (AiCapability.search, AiSource.server) => settings.getBool(
    WeftSettings.embeddingEnabled,
  ),
  (AiCapability.search, AiSource.sennitAi) =>
    sennitAiSubscribed(settings) &&
        (aiSearchConsentOf(settings)?.given ?? false),
  (AiCapability.voice, AiSource.onDevice) =>
    _localModel(settings, WeftSettings.transcriptionLocalModel) != null,
  (AiCapability.voice, AiSource.server) => settings.getBool(
    WeftSettings.transcriptionEnabled,
  ),
  _ => false,
};

/// Makes [source] the main choice.
void setAiMainSource(SettingsStore settings, AiSource source) {
  assert(source != AiSource.off, 'the main choice is never off');
  settings.setString(WeftSettings.aiSource, source.id);
}

/// Sets [capability] apart to run on [source], or back to following the main
/// choice when null.
void setAiOverride(
  SettingsStore settings,
  AiCapability capability,
  AiSource? source,
) {
  if (source == null) {
    settings.remove(capability.setting);
  } else {
    settings.setString(capability.setting, source.id);
  }
}

bool _available(
  AiSource source,
  AiCapability capability, {
  required bool sennitAiEnabled,
}) => aiSourcesFor(
  capability,
  sennitAiEnabled: sennitAiEnabled,
  onDeviceChat: onDeviceLlmSupported,
).contains(source);

OnDeviceLlmSpec? _onDeviceChatModel(SettingsStore settings) {
  if (!onDeviceLlmSupported) return null;
  return OnDeviceLlmSpec.byId(
    settings.getString(WeftSettings.onDeviceLlmModel),
  );
}

ModelSpec? _localModel(SettingsStore settings, String key) {
  final id = settings.getString(key);
  if (id == null || id.isEmpty) return null;
  return ModelCatalog.byId(id);
}

/// Applies [change] to where the AI runs.
///
/// The stored vectors are not touched here: two models' vectors share no
/// coordinate space, but the backfill sees to that whenever it starts (see
/// `SearchStore.requeueForeignEmbeddings`), and someone who turns search off
/// and on again, or lets a subscription lapse for a month, keeps theirs.
void changeAiSources(
  WeftStores stores,
  void Function(SettingsStore settings) change,
) => change(stores.settings);
