/// The AI settings hub, and the "copy from" action on the endpoints screen.
///
/// Two claims. The first is that every AI setting is reachable from one row on
/// the settings list, and from nowhere else on it — three rows that each held a
/// third of the answer is what this replaced. The second is about what "copy"
/// copies: the address and the key, the *stored* key when nothing has been
/// typed, and never the model, which is the one field that differs between an
/// embedding, a speech and a chat endpoint on the same server.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/llm_settings.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/ai_screen.dart';
import 'package:weft/features/settings/auto_reply_screen.dart';
import 'package:weft/features/settings/endpoints_screen.dart';
import 'package:weft/features/settings/models_screen.dart';
import 'package:weft/features/settings/on_device_model_panel.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/services/ai/on_device/on_device_models.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_model_installer.dart';
import 'support/golden_harness.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));

  // Tall, because both screens are lazy lists: a row that was never built is
  // indistinguishable from a row that is not there.
  const tall = Size(500, 2400);

  TextField field(WidgetTester tester, String label, {int index = 0}) => tester
      .widgetList<TextField>(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label,
        ),
      )
      .elementAt(index);

  group('AI settings hub', () {
    testWidgets('settings has one AI row, which leads to all three screens', (
      tester,
    ) async {
      await pumpWeft(
        tester,
        const SettingsScreen(),
        size: tall,
        stores: WeftStores.inMemory(),
      );

      expect(find.text(en.settingsAiTitle), findsOneWidget);
      expect(find.text(en.settingsEndpointsTitle), findsNothing);
      expect(find.text(en.settingsModelsTitle), findsNothing);
      expect(find.text(en.settingsAutoReplyTitle), findsNothing);

      await tester.tap(find.text(en.settingsAiTitle));
      await tester.pumpAndSettle();
      expect(find.byType(AiSettingsScreen), findsOneWidget);

      final doors = <String, Type>{
        en.settingsEndpointsTitle: EndpointsScreen,
        en.settingsAutoReplyTitle: AutoReplyScreen,
      };
      for (final door in doors.entries) {
        await tester.tap(find.text(door.key));
        await tester.pumpAndSettle();
        expect(find.byType(door.value), findsOneWidget, reason: door.key);
        await tester.pageBack();
        await tester.pumpAndSettle();
      }

      // The models screen polls its installer, so it never settles.
      await tester.tap(find.text(en.settingsModelsTitle));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(ModelsScreen), findsOneWidget);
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

      // Section order on screen: embeddings, transcription, LLM.
      expect(
        field(tester, en.settingsBaseUrlField).controller!.text,
        'http://nas.local:11434/v1',
      );
      expect(
        field(tester, en.settingsApiKeyField).controller!.text,
        'sk-stored',
      );
      expect(
        field(tester, en.settingsModelField).controller!.text,
        'nomic-embed-text',
      );
      // Transcription was not the target and is untouched.
      expect(
        field(tester, en.settingsBaseUrlField, index: 1).controller!.text,
        isEmpty,
      );
    });

    testWidgets('a typed key wins over the stored one', (tester) async {
      final stores = await pumpEndpoints(tester);
      stores.llmApiKey = 'sk-stored';

      await tester.enterText(
        find.byWidget(field(tester, en.settingsApiKeyField, index: 2)),
        'sk-typed',
      );
      await copyInto(tester, 'transcription', en.endpointsLlmTitle);

      expect(
        field(tester, en.settingsApiKeyField, index: 1).controller!.text,
        'sk-typed',
      );
    });

    testWidgets('a source without a key leaves the target key alone', (
      tester,
    ) async {
      await pumpEndpoints(tester);

      await tester.enterText(
        find.byWidget(field(tester, en.settingsApiKeyField)),
        'sk-mine',
      );
      await copyInto(tester, 'embeddings', en.endpointsLlmTitle);

      expect(
        field(tester, en.settingsBaseUrlField).controller!.text,
        'http://nas.local:11434/v1',
      );
      expect(field(tester, en.settingsApiKeyField).controller!.text, 'sk-mine');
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
        modelInstaller: FakeModelInstaller(installed: installed),
      );
      return stores;
    }

    testWidgets('the endpoints screen keeps the server and points to models', (
      tester,
    ) async {
      await pumpEndpointsWith(tester, (_) {});
      // No model list and no server-or-device switch here any more.
      expect(find.byType(OnDeviceModelPanel), findsNothing);
      expect(find.text('Bonsai 8B'), findsNothing);
      expect(find.text('http://nas.local:11434/v1'), findsOneWidget);
      expect(
        find.text(en.endpointsOnDeviceOff(en.modelsTitle)),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('llm-on-device')));
      await tester.pumpAndSettle();
      expect(find.byType(ModelsScreen), findsOneWidget);
      expect(find.byType(OnDeviceModelPanel), findsOneWidget);
    });

    testWidgets('the endpoints screen says which device model is in use, '
        'and Save leaves it', (tester) async {
      final stores = await pumpEndpointsWith(
        tester,
        (s) => s.setString(WeftSettings.onDeviceLlmModel, 'bonsai-8b-q1'),
      );
      expect(find.text(en.endpointsOnDeviceInUse('Bonsai 8B')), findsOneWidget);
      // The server's address is still there to edit, not forgotten.
      expect(find.text('http://nas.local:11434/v1'), findsOneWidget);

      await tester.tap(find.text(en.commonSave));
      await tester.pump();
      expect(
        stores.settings.getString(WeftSettings.onDeviceLlmModel),
        'bonsai-8b-q1',
      );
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
