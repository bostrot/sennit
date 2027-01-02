import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/advanced_settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/settings/settings_search.dart';
import 'package:weft_store/weft_store.dart';

import 'package:flutter/material.dart';

/// Turns "Show advanced settings" on, for a test about a row that is folded
/// away otherwise.
void showAdvanced(WeftStores stores) =>
    stores.settings.setBool(WeftSettings.showAdvanced, value: true);

/// Unfolds [area] by hand.
Future<void> unfold(WidgetTester tester, AdvancedArea area) async {
  final fold = find.byKey(ValueKey('settings-advanced-${area.name}'));
  await tester.ensureVisible(fold);
  await tester.pumpAndSettle();
  await tester.tap(fold);
  await tester.pumpAndSettle();
}

/// Opens [page] from the settings start page.
Future<void> openSettingsPage(WidgetTester tester, SettingsPage page) async {
  final entry = find.byKey(ValueKey('settings-entry-${page.name}'));
  await tester.ensureVisible(entry);
  await tester.pumpAndSettle();
  await tester.tap(entry);
  await tester.pumpAndSettle();
}

/// Searches the settings for [title] and opens the result of that name.
Future<void> openFoundSetting(WidgetTester tester, String title) async {
  await tester.enterText(find.byType(SettingsSearchField), title);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, title).first);
  await tester.pumpAndSettle();
}
