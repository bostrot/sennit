import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';

import '../services/ai/quick_messages.dart' show detectChatLanguage;
import '../services/billing/entitlements.dart';
import '../services/companion/companion.dart';
import '../services/companion/companion_notices.dart';
import '../services/companion/companion_prompt.dart';
import '../services/companion/companion_service.dart';
import '../services/companion/crisis.dart';
import 'ai_features.dart';
import 'ai_sources.dart';
import 'auto_reply_providers.dart' show autoReplyEndpointProvider;
import 'billing_providers.dart';
import 'companion_tools_providers.dart';
import 'localisation.dart';
import 'message_scheduler.dart';
import 'notification_providers.dart';
import 'session_providers.dart' show kRemoteClient;
import 'stores.dart';

/// Whether the companion may run here: Sennit Pro, under the same gate as
/// every feature that sends a conversation to the AI. Its answers come from
/// the same AI endpoint, which Pro unlocks.
final companionUnlockedProvider = Provider<bool>(
  (ref) => proUnlocked(ref, ProFeature.aiReplies),
);

/// Whether the companion is on: switched on, unlocked, and an AI set up.
bool companionOnNow(Ref ref) =>
    proUnlockedNow(ref, ProFeature.aiReplies) &&
    ref.read(aiAbilitiesProvider).chat &&
    ref.read(aiFeatureOnProvider(AiFeatureSwitch.companion));

/// [companionOnNow] for the screens.
final companionOnProvider = Provider<bool>(
  (ref) =>
      ref.watch(companionUnlockedProvider) &&
      ref.watch(aiAbilitiesProvider).chat &&
      ref.watch(aiFeatureOnProvider(AiFeatureSwitch.companion)),
);

/// The AI client the companion asks through; null for a fresh one per
/// request. A seam for tests, which answer for the model.
final companionAiClientProvider = Provider<LlmClient?>((ref) => null);

/// Where the companion's notifications go. Overridden by a test.
final companionNoticesProvider = Provider<CompanionNotices>(
  (ref) => LocalCompanionNotices(),
);

/// The helplines for the user: the system locale's country, else the app
/// language's.
CrisisResources companionCrisisResources() {
  final l10n = weftPlatformL10n();
  return crisisResourcesFor(
    deviceCountry: PlatformDispatcher.instance.locale.countryCode,
    appLanguage: l10n.localeName,
  );
}

/// Where the companion's words are processed, for the settings' privacy
/// line.
enum CompanionBackend { sennitAi, onDevice, server }

final companionBackendProvider = Provider<CompanionBackend>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return CompanionBackend.server;
  return switch (chatSourceOf(
    settings,
    sennitAiEnabled: ref.watch(sennitAiEnabledProvider),
  )) {
    AiSource.sennitAi => CompanionBackend.sennitAi,
    AiSource.onDevice => CompanionBackend.onDevice,
    _ => CompanionBackend.server,
  };
});

