import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_store/weft_store.dart';

import '../services/ai/ai_binding.dart';
import '../services/ai/on_device/on_device_models.dart';
import '../services/billing/entitlements.dart';
import 'ai_sources.dart';
import 'billing_providers.dart'
    show
        kSennitAiSubscriptionSetting,
        proControllerProvider,
        sennitAiEnabledProvider;
import 'stores.dart';

/// The endpoint every AI feature asks: wherever chat replies run (see
/// [chatSourceOf]) — Sennit AI, the model on this device, or the configured
/// server.
///
/// Either may be empty — nothing configured — which every feature reads as
/// "stay dormant". Sennit AI picked without a live subscription, and without
/// the free requests the user turned on themselves ([sennitAiFreeOn]), is
/// empty too, never the user's own server: what was agreed to leave the
/// device for one provider does not quietly go to another. The device picked
/// with no model on it is empty for the same reason.
({String baseUrl, String model}) llmEndpointOf(
  SettingsStore settings, {
  bool sennitAiEnabled = SennitAi.enabled,
  String sennitAiBaseUrl = SennitAi.baseUrl,
}) {
  switch (chatSourceOf(settings, sennitAiEnabled: sennitAiEnabled)) {
    case AiSource.sennitAi:
      return sennitAiSubscribed(settings) || sennitAiFreeOn(settings)
          ? (baseUrl: sennitAiBaseUrl, model: SennitAi.chatModel)
          : (baseUrl: '', model: '');
    case AiSource.onDevice:
      final onDevice = onDeviceLlmModelOf(settings);
      return onDevice == null
          ? (baseUrl: '', model: '')
          : (baseUrl: kOnDeviceLlmBaseUrl, model: onDevice.id);
    case AiSource.server || AiSource.off:
      return (
        baseUrl: (settings.getString(WeftSettings.llmBaseUrl) ?? '').trim(),
        model: (settings.getString(WeftSettings.llmModel) ?? '').trim(),
      );
  }
}

/// Whether chat replies run on Sennit AI, in a build that offers it.
bool sennitAiSelected(
  SettingsStore settings, {
  bool enabled = SennitAi.enabled,
}) => chatSourceOf(settings, sennitAiEnabled: enabled) == AiSource.sennitAi;

/// Whether the store last confirmed a Sennit AI subscription recently enough
/// for it to count — the same record and grace the gates go by.
bool sennitAiSubscribed(SettingsStore settings, {DateTime? now}) =>
    ProOwnership.fromJson(
      settings.getJson(kSennitAiSubscriptionSetting),
    )?.isActive(now ?? DateTime.now()) ??
    false;

/// Whether the user turned on Sennit AI's free requests: the explicit step
/// that says what is sent where, after which the free key was stored.
bool sennitAiFreeOn(SettingsStore settings) =>
    settings.getBool(WeftSettings.sennitAiFree);

/// Whether chat replies run on Sennit AI's free requests: Sennit AI picked,
/// the free requests turned on, and no live subscription. Text only, and
/// nothing in the background (see `kSennitAiFreeOff`).
bool sennitAiOnFreeRequests(
  SettingsStore settings, {
  bool enabled = SennitAi.enabled,
}) =>
    sennitAiSelected(settings, enabled: enabled) &&
    !sennitAiSubscribed(settings) &&
    sennitAiFreeOn(settings);

/// The key sent with every AI request: the gateway's for Sennit AI — the
/// subscription's, or the free one — the user's own otherwise.
String? llmApiKeyOf(
  WeftStores stores, {
  bool sennitAiEnabled = SennitAi.enabled,
}) {
  if (!sennitAiSelected(stores.settings, enabled: sennitAiEnabled)) {
    return stores.llmApiKey;
  }
  return sennitAiSubscribed(stores.settings)
      ? stores.sennitAiKey
      : stores.sennitAiFreeKey;
}

/// Where pictures are described, their text read and their events found:
/// Sennit AI's vision model while it is the provider and subscribed (the
/// free requests are text only), the
/// user's own server when its model reads pictures — the server said so, or
/// the user did (see [LlmModelSettings.seesImages]) — and otherwise nowhere.
/// A self-hosted or on-device text model is never assumed to see: sent a
/// picture, it refuses the whole request.
({String baseUrl, String model})? visionEndpointOf(
  SettingsStore settings, {
  bool sennitAiEnabled = SennitAi.enabled,
  String sennitAiBaseUrl = SennitAi.baseUrl,
}) {
  switch (chatSourceOf(settings, sennitAiEnabled: sennitAiEnabled)) {
    case AiSource.sennitAi:
      return sennitAiSubscribed(settings)
          ? (baseUrl: sennitAiBaseUrl, model: SennitAi.visionModel)
          : null;
    case AiSource.onDevice:
      return null;
    case AiSource.server || AiSource.off:
      final (:baseUrl, :model) = llmEndpointOf(
        settings,
        sennitAiEnabled: sennitAiEnabled,
        sennitAiBaseUrl: sennitAiBaseUrl,
      );
      if (baseUrl.isEmpty || model.isEmpty) return null;
      return llmModelSettingsOf(
            settings,
            baseUrl: baseUrl,
            model: model,
          ).seesImages
          ? (baseUrl: baseUrl, model: model)
          : null;
  }
}

