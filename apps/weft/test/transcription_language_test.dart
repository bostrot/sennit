/// The spoken-language setting, under AI → Advanced → Voice messages.
///
/// Cohere Transcribe cannot detect the language, and an endpoint serving it
/// reads "no language" as English: German voice notes came back as English
/// text. The fix is a place to say which language is spoken, and these tests
/// pin that it reaches the setting the transcription service sends — and that
/// "detect" removes it again rather than storing an empty code. The screen
/// saves as it goes.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/transcription_service.dart';
import 'package:weft/features/settings/ai_advanced_screen.dart';
import 'package:weft/services/transcription/transcription_languages.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  const tall = Size(500, 2400);
  const dropdown = ValueKey('transcription-language');

  Future<void> openAdvanced(WidgetTester tester, WeftStores stores) async {
    await pumpWeft(
      tester,
      const AiAdvancedScreen(),
      size: tall,
      stores: stores,
    );
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(dropdown));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  testWidgets('detects by default, and a picked language is saved', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    stores.settings.setBool(WeftSettings.transcriptionEnabled, value: true);
    await openAdvanced(tester, stores);

    expect(find.text(en.endpointsTranscriptionLanguageDetect), findsOneWidget);

    await pick(tester, kTranscriptionLanguages['de']!);

    expect(stores.settings.getString(WeftSettings.transcriptionLanguage), 'de');
  });

  testWidgets('switching back to detect removes the stored language', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    stores.settings.setString(WeftSettings.transcriptionLanguage, 'de');
    await openAdvanced(tester, stores);

    expect(find.text(kTranscriptionLanguages['de']!), findsOneWidget);

    await pick(tester, en.endpointsTranscriptionLanguageDetect);

    expect(
      stores.settings.getString(WeftSettings.transcriptionLanguage),
      isNull,
    );
  });

  testWidgets('is offered without a transcription endpoint switched on', (
    tester,
  ) async {
    // An on-device model reads the same setting, with no endpoint at all.
    final stores = WeftStores.inMemory();
    await openAdvanced(tester, stores);

    expect(find.byKey(dropdown), findsOneWidget);
  });

  testWidgets('a stored code the list does not know stays selected', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    stores.settings.setString(WeftSettings.transcriptionLanguage, 'sv');
    await openAdvanced(tester, stores);

    expect(find.text('sv'), findsOneWidget);

    expect(stores.settings.getString(WeftSettings.transcriptionLanguage), 'sv');
  });

  testWidgets('"automatically" is here, whichever source transcribes', (
    tester,
  ) async {
    // On-device only: the switch used to sit under the server's address.
    final stores = WeftStores.inMemory();
    await openAdvanced(tester, stores);

    final auto = find.byKey(const ValueKey('transcription-auto'));
    await tester.ensureVisible(auto);
    await tester.tap(auto);
    await tester.pumpAndSettle();

    expect(stores.settings.getBool(WeftSettings.transcriptionAutoRun), isTrue);
  });

  testWidgets('a network switched off is kept from transcription', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    await openAdvanced(tester, stores);

    final row = find.widgetWithText(SwitchListTile, ChatNetwork.whatsapp.label);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(transcriptionExcludedNetworks(stores.settings), {
      ChatNetwork.whatsapp.id,
    });
  });
}