/// Writes the companion's next message with the user's AI.
Future<CompanionResult> writeCompanionMessage(
  Ref ref,
  CompanionService service,
  List<CompanionMessage> conversation, {
  String? task,
  bool background = false,
}) async {
  final endpoint = ref.read(autoReplyEndpointProvider);
  if (endpoint == null) {
    return (answer: null, failure: CompanionFailure.notConfigured);
  }
  final appLanguage = weftPlatformL10n().localeName.split('_').first;
  // The user's own newest words say which language they want; the app's
  // language when there are none yet.
  final own = [
    for (final m in conversation.reversed.take(12))
      if (!m.fromCompanion && m.kind == CompanionMessageKind.text) m.text,
  ];
  final language = detectChatLanguage(own, fallback: appLanguage);
  final notes = service.snapshot.notes;
  final system = companionSystemPrompt(
    template:
        endpoint.prompts[AiPrompt.companion] ??
        AiPrompt.companion.defaultTemplate,
    name: service.name,
    settings: service.settings,
    notes: notes,
    language: language,
    resources: companionCrisisResources(),
  );
  final systemHoldsSennitData = notes.any((n) => n.fromSennit);
  final systemHoldsOthersText = notes.any((n) => n.fromOthers);
  // Only an answer has tools: nobody is there to be asked about a message
  // the companion writes on its own.
  if (!background && task == null) {
    final answer = answerWithTools(
      ref,
      endpoint: endpoint,
      system: system,
      conversation: conversation,
      systemHoldsSennitData: systemHoldsSennitData,
      systemHoldsOthersText: systemHoldsOthersText,
    );
    if (answer != null) return answer;
  }
  return askCompanion(
    baseUrl: endpoint.baseUrl,
    model: endpoint.model,
    apiKey: endpoint.apiKey,
    system: system,
    conversation: conversation,
    systemHoldsSennitData: systemHoldsSennitData,
    systemHoldsOthersText: systemHoldsOthersText,
    task: task,
    background: background,
    budget: endpoint.budget,
    client: ref.read(companionAiClientProvider),
  );
}

/// The companion; `main` plans it at launch and on resume.
final companionServiceProvider = Provider<CompanionService>((ref) {
  late final CompanionService service;
  service = CompanionService(
    store: storesOrNull(ref)?.settings,
    enabled: () => companionOnNow(ref),
    write: (conversation, {task, background = false}) => writeCompanionMessage(
      ref,
      service,
      conversation,
      task: task,
      background: background,
    ),
    notices: ref.watch(companionNoticesProvider),
    words: () {
      final l10n = weftPlatformL10n();
      return (
        defaultName: l10n.companionDefaultName,
        intro: l10n.companionIntro,
        noticeTitle: l10n.companionNoticeTitle,
        hiddenBody: l10n.companionNoticeHidden,
      );
    },
    // Sennit AI's free requests never answer what nobody waits for: there
    // the companion only answers.
    mayReachOut: () => !ref.read(aiAbilitiesProvider).freeRequests,
    showPreviews: () => ref.read(notificationPolicyProvider).showPreviews,
    stopTools: () => ref.read(companionToolDeskProvider).stop(),
    // Sennit Web shows the phone's inbox; the phone keeps the companion.
    active: !kRemoteClient,
  );
  ref.onDispose(service.dispose);
  return service;
});

/// What the companion's chat and settings show, rebuilt on every change.
class CompanionStateNotifier extends Notifier<CompanionSnapshot> {
  @override
  CompanionSnapshot build() {
    final service = ref.watch(companionServiceProvider);
    final sub = service.changes.listen((_) => state = service.snapshot);
    ref.onDispose(sub.cancel);
    return service.snapshot;
  }
}

final companionStateProvider =
    NotifierProvider<CompanionStateNotifier, CompanionSnapshot>(
      CompanionStateNotifier.new,
    );

/// What follows a restored backup: the settings are read again, and so is the
/// companion's conversation. Call the result once the restore is through; what
/// it needs is taken from [ref] now, as the screen may be gone by then.
Future<void> Function() reloadAfterRestore(WidgetRef ref) {
  final revision = ref.read(settingsRevisionProvider.notifier);
  final companion = ref.read(companionServiceProvider);
  final container = ProviderScope.containerOf(ref.context, listen: false);
  return () async {
    revision.bump();
    // The archive may have brought scheduled messages, which then wait for
    // the user.
    container.invalidate(messageSchedulerProvider);
    await companion.restored();
  };
}

/// Turns the companion on or off, and lets it introduce itself or take back
/// what it prepared.
void setCompanionOn(WidgetRef ref, {required bool on}) {
  AiFeatureSwitch.companion.write(ref.read(storesProvider).settings, on: on);
  ref.read(settingsRevisionProvider.notifier).bump();
  unawaited(ref.read(companionServiceProvider).switched());
}
