/// "Sync with Home Assistant" in the to-do settings, against a fake Home
/// Assistant.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/home_assistant_providers.dart'
    show integrationsOpenerProvider;
import 'package:weft/app/home_assistant_todo_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart' show clockProvider;
import 'package:weft/app/settings_paths.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/settings/integrations_screen.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/services/todo/home_assistant/home_assistant_todo_sync.dart';
import 'package:weft_design/weft_design.dart';

import 'support/fake_home_assistant.dart';
import 'support/golden_harness.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  late FakeHomeAssistant ha;
  // How far the clock of the app is ahead.
  late Duration ahead;
  setUp(() {
    ha = FakeHomeAssistant();
    ahead = Duration.zero;
  });

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    bool connected = true,
    WeftDesign design = WeftDesign.current,
    WeftThemeMode mode = WeftThemeMode.light,
    WeftGoldenVariant variant = weftGoldenBaseline,
    Size size = const Size(390, 1800),
    WeftStores? stores,
    String reason = '',
  }) async {
    final kept = stores ?? WeftStores.inMemory();
    await pumpWeft(
      tester,
      KeyedSubtree(
        key: ValueKey(reason),
        child: ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(kept),
            homeAssistantListsProvider.overrideWithValue(
              connected ? ha.forDevice() : null,
            ),
            clockProvider.overrideWithValue(() => DateTime.now().add(ahead)),
            // As in main.dart.
            integrationsOpenerProvider.overrideWith(
              (ref) =>
                  (context) => openIntegrations(context, ref),
            ),
            homeAssistantTodoSyncProvider,
            homeAssistantTodoStatusProvider,
          ],
          child: const Scaffold(body: TodoSettingsSheet()),
        ),
      ),
      design: design,
      mode: mode,
      size: size,
      variant: variant,
      stores: kept,
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(TodoSettingsSheet)),
    );
  }

  final theSwitch = find.descendant(
    of: find.byKey(const ValueKey('todo-ha')),
    matching: find.byType(Switch),
  );
  bool isOn(WidgetTester tester) => tester.widget<Switch>(theSwitch).value;
  Finder line(String name) => find.byKey(ValueKey('todo-ha-$name'));
  final menu = find.byWidgetPredicate(
    (w) => w is WeftDropdownField<String> && '${w.key}'.contains('todo-ha'),
  );

  Future<void> choose(WidgetTester tester, String name) async {
    await tester.ensureVisible(menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text(name).last);
    await tester.pumpAndSettle();
  }

  testWidgets('without Home Assistant it leads to where to connect one', (
    tester,
  ) async {
    await pump(tester, connected: false);
    expect(theSwitch, findsNothing);
    expect(
      find.text(en.todoHaNeedsSetup(SettingsPaths.integrations(en))),
      findsOneWidget,
    );
    await tester.tap(line('connect'));
    await tester.pumpAndSettle();
    expect(find.byType(IntegrationsScreen), findsOneWidget);
  });

  testWidgets('off by default; on asks for the list and starts with it', (
    tester,
  ) async {
    ha.add('Take out the bins');
    final container = await pump(tester);
    container.read(todoListProvider.notifier).add('Water the plants');
    expect(isOn(tester), isFalse);
    expect(find.textContaining(en.todoHaSubtitle), findsOneWidget);

    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    expect(isOn(tester), isTrue);
    expect(ha.touched, isEmpty, reason: 'nothing before a list is chosen');
    expect(container.read(homeAssistantTodoStatusProvider)!.list, isNull);

    await choose(tester, 'Household');
    expect(ha.household.names, ['Take out the bins', 'Water the plants']);
    expect(container.read(todoListProvider), hasLength(2));

    // Ticked there, here a moment later without being asked, and back.
    ha.edit(ha.household.items.last, {'status': 'completed'});
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    final plants = container
        .read(todoListProvider)
        .singleWhere((t) => t.title == 'Water the plants');
    expect(plants.done, isTrue);
    container.read(todoListProvider.notifier).setDone(plants.id, done: false);
    await tester.pump(const Duration(seconds: 2));
    expect(ha.household.items.last['status'], 'needs_action');
    expect(ha.touched, {'todo.household'});
  });

  testWidgets('going off asks, and removes only what Sennit added', (
    tester,
  ) async {
    ha.add('Take out the bins');
    final container = await pump(tester);
    container.read(todoListProvider.notifier).add('Water the plants');
    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    await choose(tester, 'Household');

    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    expect(find.text(en.todoHaOffBody('Household')), findsOneWidget);
    await tester.tap(find.text(en.commonCancel));
    await tester.pumpAndSettle();
    expect(isOn(tester), isTrue);

    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.todoRemindersRemove));
    await tester.pumpAndSettle();
    expect(isOn(tester), isFalse);
    expect(ha.household.names, ['Take out the bins']);
    expect(container.read(todoListProvider), hasLength(2));
  });

  testWidgets('another list asks about the one left behind', (tester) async {
    final container = await pump(tester);
    container.read(todoListProvider.notifier).add('Water the plants');
    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    await choose(tester, 'Household');
    await choose(tester, 'Private');
    await tester.tap(find.text(en.todoRemindersKeep));
    await tester.pumpAndSettle();
    expect(ha.household.names, ['Water the plants']);
    expect(ha.lists['todo.private']!.names, ['Water the plants']);
  });

  testWidgets('says when nothing answers, and tries again', (tester) async {
    await pump(tester);
    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    await choose(tester, 'Household');
    ha
      ..offline = true
      ..drop();
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(line('unreachable'), findsOneWidget);
    expect(find.text(en.todoHaUnreachable), findsOneWidget);

    ha.offline = false;
    await tester.tap(find.text(en.settingsTryAgain));
    await tester.pumpAndSettle();
    expect(line('unreachable'), findsNothing);
    expect(isOn(tester), isTrue);
  });

  testWidgets('lists that do not load can be asked for again', (tester) async {
    await pump(tester);
    ha.offline = true;
    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    expect(find.text(en.todoHaLoadFailed), findsOneWidget);
    expect(find.textContaining('ha.invalid'), findsNothing);
    ha.offline = false;
    await tester.tap(find.text(en.settingsTryAgain));
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
  });

  testWidgets('says what the chosen list cannot take', (tester) async {
    ha.lists['todo.shop'] = FakeList('Shopping', features: kShoppingList);
    ha.lists['todo.add'] = FakeList('Add only', features: 1 | 16);
    await pump(tester);
    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    await choose(tester, 'Shopping');
    expect(find.text(en.todoHaNoDates), findsOneWidget);
    expect(find.text(en.todoHaLimited), findsNothing);
    await choose(tester, 'Add only');
    await tester.tap(find.text(en.todoRemindersKeep));
    await tester.pumpAndSettle();
    expect(find.text(en.todoHaNoDates), findsNothing);
    expect(find.text(en.todoHaLimited), findsOneWidget);
  });

  testWidgets('the one-way copy from before goes on until the sync is on', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    stores.settings
      ..setBool(TodoSettings.homeAssistantSync, value: true)
      ..setString(TodoSettings.homeAssistantEntity, 'todo.household');
    final container = await pump(tester, stores: stores);
    expect(isOn(tester), isFalse);
    expect(line('one-way'), findsOneWidget);
    expect(
      container.read(todoPreferencesProvider).mirrorEntity,
      'todo.household',
    );
    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    await choose(tester, 'Household');
    expect(line('one-way'), findsNothing);
    expect(container.read(todoPreferencesProvider).mirrorEntity, isNull);
  });

  testWidgets('many gone at once: asks what to do', (tester) async {
    final container = await pump(tester);
    for (var i = 0; i < 4; i++) {
      container.read(todoListProvider.notifier).add('Task $i');
    }
    await tester.tap(theSwitch);
    await tester.pumpAndSettle();
    await choose(tester, 'Household');
    ha.household.items.clear();
    final sync = container.read(homeAssistantTodoSyncProvider)!;
    await sync.run();
    ahead = const Duration(minutes: 1);
    await sync.run();
    await tester.pumpAndSettle();
    expect(find.text(en.todoHaManyGone(4)), findsOneWidget);
    expect(container.read(todoListProvider), hasLength(4));

    await tester.tap(find.text(en.todoRemindersAddAgain));
    await tester.pumpAndSettle();
    expect(line('manyGone'), findsNothing);
    expect(ha.household.items, hasLength(4));
    expect(container.read(todoListProvider), hasLength(4));

    ha.household.items.clear();
    await sync.run();
    ahead = const Duration(minutes: 2);
    await sync.run();
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.todoHaRemoveHere));
    await tester.pumpAndSettle();
    expect(line('manyGone'), findsNothing);
    expect(container.read(todoListProvider), isEmpty);
  });

  for (final design in WeftDesign.values) {
    testWidgets('fits and reads well in ${design.id}', (tester) async {
      for (final problem in [null, HomeAssistantTodoProblem.unreachable]) {
        for (final (mode, size, variant) in [
          (WeftThemeMode.light, const Size(390, 1800), weftGoldenBaseline),
          (WeftThemeMode.dark, const Size(390, 1800), weftGoldenBaseline),
          for (final variant in weftAccessibilityVariants)
            (WeftThemeMode.light, const Size(320, 4200), variant),
        ]) {
          ha = FakeHomeAssistant();
          final reason = '${mode.name} ${variant.name} ${problem?.name}';
          final container = await pump(
            tester,
            design: design,
            mode: mode,
            size: size,
            variant: variant,
            reason: reason,
          );
          await tester.ensureVisible(theSwitch);
          await tester.tap(theSwitch);
          await tester.pumpAndSettle();
          await choose(tester, 'Household');
          if (problem != null) {
            ha
              ..offline = true
              ..drop();
            await container.read(homeAssistantTodoSyncProvider)!.run();
            await tester.pumpAndSettle();
          }
          expect(tester.takeException(), isNull, reason: reason);
          expect(
            line('unreachable'),
            problem == null ? findsNothing : findsOneWidget,
            reason: reason,
          );
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        }
      }
    });
  }
}
