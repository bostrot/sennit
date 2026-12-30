@Tags(['preview'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/home_assistant_todo_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart' show clockProvider;
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft_design/weft_design.dart';

import '../support/fake_home_assistant.dart';
import '../support/golden_harness.dart';

/// Renders "Sync with Home Assistant" in the to-do settings to disk, in every
/// design, light and dark. Not a golden: nothing is compared.
///
/// `PREVIEW_OUT` names the folder.
void main() {
  setUpAll(loadGoldenFonts);

  final out = Platform.environment['PREVIEW_OUT'] ?? 'build/preview/ha_todo';
  final en = lookupAppL10n(const Locale('en'));

  Future<void> shot(WidgetTester tester, String name) async {
    // The whole screen, dialogs included.
    // ignore: invalid_use_of_protected_member
    final layer = tester.binding.renderViews.first.layer! as OffsetLayer;
    await tester.runAsync(() async {
      final image = await layer.toImage(Offset.zero & tester.view.physicalSize);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  for (final design in WeftDesign.values) {
    for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
      final look = '${design.id}_${mode.name}';
      testWidgets(look, (tester) async {
        var ahead = Duration.zero;
        final ha = FakeHomeAssistant()
          ..lists['todo.shop'] = FakeList('Shopping', features: kShoppingList)
          ..add('Take out the bins', due: '2026-12-29')
          ..add('Oat milk', entity: 'todo.shop');
        final stores = WeftStores.inMemory();
        await pumpWeft(
          tester,
          ProviderScope(
            overrides: [
              storesProvider.overrideWithValue(stores),
              clockProvider.overrideWithValue(() => DateTime.now().add(ahead)),
              homeAssistantListsProvider.overrideWithValue(ha.forDevice()),
              homeAssistantTodoSyncProvider,
              homeAssistantTodoStatusProvider,
            ],
            child: const Scaffold(body: TodoSettingsSheet()),
          ),
          design: design,
          mode: mode,
          size: const Size(412, 800),
          stores: stores,
        );
        final container = ProviderScope.containerOf(
          tester.element(find.byType(TodoSettingsSheet)),
        );
        final list = container.read(todoListProvider.notifier)
          ..add('Water the plants')
          ..add('Buy tulip bulbs')
          ..add('Wrap the presents');
        await tester.pumpAndSettle();
        await shot(tester, '1_off_$look');

        Future<void> tap(Finder finder) async {
          await tester.ensureVisible(finder);
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        final theSwitch = find.byKey(const ValueKey('todo-ha'));
        Finder menu() => find.byWidgetPredicate(
          (w) =>
              w is DropdownButtonFormField<String> &&
              '${w.key}'.contains('todo-ha'),
        );
        await tap(theSwitch);
        await tap(menu());
        await tester.tap(find.text('Household').last);
        await tester.pumpAndSettle();
        await shot(tester, '2_on_$look');

        final sync = container.read(homeAssistantTodoSyncProvider)!;
        ha.household.items.clear();
        await sync.run();
        ahead = const Duration(minutes: 1);
        await sync.run();
        await tester.pumpAndSettle();
        await shot(tester, '3_many_gone_$look');
        await tap(find.text(en.todoRemindersAddAgain));

        await tap(theSwitch);
        await shot(tester, '4_switching_off_$look');
        await tap(find.text(en.commonCancel));

        await tap(menu());
        await tester.tap(find.text('Shopping').last);
        await tester.pumpAndSettle();
        await tap(find.text(en.todoRemindersKeep));
        ha
          ..offline = true
          ..drop();
        await sync.run();
        await tester.pumpAndSettle();
        await shot(tester, '5_no_dates_unreachable_$look');
        expect(list, isNotNull);
      });
    }
  }
}