/// [visionEndpointOf] for the screens: rebuilt when the settings or the
/// subscription change. A provider so tests can hand one in.
final visionEndpointProvider = Provider<({String baseUrl, String model})?>((
  ref,
) {
  ref
    ..watch(settingsRevisionProvider)
    ..watch(proControllerProvider);
  final stores = storesOrNull(ref);
  if (stores == null) return null;
  return visionEndpointOf(
    stores.settings,
    sennitAiEnabled: ref.watch(sennitAiEnabledProvider),
  );
});

/// The chat model picked on this device, or null — none picked, or not one
/// this build can run. Whether the AI features use it is [chatSourceOf]'s
/// to say.
OnDeviceLlmSpec? onDeviceLlmModelOf(SettingsStore settings) {
  if (!onDeviceLlmSupported) return null;
  return OnDeviceLlmSpec.byId(
    settings.getString(WeftSettings.onDeviceLlmModel),
  );
}

/// What is stored for [model] at [baseUrl]: the user's numbers and what the
/// server reported.
LlmModelSettings llmModelSettingsOf(
  SettingsStore settings, {
  required String baseUrl,
  required String model,
}) {
  final all = settings.getJson(WeftSettings.llmModelLimits);
  return LlmModelSettings.fromJson(
    all?[LlmModelSettings.keyFor(baseUrl, model)],
  );
}

/// Stores [value] for [model] at [baseUrl], leaving every other model's as it
/// is.
void storeLlmModelSettings(
  SettingsStore settings, {
  required String baseUrl,
  required String model,
  required LlmModelSettings value,
}) {
  final all = {...?settings.getJson(WeftSettings.llmModelLimits)};
  final key = LlmModelSettings.keyFor(baseUrl, model);
  final json = value.toJson();
  if (json.isEmpty) {
    all.remove(key);
  } else {
    all[key] = json;
  }
  settings.setJson(WeftSettings.llmModelLimits, all);
}

/// [settings] with what [limits] says filled in as detected — or the detected
/// numbers cleared, when [limits] is null.
LlmModelSettings withDetected(LlmModelSettings settings, LlmLimits? limits) =>
    settings.copyWith(
      detectedContextTokens: () => limits?.contextTokens,
      detectedOutputTokens: () => limits?.outputTokens,
      detectedVision: () => limits?.vision,
      detectedFrom: () => limits?.from,
    );

/// The models whose limits were asked for this run, so a server that says
/// nothing is not asked again on every settings change.
final Set<String> _detectionTried = {};

/// Asks the configured server for its model's limits once per run, when
/// nothing was ever detected for it, and stores what it says.
///
/// In the background and best effort: until it answers, and when it never
/// does, the features run on the fallback window. Only the limits endpoints
/// are asked (see [detectLlmLimits]) — nothing about any chat.
void detectLlmLimitsInBackground(
  Ref ref, {
  required String baseUrl,
  required String model,
  String? apiKey,
}) {
  final key = LlmModelSettings.keyFor(baseUrl, model);
  if (!_detectionTried.add(key)) return;
  // Read now: [ref] belongs to a provider that rebuilds whenever a setting
  // changes, and may be gone by the time the server answers.
  final SettingsStore settings;
  try {
    settings = ref.read(storesProvider).settings;
  } on Object {
    _detectionTried.remove(key);
    return;
  }
  final revision = ref.read(settingsRevisionProvider.notifier);
  unawaited(() async {
    try {
      final llm = openLlmClient();
      final LlmLimits? limits;
      try {
        limits = await llm.detectLimits(
          baseUrl: baseUrl,
          model: model,
          apiKey: apiKey,
        );
      } finally {
        llm.close();
      }
      if (limits == null) return;
      final current = llmModelSettingsOf(
        settings,
        baseUrl: baseUrl,
        model: model,
      );
      final next = withDetected(current, limits);
      if (next == current) return;
      storeLlmModelSettings(
        settings,
        baseUrl: baseUrl,
        model: model,
        value: next,
      );
      revision.bump();
    } on Object catch (error) {
      debugPrint('weft: llm limits: ${error.runtimeType}');
    }
  }());
}
