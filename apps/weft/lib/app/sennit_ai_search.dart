import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_search/weft_search.dart';
import 'package:weft_sms/weft_sms.dart' show isSmsRoomId;
import 'package:weft_store/weft_store.dart';

import '../services/ai/battery_budget.dart';
import '../services/attachments/chat_prefetch.dart' show activeNetworkMetered;
import 'ai_features.dart';
import 'ai_sources.dart';
import 'billing_providers.dart';
import 'companion_tools_providers.dart' show readCompanionToolSettings;
import 'localisation.dart';
import 'providers.dart';
import 'search_providers.dart';
import 'session_providers.dart';
import 'stores.dart';
import 'todo_providers.dart' show readTodoExcludedChats;

/// Messages in one request to Sennit AI's search model. It takes more, but
/// the gateway counts tokens per minute as well.
const int kSennitAiSearchBatch = 128;

/// Characters in one request, whatever [kSennitAiSearchBatch] says.
const int kSennitAiSearchBatchText = 12000;

/// What is sent of one message at most.
const int kSennitAiSearchMaxText = 2000;

/// The wait between two requests: at most six a minute of the twenty a key
/// has, so the replies the user waits for always get through.
const Duration kSennitAiSearchPause = Duration(seconds: 10);

/// Characters a device sends for search in a month at most. At one token a
/// character, the most any language comes to, this is 20 million tokens or
/// €0.20 of the €2.50 a subscriber has; for most it is well under half that.
const int kSennitAiSearchMonthlyText = 20000000;

/// The share of the month's allowance, in percent, from which on none of it
/// is spent on search: the rest is for replies.
const int kSennitAiSearchStopAt = 80;

/// How many messages may be sent on mobile data and a low battery: what
/// arrived just now, not a history.
const int kSennitAiSearchSmall = 64;

/// The similarity below which a message is not about the query. Measured with
/// 450 invented messages in eight languages and 128 queries, asked whole
/// rather than word by word. Right and wrong messages overlap: a lower limit
/// finds a few more, and shows something for nearly every query none is about.
const double kSennitAiSearchMinSimilarity = 0.59;

/// The gateway's base URL. A provider so tests can name their own.
final sennitAiBaseUrlProvider = Provider<String>((_) => SennitAi.baseUrl);

/// Whether a room is end-to-end encrypted. One that cannot be asked — no
/// session yet, or left since — counts as encrypted, the direction a
/// question of privacy fails in. SMS never is.
///
/// Encrypted here is what Matrix says of the room. Most bridges encrypt the
/// rooms they make, so for most people nearly every chat is.
final roomEncryptedProvider = Provider<bool Function(String roomId)>((ref) {
  return (roomId) {
    if (kNoMatrix || !roomId.startsWith('!')) return false;
    final session = ref.read(matrixSessionProvider);
    if (!session.isInitialized) return true;
    return session.client.getRoomById(roomId)?.encrypted ?? true;
  };
});

