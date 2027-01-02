import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/build_info.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/debug_log_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/settings/settings_search.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/diagnostics/debug_report.dart';

import 'support/golden_harness.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));

  test('the header names the build and device, and nothing personal', () {
    final header = debugReportHeader(
      facts: const DeviceFacts(
        model: 'Google Pixel 8',
        os: 'Android 15 (API 35)',
        build: '1664',
      ),
      locale: 'de-DE',
      edition: SennitEdition.store,
      now: DateTime.utc(2026, 12, 13, 20),
      build: const BuildInfo(tag: 'v1.0.34', mode: 'release'),
    );
    expect(header, contains('App version: '));
    expect(header, contains('(1664)'));
    expect(header, contains('Edition: store'));
    expect(header, contains('OS: Android 15 (API 35)'));
    expect(header, contains('Device: Google Pixel 8'));
    expect(header, contains('Locale: de-DE'));
    expect(header, contains('Created: 2026-12-13T20:00:00.000Z'));
  });

  testWidgets('the screen explains, previews and offers to share', (
    tester,
  ) async {
    await pumpWeft(
      tester,
      DebugLogScreen(load: () async => 'Sennit debug log\nline two'),
      size: const Size(500, 900),
      stores: WeftStores.inMemory(),
    );
    await tester.pumpAndSettle();
    expect(find.text(en.settingsReportTitle), findsOneWidget);
    expect(find.textContaining(en.debugLogExplanation), findsOneWidget);
    expect(find.text('Sennit debug log\nline two'), findsOneWidget);
    final share = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text(en.debugLogShare),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );
    expect(share.onPressed, isNotNull);
  });

  testWidgets('settings search finds it', (tester) async {
    await pumpWeft(
      tester,
      const SettingsScreen(),
      size: const Size(500, 2400),
      stores: WeftStores.inMemory(),
    );
    await tester.enterText(find.byType(SettingsSearchField), 'debug log');
    await tester.pumpAndSettle();
    expect(find.text(en.settingsReportTitle), findsOneWidget);
  });
}
