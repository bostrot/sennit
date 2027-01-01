import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/todo/todo_share_sheet.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';
import '../support/todo_fixtures.dart';

/// The preview of to-dos about to be shared, with a second one ticked.
void main() {
  setUpAll(loadGoldenFonts);

  for (final (name, mode, surface) in [
    ('phone_light', WeftThemeMode.light, WeftSurface.touch),
    ('phone_dark', WeftThemeMode.dark, WeftSurface.touch),
    ('mac_dark', WeftThemeMode.dark, WeftSurface.mac),
  ]) {
    testWidgets('share, $name', (tester) async {
      final stores = todoStores();
      addTearDown(stores.dispose);
      await pumpWeft(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showTodoShareSheet(context, 'cake'),
                child: const Text('Share'),
              ),
            ),
          ),
        ),
        size: surface == WeftSurface.mac
            ? const Size(1100, 900)
            : const Size(393, 850),
        mode: mode,
        surface: surface,
        stores: stores,
        todoSystemShare: (_, _) async => false,
      );
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      for (final key in ['todo-share-add', 'todo-share-voucher']) {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('todo_share_$name.png'),
      );
    });
  }
}
