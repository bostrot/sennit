/// The AI settings hub, and the "copy from" action on the own-server screen.
///
/// Two claims. The first is that every AI setting is reachable from one row on
/// the settings list, and from nowhere else on it, and that the screen it
/// opens leads with where the AI runs and then to everything else. The second
/// is about what "copy"
/// copies: the address and the key, the *stored* key when nothing has been
/// typed, and never the model, which is the one field that differs between an
/// embedding, a speech and a chat endpoint on the same server.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/advanced_settings.dart';
import 'package:weft/app/ai_sources.dart';
import 'package:weft/app/llm_settings.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/ai_advanced_screen.dart';
import 'package:weft/features/settings/ai_features_screen.dart';
import 'package:weft/features/settings/ai_privacy_screen.dart';
import 'package:weft/features/settings/ai_screen.dart';
import 'package:weft/features/settings/auto_reply_screen.dart';
import 'package:weft/features/settings/endpoints_screen.dart';
import 'package:weft/features/settings/models_screen.dart';
import 'package:weft/features/settings/on_device_model_panel.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/services/ai/on_device/on_device_models.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_model_installer.dart';
import 'support/golden_harness.dart';
import 'support/settings_pages.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));

  // Tall, because both screens are lazy lists: a row that was never built is
  // indistinguishable from a row that is not there.
  const tall = Size(500, 2600);

  TextField field(WidgetTester tester, String label, {int index = 0}) => tester
      .widgetList<TextField>(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label,
        ),
      )
      .elementAt(index);

  group('AI settings hub', () {
    testWidgets('settings has one AI row, which leads to every AI screen', (
      tester,
    ) async {
      await pumpWeft(
        tester,
        const SettingsScreen(),
        size: tall,
        stores: WeftStores.inMemory(),
        modelInstaller: FakeModelInstaller(),
      );

      expect(find.text(en.settingsAiTitle), findsOneWidget);
      expect(find.text(en.settingsEndpointsTitle), findsNothing);
      expect(find.text(en.settingsModelsTitle), findsNothing);
      expect(find.text(en.settingsAutoReplyTitle), findsNothing);

      await tester.tap(find.text(en.settingsAiTitle));
      await tester.pumpAndSettle();
      expect(find.byType(AiSettingsScreen), findsOneWidget);
      expect(find.text(en.aiWhereTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-advanced')), findsNothing);
      await unfold(tester, AdvancedArea.ai);

      final doors = <Key, Type>{
        const ValueKey('ai-set-up-server'): EndpointsScreen,
        const ValueKey('ai-advanced'): AiAdvancedScreen,
        const ValueKey('ai-auto-reply'): AutoReplyScreen,
        const ValueKey('ai-features'): AiFeaturesScreen,
        const ValueKey('ai-privacy'): AiPrivacyScreen,
      };
      for (final door in doors.entries) {
        await tester.tap(find.byKey(door.key));
        await tester.pumpAndSettle();
        expect(find.byType(door.value), findsOneWidget, reason: '${door.key}');
        await tester.pageBack();
        await tester.pumpAndSettle();
      }

      // AI features leads on to the screens that used to sit on the hub.
      await tester.tap(find.byKey(const ValueKey('ai-features')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-feature-autoReply')));
      await tester.pumpAndSettle();
      expect(find.byType(AutoReplyScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      // The models screen polls its installer, so it never settles.
      await tester.tap(find.byKey(const ValueKey('ai-manage-models')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(ModelsScreen), findsOneWidget);
    });

    testWidgets('picking a card makes it the main choice', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.llmBaseUrl, 'http://nas.local:11434/v1')
        ..setString(WeftSettings.llmModel, 'llama3.2')
        ..setString(WeftSettings.onDeviceLlmModel, 'bonsai-8b-q1');
      await pumpWeft(
        tester,
        const AiSettingsScreen(),
        size: tall,
        stores: stores,
        sennitAi: true,
        modelInstaller: FakeModelInstaller(),
      );

      // Read from the settings from before: the device's model was in use.
      expect(aiMainSourceChosen(stores.settings), isFalse);
      expect(
        find.text(
          en.aiSourceModelStatus(
            'Bonsai 8B',
            modelSizeLabel(
              OnDeviceLlmSpec.byId('bonsai-8b-q1')!.model.totalBytes,
            ),
          ),
        ),
        findsOneWidget,
      );
      expect(find.text(en.aiSourceServerStatus('nas.local')), findsOneWidget);

      await tester.tap(find.text(en.aiSourceServerTitle));
      await tester.pumpAndSettle();
      expect(stores.settings.getString(WeftSettings.aiSource), 'server');
      // Set up already: no detour to the server's fields.
      expect(find.byType(EndpointsScreen), findsNothing);
      expect(
        llmEndpointOf(stores.settings).baseUrl,
        'http://nas.local:11434/v1',
      );

      await tester.tap(find.text(en.endpointsLlmProviderSennitAi));
      await tester.pumpAndSettle();
      expect(stores.settings.getString(WeftSettings.aiSource), 'sennit_ai');
      expect(find.text(en.aiSourceNotSubscribed), findsOneWidget);
    });

    testWidgets('a card with nothing set up opens where it is set up', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      await pumpWeft(
        tester,
        const AiSettingsScreen(),
        size: tall,
        stores: stores,
        modelInstaller: FakeModelInstaller(),
      );
      expect(find.text(en.aiSourceServerNotSet), findsOneWidget);

      await tester.tap(find.text(en.endpointsLlmProviderOnDevice));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(ModelsScreen), findsOneWidget);
      expect(stores.settings.getString(WeftSettings.aiSource), 'on_device');
    });

    testWidgets('Advanced sets one feature apart, and back', (tester) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.embeddingLocalModel, 'minilm-l6-v2')
        ..setBool(WeftSettings.embeddingEnabled, value: true);
      await pumpWeft(
        tester,
        const AiAdvancedScreen(),
        size: tall,
        stores: stores,
        modelInstaller: FakeModelInstaller(),
      );
      expect(
        find.text(en.aiAutomatic(en.endpointsLlmProviderOnDevice)),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('ai-search-server')));
      await tester.pump();
      expect(stores.settings.getString(WeftSettings.aiSourceSearch), 'server');
      expect(
        aiEffectiveSourceOf(stores.settings, AiCapability.search),
        AiSource.server,
      );

      // Voice on a server that is switched off says how to fix it.
      await tester.tap(find.byKey(const ValueKey('ai-voice-server')));
      await tester.pump();
      expect(find.text(en.aiNeedsServer), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ai-search-default')));
      await tester.pump();
      expect(stores.settings.getString(WeftSettings.aiSourceSearch), isNull);
    });
  });

  group('copying an endpoint', () {
    Future<WeftStores> pumpEndpoints(WidgetTester tester) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setBool(WeftSettings.embeddingEnabled, value: true)
        ..setBool(WeftSettings.transcriptionEnabled, value: true)
        ..setString(WeftSettings.llmBaseUrl, 'http://nas.local:11434/v1')
        ..setString(WeftSettings.llmModel, 'llama3.2')
        ..setString(WeftSettings.embeddingModel, 'nomic-embed-text');
      await pumpWeft(
        tester,
        const EndpointsScreen(),
        size: tall,
        stores: stores,
      );
      return stores;
    }

    Future<void> copyInto(
      WidgetTester tester,
      String target,
      String source,
    ) async {
      await tester.tap(find.byKey(ValueKey('copy-into-$target')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, source));
      await tester.pumpAndSettle();
    }

    testWidgets('fills the address and the stored key, and leaves the model', (
      tester,
    ) async {
      final stores = await pumpEndpoints(tester);
      // In memory only — the keychain's method channel never answers here.
      stores.llmApiKey = 'sk-stored';

      await copyInto(tester, 'embeddings', en.endpointsLlmTitle);

      // Section order on screen: LLM, embeddings, transcription.
      expect(
        field(tester, en.settingsBaseUrlField, index: 1).controller!.text,
        'http://nas.local:11434/v1',
      );
      expect(
        field(tester, en.settingsApiKeyField, index: 1).controller!.text,
        'sk-stored',
      );
      expect(
        field(tester, en.settingsModelField, index: 1).controller!.text,
        'nomic-embed-text',
      );
      // Transcription was not the target and is untouched.
      expect(
        field(tester, en.settingsBaseUrlField, index: 2).controller!.text,
        isEmpty,
      );
    });

    testWidgets('a typed key wins over the stored one', (tester) async {
      final stores = await pumpEndpoints(tester);
      stores.llmApiKey = 'sk-stored';

      await tester.enterText(
        find.byWidget(field(tester, en.settingsApiKeyField)),
        'sk-typed',
      );
      await copyInto(tester, 'transcription', en.endpointsLlmTitle);

      expect(
        field(tester, en.settingsApiKeyField, index: 2).controller!.text,
        'sk-typed',
      );
    });

    testWidgets('a source without a key leaves the target key alone', (
      tester,
    ) async {
      await pumpEndpoints(tester);

      await tester.enterText(
        find.byWidget(field(tester, en.settingsApiKeyField, index: 1)),
        'sk-mine',
      );
      await copyInto(tester, 'embeddings', en.endpointsLlmTitle);

      expect(
        field(tester, en.settingsBaseUrlField, index: 1).controller!.text,
        'http://nas.local:11434/v1',
      );
      expect(
        field(tester, en.settingsApiKeyField, index: 1).controller!.text,
        'sk-mine',
      );
    });

    testWidgets('an endpoint is never offered as its own source', (
      tester,
    ) async {
      await pumpEndpoints(tester);

      await tester.tap(find.byKey(const ValueKey('copy-into-llm')));
      await tester.pumpAndSettle();

      expect(
        find.widgetWithText(MenuItemButton, en.endpointsLlmTitle),
        findsNothing,
      );
      expect(
        find.widgetWithText(MenuItemButton, en.endpointsEmbeddingsTitle),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(MenuItemButton, en.endpointsTranscriptionTitle),
        findsOneWidget,
      );
    });
  });

  group('on-device models', () {
    Future<WeftStores> pumpEndpointsWith(
      WidgetTester tester,
      void Function(SettingsStore settings) setUp,
    ) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.llmBaseUrl, 'http://nas.local:11434/v1')
        ..setString(WeftSettings.llmModel, 'llama3.2');
      setUp(stores.settings);
      await pumpWeft(
        tester,
        const EndpointsScreen(),
        size: tall,
        stores: stores,
        modelInstaller: FakeModelInstaller(),
      );
      return stores;
    }

    Future<WeftStores> pumpModels(
      WidgetTester tester, {
      Set<String> installed = const {},
      Set<String> partial = const {},
      void Function(SettingsStore settings)? setUp,
    }) async {
      final stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.llmBaseUrl, 'http://nas.local:11434/v1')
        ..setString(WeftSettings.llmModel, 'llama3.2');
      setUp?.call(stores.settings);
      await pumpWeft(
        tester,
        const ModelsScreen(),
        size: tall,
        stores: stores,
        modelInstaller: FakeModelInstaller(
          installed: installed,
          partial: partial,
        ),
      );
      return stores;
    }

    testWidgets('the voice models: one suggested, Whisper Base only where it '
        'is installed', (tester) async {
      await pumpModels(
        tester,
        setUp: (s) => s.setString(WeftSettings.transcriptionLanguage, 'hi'),
      );
      expect(find.text(en.modelsRecommended), findsOneWidget);
      expect(find.text(en.modelsWhisperSmallDescription), findsOneWidget);
      expect(find.text('Whisper Base (voice)'), findsNothing);
      final small = find.ancestor(
        of: find.text('Whisper Small (voice)'),
        matching: find.byType(ModelCard),
      );
      expect(
        find.descendant(of: small, matching: find.text(en.modelsRecommended)),
        findsOneWidget,
      );
    });

    testWidgets('Whisper Base stays for whoever uses it', (tester) async {
      final stores = await pumpModels(
        tester,
        installed: {'whisper-base-q5'},
        setUp: (s) => s.setString(
          WeftSettings.transcriptionLocalModel,
          'whisper-base-q5',
        ),
      );
      expect(find.text('Whisper Base (voice)'), findsOneWidget);
      expect(
        stores.settings.getString(WeftSettings.transcriptionLocalModel),
        'whisper-base-q5',
      );
    });

    testWidgets('a half finished Whisper Base can be deleted', (tester) async {
      await pumpModels(tester, partial: {'whisper-base-q5'});
      final base = find.ancestor(
        of: find.text('Whisper Base (voice)'),
        matching: find.byType(ModelCard),
      );
      expect(base, findsOneWidget);
      expect(
        find.descendant(of: base, matching: find.text(en.modelsDownload)),
        findsOneWidget,
      );
      // Only the one with something to delete.
      expect(find.text(en.commonDelete), findsOneWidget);
      await tester.tap(
        find.descendant(of: base, matching: find.text(en.commonDelete)),
      );
      await tester.pump();
      expect(find.text(en.commonDelete), findsNothing);
      expect(find.text('Whisper Base (voice)'), findsNothing);
    });

    testWidgets('the own-server screen is only the server', (tester) async {
      final stores = await pumpEndpointsWith(
        tester,
        (s) => s.setString(WeftSettings.onDeviceLlmModel, 'bonsai-8b-q1'),
      );
      // No model list and no server-or-device switch here any more.
      expect(find.byType(OnDeviceModelPanel), findsNothing);
      expect(find.text('Bonsai 8B'), findsNothing);
      expect(find.text(en.aiSourceServerTitle), findsOneWidget);
      expect(find.text('http://nas.local:11434/v1'), findsOneWidget);

      // Save leaves the device's model, and the choice, as they were.
      await tester.tap(find.text(en.commonSave));
      await tester.pump();
      expect(
        stores.settings.getString(WeftSettings.onDeviceLlmModel),
        'bonsai-8b-q1',
      );
      expect(aiMainSourceChosen(stores.settings), isFalse);
      expect(llmEndpointOf(stores.settings).baseUrl, kOnDeviceLlmBaseUrl);
    });

    testWidgets(
      'local models lists every chat model with its size and memory',
      (tester) async {
        await pumpModels(tester);
        expect(find.text(en.modelsChatSection), findsOneWidget);
        expect(find.text(en.modelsSearchVoiceSection), findsOneWidget);
        for (final spec in OnDeviceLlmSpec.all) {
          expect(find.text(spec.model.displayName), findsOneWidget);
          expect(
            find.text(
              en.modelsMemoryNeed(modelSizeLabel(spec.model.memoryBytes)),
            ),
            findsOneWidget,
          );
        }
        expect(find.text(en.endpointsOnDeviceMobileDataTitle), findsOneWidget);
        // Nothing installed: nothing to switch on, size or time.
        expect(find.text(en.modelsUseForAiTitle), findsNothing);
        expect(find.byKey(const ValueKey('on-device-context')), findsNothing);
      },
    );

    testWidgets('switching a model on uses it, and saves its window', (
      tester,
    ) async {
      final stores = await pumpModels(
        tester,
        installed: {'bonsai-8b-q1', 'ternary-bonsai-2-2b-q2'},
      );
      await tester.tap(
        find.byKey(const ValueKey('use-ternary-bonsai-2-2b-q2')),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('on-device-context')),
        '2048',
      );
      await tester.pump();

      final settings = stores.settings;
      expect(
        settings.getString(WeftSettings.onDeviceLlmModel),
        'ternary-bonsai-2-2b-q2',
      );
      expect(
        settings.getString(WeftSettings.llmBaseUrl),
        'http://nas.local:11434/v1',
      );
      final limits = llmModelSettingsOf(
        settings,
        baseUrl: kOnDeviceLlmBaseUrl,
        model: 'ternary-bonsai-2-2b-q2',
      );
      expect(limits.contextTokens, 2048);
      expect(limits.detectedFrom, 'on-device');
      expect(limits.detectedContextTokens, greaterThanOrEqualTo(1024));
      expect(llmEndpointOf(settings).baseUrl, kOnDeviceLlmBaseUrl);

      // One at a time: the other one takes over.
      await tester.tap(find.byKey(const ValueKey('use-bonsai-8b-q1')));
      await tester.pump();
      expect(settings.getString(WeftSettings.onDeviceLlmModel), 'bonsai-8b-q1');

      await tester.tap(find.byKey(const ValueKey('on-device-mobile-data')));
      await tester.pump();
      expect(settings.getBool(WeftSettings.onDeviceLlmMobileData), isTrue);
    });

    testWidgets('switching the model off, or deleting it, hands back to the '
        'server', (tester) async {
      final stores = await pumpModels(
        tester,
        installed: {'bonsai-8b-q1'},
        setUp: (s) =>
            s.setString(WeftSettings.onDeviceLlmModel, 'bonsai-8b-q1'),
      );
      await tester.tap(find.byKey(const ValueKey('use-bonsai-8b-q1')));
      await tester.pump();
      expect(stores.settings.getString(WeftSettings.onDeviceLlmModel), '');
      expect(
        llmEndpointOf(stores.settings).baseUrl,
        'http://nas.local:11434/v1',
      );

      await tester.tap(find.byKey(const ValueKey('use-bonsai-8b-q1')));
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('model-bonsai-8b-q1')),
          matching: find.text(en.commonDelete),
        ),
      );
      await tester.pump();
      expect(stores.settings.getString(WeftSettings.onDeviceLlmModel), '');
    });
  });
}
