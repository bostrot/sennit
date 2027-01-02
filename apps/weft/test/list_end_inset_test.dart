import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/settings/look_screen.dart';
import 'package:weft/features/settings/occasions_screen.dart';
import 'package:weft/features/settings/reply_reminders_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/tips/discover_page.dart';
import 'package:weft/features/todo/sample_todo_page.dart';

import 'support/golden_harness.dart';
import 'support/todo_fixtures.dart';

/// A list that gives its own padding gets nothing for what lies over its end,
/// the floating bar or the system's, so each has to add it itself.
void main() {
  const inset = 48.0;
  final pages = <String, Widget>{
    for (final page in SettingsPage.values)
      'settings ${page.name}': SettingsPageScreen(page: page),
    'look': const LookScreen(),
    'occasions': const OccasionsScreen(),
    'reply reminders': const ReplyRemindersScreen(),
    'discover': const DiscoverPage(),
    'sample to-dos': SampleTodoPage(onOpenChat: (_) {}),
  };

  for (final MapEntry(key: name, value: page) in pages.entries) {
    testWidgets('$name keeps its end clear', (tester) async {
      tester.view.padding = const FakeViewPadding(bottom: inset);
      tester.view.viewPadding = const FakeViewPadding(bottom: inset);
      addTearDown(tester.view.reset);
      // One physical pixel to a logical one, so the inset reads the same.
      final stores = todoStores(items: []);
      addTearDown(stores.dispose);
      await pumpWeft(tester, page, size: const Size(360, 780), stores: stores);

      final scrolling = find
          .byWidgetPredicate(
            (w) => w is ScrollView || w is SingleChildScrollView,
          )
          .first;
      final widget = tester.widget(scrolling);
      final padding = widget is SingleChildScrollView
          ? widget.padding
          : (widget as BoxScrollView).padding;
      final ratio = tester.view.devicePixelRatio;
      expect(
        padding!.resolve(TextDirection.ltr).bottom,
        greaterThanOrEqualTo(inset / ratio),
      );
    });
  }
}
