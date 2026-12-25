/// Where the AI runs: the main choice, the per-feature overrides, and what
/// the settings from before there was a choice amount to.
///
/// The claim that matters most is the migration: a user who never opens the
/// new screen gets exactly what they had — the same chat endpoint, and search
/// and voice messages on the same source — because nothing is rewritten and
/// an absent choice is read the old way.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/ai_sources.dart';
import 'package:weft/app/billing_providers.dart'
    show kSennitAiSubscriptionSetting;
import 'package:weft/app/llm_settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/ai/on_device/on_device_models.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_store/weft_store.dart';

const _gateway = 'https://ai.example.org/v1';
const _server = 'http://nas.local:11434/v1';

void main() {
  late WeftStores stores;
  late SettingsStore settings;

  setUp(() {
    stores = WeftStores.inMemory();
    settings = stores.settings
      ..setString(WeftSettings.llmBaseUrl, _server)
      ..setString(WeftSettings.llmModel, 'llama3.2');
  });
  tearDown(() => stores.dispose());

  ({String baseUrl, String model}) chat() =>
      llmEndpointOf(settings, sennitAiEnabled: true, sennitAiBaseUrl: _gateway);

  AiSource main() => aiMainSourceOf(settings, sennitAiEnabled: true);

  AiSource effective(AiCapability capability) =>
      aiEffectiveSourceOf(settings, capability, sennitAiEnabled: true);

  void subscribe() => settings.setJson(
    kSennitAiSubscriptionSetting,
    ProOwnership(
      productId: ProProduct.sennitAiMonthly.id,
      confirmedAt: DateTime.now(),
    ).toJson(),
  );

  final device = OnDeviceLlmSpec.ternaryBonsai2b;

  group('settings from before the choice', () {
    test('a server alone stays the server', () {
      expect(main(), AiSource.server);
      expect(aiMainSourceChosen(settings), isFalse);
      expect(chat(), (baseUrl: _server, model: 'llama3.2'));
    });

    test('Sennit AI switched on is Sennit AI', () {
      settings.setBool(WeftSettings.sennitAi, value: true);
      expect(main(), AiSource.sennitAi);
      expect(sennitAiSelected(settings, enabled: true), isTrue);
      // Not subscribed: nothing, and never the own server instead.
      expect(chat(), (baseUrl: '', model: ''));
    });

    test('a model picked on the device is the device', () {
      settings.setString(WeftSettings.onDeviceLlmModel, device.id);
      expect(main(), AiSource.onDevice);
      expect(chat(), (baseUrl: kOnDeviceLlmBaseUrl, model: device.id));
    });

    test('Sennit AI in a build without it is read as if it was off', () {
      settings
        ..setBool(WeftSettings.sennitAi, value: true)
        ..setString(WeftSettings.aiSource, AiSource.sennitAi.id);
      expect(aiMainSourceOf(settings, sennitAiEnabled: false), AiSource.server);
      expect(llmEndpointOf(settings, sennitAiEnabled: false).baseUrl, _server);
    });

    for (final capability in [AiCapability.search, AiCapability.voice]) {
      final (local, enabled, model) = capability == AiCapability.search
          ? (
              WeftSettings.embeddingLocalModel,
              WeftSettings.embeddingEnabled,
              'minilm-l6-v2',
            )
          : (
              WeftSettings.transcriptionLocalModel,
              WeftSettings.transcriptionEnabled,
              'whisper-base-q5',
            );

      test('${capability.name}: the device model first, then the server', () {
        expect(effective(capability), AiSource.off);
        settings.setBool(enabled, value: true);
        expect(effective(capability), AiSource.server);
        settings.setString(local, model);
        expect(effective(capability), AiSource.onDevice);
        expect(aiSourcesOf(settings, capability), [
          AiSource.onDevice,
          AiSource.server,
        ]);
      });
    }
  });

  group('the main choice', () {
    test('applies to replies, and to search where it can', () {
      settings
        ..setString(WeftSettings.embeddingLocalModel, 'minilm-l6-v2')
        ..setBool(WeftSettings.embeddingEnabled, value: true);

      setAiMainSource(settings, AiSource.server);
      expect(aiMainSourceChosen(settings), isTrue);
      expect(chat().baseUrl, _server);
      expect(effective(AiCapability.search), AiSource.server);

      // A search model the user downloaded stays in use.
      setAiMainSource(settings, AiSource.sennitAi);
      subscribe();
      expect(chat(), (baseUrl: _gateway, model: SennitAi.chatModel));
      expect(effective(AiCapability.search), AiSource.onDevice);
    });

    test('the device with no model on it is nothing, not the server', () {
      setAiMainSource(settings, AiSource.onDevice);
      expect(chat(), (baseUrl: '', model: ''));
    });

    test('a picked device model does not take over the server', () {
      settings.setString(WeftSettings.onDeviceLlmModel, device.id);
      setAiMainSource(settings, AiSource.server);
      expect(chat().baseUrl, _server);
    });
  });

  group('overrides', () {
    test('replies can run apart from the main choice', () {
      settings.setString(WeftSettings.onDeviceLlmModel, device.id);
      setAiMainSource(settings, AiSource.sennitAi);
      setAiOverride(settings, AiCapability.chat, AiSource.onDevice);
      expect(chat(), (baseUrl: kOnDeviceLlmBaseUrl, model: device.id));
      expect(sennitAiSelected(settings, enabled: true), isFalse);

      setAiOverride(settings, AiCapability.chat, null);
      expect(sennitAiSelected(settings, enabled: true), isTrue);
    });

    test('search set to one source uses only that one', () {
      settings
        ..setString(WeftSettings.embeddingLocalModel, 'minilm-l6-v2')
        ..setBool(WeftSettings.embeddingEnabled, value: true);
      setAiOverride(settings, AiCapability.search, AiSource.server);
      expect(effective(AiCapability.search), AiSource.server);
      expect(
        aiEffectiveSourceOf(
          settings,
          AiCapability.search,
          sennitAiEnabled: true,
          automatic: true,
        ),
        AiSource.onDevice,
      );

      setAiOverride(settings, AiCapability.search, AiSource.off);
      expect(effective(AiCapability.search), AiSource.off);
    });

    test('a source that is not set up is off, not the other one', () {
      settings.setString(
        WeftSettings.transcriptionLocalModel,
        'whisper-base-q5',
      );
      setAiOverride(settings, AiCapability.voice, AiSource.server);
      expect(effective(AiCapability.voice), AiSource.off);
    });

    test('Sennit AI is offered for search, never for voice messages', () {
      expect(
        aiSourcesFor(AiCapability.search, sennitAiEnabled: true),
        contains(AiSource.sennitAi),
      );
      expect(
        aiSourcesFor(AiCapability.search, sennitAiEnabled: false),
        isNot(contains(AiSource.sennitAi)),
      );
      expect(
        aiSourcesFor(AiCapability.voice, sennitAiEnabled: true),
        isNot(contains(AiSource.sennitAi)),
      );
      settings.setString(WeftSettings.aiSourceVoice, AiSource.sennitAi.id);
      expect(
        aiOverrideOf(settings, AiCapability.voice, sennitAiEnabled: true),
        isNull,
      );
    });
  });
}