/// Whether a chat is kept from AI, under any of [ids], or by its [network]:
/// left out of the to-do assistant, which is where the user says the AI does
/// not read a chat, or of the companion; or a room of a bridge's own, where
/// sign-in codes go by.
bool Function(Iterable<String> ids, String network) _keptFromAi(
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

/// What goes to Sennit AI for search, and when: only chats the user's answer
/// covers and that are not left out of AI, a history only on Wi-Fi with
/// battery to spare, and never so much that the replies run out. Never a text
/// message (SMS or MMS), whatever the answer was.
class SennitAiSearchPolicy implements EmbeddingPolicy {
  SennitAiSearchPolicy({
    required this.settings,
    required this.serviceChats,
    required this.encrypted,
    required this.chatForRoom,
    required this.usedPercent,
    this.metered = activeNetworkMetered,
    this.batteryLow = batteryTooLowForExtras,
    this.now = DateTime.now,
    this.pause = kSennitAiSearchPause,
  });

  final SettingsStore settings;
  final Set<String> Function() serviceChats;
  final bool Function(String roomId) encrypted;
  final Chat? Function(String roomId) chatForRoom;

  /// How much of the month's allowance is used, or null when unknown.
  final Future<int?> Function() usedPercent;
  final Future<bool> Function() metered;
  final Future<bool> Function() batteryLow;
  final DateTime Function() now;

  @override
  final Duration pause;

  @override
  int get batchSize => kSennitAiSearchBatch;

  int? _used;
  DateTime? _usedAt;

  @override
  Set<String> rooms(SearchStore store) {
    final consent = aiSearchConsentOf(settings);
    if (consent == null || !consent.given) return const {};
    final kept = _keptFromAi(settings, serviceChats());
    return {
      for (final (:roomId, :chatId, :network) in store.embeddingQueueRooms)
        if (network != ChatNetwork.sms.id &&
            !isSmsRoomId(roomId) &&
            (consent == AiSearchConsent.all || !encrypted(roomId)) &&
            !kept(_ids(roomId, chatId), network))
          roomId,
    };
  }

  /// Every id a room's chat may have been left out under: merged chats have
  /// had several.
  Iterable<String> _ids(String roomId, String chatId) {
    final chat = chatForRoom(roomId);
    return {roomId, chatId, ?chat?.id, ...?chat?.roomIds};
  }

  @override
  Future<EmbeddingHold?> hold(int pending) async {
    if (_sent() >= kSennitAiSearchMonthlyText) return EmbeddingHold.budget;
    final at = _usedAt;
    if (at == null || now().difference(at) >= const Duration(minutes: 5)) {
      _used = await usedPercent();
      _usedAt = now();
    }
    if ((_used ?? 0) >= kSennitAiSearchStopAt) return EmbeddingHold.budget;
    if (pending <= kSennitAiSearchSmall) return null;
    return await metered() || await batteryLow()
        ? EmbeddingHold.conditions
        : null;
  }

  @override
  List<({int rowId, String body})> fit(List<({int rowId, String body})> batch) {
    var chars = 0;
    var count = 0;
    for (final item in batch) {
      chars += _length(item.body);
      if (count > 0 && chars > kSennitAiSearchBatchText) break;
      count++;
    }
    return batch.sublist(0, count);
  }

  @override
  void sending(List<({int rowId, String body})> batch) {
    final chars = batch.fold(0, (sum, item) => sum + _length(item.body));
    settings.setJson(WeftSettings.aiSearchSent, {
      'month': _month(),
      'chars': _sent() + chars,
    });
  }

  static int _length(String body) => body.length > kSennitAiSearchMaxText
      ? kSennitAiSearchMaxText
      : body.length;

  /// The gateway's months are UTC.
  String _month() => now().toUtc().toIso8601String().substring(0, 7);

  int _sent() {
    final json = settings.getJson(WeftSettings.aiSearchSent);
    final chars = json?['chars'];
    return json?['month'] == _month() && chars is int ? chars : 0;
  }

  @override
  String describe(Exception error) =>
      sennitAiSearchFailure(weftPlatformL10n(), error);
}

/// Why Sennit AI did not answer a search, without the words of a server the
/// user never set up.
String sennitAiSearchFailure(AppL10n l10n, Exception error) =>
    switch (error is EmbeddingException ? error.failure : null) {
      EmbeddingFailure.budget => l10n.sennitAiLimitMonthly,
      EmbeddingFailure.rateLimited => l10n.sennitAiLimitBusy,
      _ => l10n.sennitAiAccessUnreachable,
    };

final sennitAiSearchPolicyProvider = Provider<EmbeddingPolicy>((ref) {
  final stores = ref.watch(storesProvider);
  return SennitAiSearchPolicy(
    settings: stores.settings,
    serviceChats: () => ref.read(chatRepositoryProvider).serviceChatIds,
    encrypted: ref.watch(roomEncryptedProvider),
    chatForRoom: (id) => ref.read(chatRepositoryProvider).chatForRoom(id),
    usedPercent: () async {
      final key = stores.sennitAiKey;
      if (key == null || key.isEmpty) return null;
      return (await ref.read(sennitAiGatewayProvider)?.usage(key))?.usedPercent;
    },
  );
});

/// Whether the AI runs on Sennit AI, where there is nothing to set up: no
/// model to download and no server to enter.
final aiOnSennitAiProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  return settings != null &&
      aiMainSourceOf(
            settings,
            sennitAiEnabled: ref.watch(sennitAiEnabledProvider),
          ) ==
          AiSource.sennitAi;
});

/// Whether to ask "Search by meaning, too?": search would run on Sennit AI,
/// and the user has not said whether it may.
final searchByMeaningAsksProvider = Provider<bool>((ref) {
  ref
    ..watch(settingsRevisionProvider)
    ..watch(proControllerProvider);
  final settings = storesOrNull(ref)?.settings;
  return settings != null &&
      aiSearchOfSennitAi(
        settings,
        sennitAiEnabled: ref.watch(sennitAiEnabledProvider),
      ) &&
      aiSearchConsentOf(settings) == null &&
      !ref.watch(aiFeatureSwitchedOffProvider(AiFeatureSwitch.smartSearch));
});

/// Stores the user's answer; what follows from it starts at once.
void answerSearchByMeaning(
  ProviderContainer container,
  AiSearchConsent consent,
) {
  container
      .read(storesProvider)
      .settings
      .setString(WeftSettings.aiSearchConsent, consent.id);
  container.read(settingsRevisionProvider.notifier).bump();
}

/// Whether search by meaning is off because the user said "Not now", so the
/// settings offer it again.
final searchByMeaningOffProvider = Provider<bool>((ref) {
  ref
    ..watch(settingsRevisionProvider)
    ..watch(proControllerProvider);
  final settings = storesOrNull(ref)?.settings;
  return settings != null &&
      aiSearchOfSennitAi(
        settings,
        sennitAiEnabled: ref.watch(sennitAiEnabledProvider),
      ) &&
      aiSearchConsentOf(settings) == AiSearchConsent.declined;
});
