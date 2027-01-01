/// The orders on the screen: choosing one, dragging, moving without a drag,
/// the reason in the to-do, and that nothing jumps.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/todo/todo_card.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_marks.dart';
import 'package:weft/services/todo/todo_order.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';
import 'support/todo_fixtures.dart';

void main() {
  setUpAll(loadGoldenFonts);
  final en = lookupAppL10n(const Locale('en'));

  /// Hides the list the way another tab does.
  late ValueNotifier<bool> shown;

  Future<WeftStores> pump(
    WidgetTester tester, {
    TodoOrder? order,
    List<TodoItem>? items,
    WeftGoldenVariant variant = weftGoldenBaseline,
    WeftDesign design = WeftDesign.current,
    Size size = const Size(393, 1600),
    bool noteClosed = true,
  }) async {
    final stores = todoStores(items: items);
    stores.settings.setBool(TodoStore.orderNoteClosed, value: noteClosed);
    if (order != null) {
      stores.settings.setString(TodoSettings.order, order.name);
    }
    addTearDown(stores.dispose);
    final demo = DemoChatRepository();
    addTearDown(demo.dispose);
    shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    await tester.pumpWidget(const SizedBox());
    await pumpWeft(
      tester,
      ValueListenableBuilder(
        valueListenable: shown,
        builder: (_, on, child) => TickerMode(enabled: on, child: child!),
        child: const TodoScreen(),
      ),
      size: size,
      mode: WeftThemeMode.light,
      design: design,
      stores: stores,
      repository: TodoChatRepository(demo),
      variant: variant,
    );
    await tester.pumpAndSettle();
    return stores;
  }

  List<String> order(WidgetTester tester) => [
    for (final card in tester.widgetList<TodoCard>(find.byType(TodoCard)))
      card.item.id,
  ];
  Finder card(String id) =>
      find.byWidgetPredicate((w) => w is TodoCard && w.item.id == id);
  TodoList list(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(TodoScreen)),
  ).read(todoListProvider.notifier);
  TodoMarks marks(WeftStores stores, String id) =>
      TodoStore.read(stores.settings).singleWhere((i) => i.id == id).marks;

  Future<void> dragOnto(WidgetTester tester, Finder from, Finder to) async {
    final gesture = await tester.startGesture(tester.getCenter(from));
    await tester.pump(const Duration(milliseconds: 700));
    final way = tester.getCenter(to) - tester.getCenter(from);
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(way / 10);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('each order from the menu', (tester) async {
    final stores = await pump(tester);
    Future<void> choose(TodoOrder order) async {
      await tester.tap(find.byTooltip(en.todoOrderTooltip));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('todo-order-${order.name}')));
      await tester.pumpAndSettle();
      expect(stores.settings.getString(TodoSettings.order), order.name);
    }

    await choose(TodoOrder.chat);
    expect(
      tester
          .widgetList<TodoSectionHeading>(find.byType(TodoSectionHeading))
          .map((h) => h.chatTitle),
      ['Theo Falk', 'Nora Lind', null, 'Choir'],
    );
    await choose(TodoOrder.mine);
    expect(find.byType(TodoSectionHeading), findsNothing);
    expect(order(tester), [for (final item in todoScene()) item.id]);
    expect(find.byKey(const ValueKey('todo-handle-bulbs')), findsOneWidget);
    await choose(TodoOrder.day);
    expect(order(tester).first, 'library');
    expect(find.byKey(const ValueKey('todo-handle-bulbs')), findsNothing);
    await choose(TodoOrder.smart);
  });

  testWidgets('a drag in the smart order pins that one and asks nothing', (
    tester,
  ) async {
    final stores = await pump(tester);
    expect(order(tester).indexOf('bulbs'), 6);
    await dragOnto(tester, card('bulbs'), card('cake'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(order(tester).indexOf('bulbs'), lessThan(3));
    expect(marks(stores, 'bulbs').pin, isNotNull);
    for (final item in todoScene().where((i) => i.id != 'bulbs')) {
      expect(marks(stores, item.id).pin, isNull, reason: item.id);
    }
    expect(find.byTooltip(en.todoPlacedByHand), findsOneWidget);
    final placed = order(tester);

    // Still there when the list is sorted afresh.
    shown.value = false;
    await tester.pump();
    shown.value = true;
    await tester.pumpAndSettle();
    expect(order(tester), placed);

    // And "Automatic" in the to-do gives the place back.
    await tester.tap(
      find.descendant(
        of: card('bulbs'),
        matching: find.byTooltip(en.todoEditTitle),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('todo-unpin')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    expect(marks(stores, 'bulbs').pin, isNull);
    expect(order(tester).last, 'bulbs');
  });

  testWidgets('a drag in my order', (tester) async {
    final stores = await pump(tester, order: TodoOrder.mine);
    final before = order(tester);
    await dragOnto(tester, card(before.first), card(before[2]));
    expect(order(tester), [before[1], before[2], before[0], ...before.skip(3)]);
    expect(marks(stores, before.first).place, isNotNull);
    expect(marks(stores, before[1]).place, isNull);
  });

  testWidgets('moving without a drag: menu, screen reader, keys', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, order: TodoOrder.mine);
    final before = order(tester);
    final id = before[3];

    await tester.tap(find.byKey(ValueKey('todo-handle-$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to the start'));
    await tester.pumpAndSettle();
    expect(order(tester).first, id);

    // The actions a screen reader lists.
    const toEnd = CustomSemanticsAction(label: 'Move to the end');
    tester.semantics.customAction(
      find.semantics.byPredicate((node) {
        final data = node.getSemanticsData();
        return data.label.contains(
              todoScene().singleWhere((i) => i.id == id).title,
            ) &&
            (data.customSemanticsActionIds ?? const []).contains(
              CustomSemanticsAction.getIdentifier(toEnd),
            );
      }).first,
      toEnd,
    );
    await tester.pumpAndSettle();
    expect(order(tester).last, id);

    Focus.of(
      tester.element(
        find.descendant(of: card(id), matching: find.byType(Checkbox)).first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(order(tester).indexOf(id), before.length - 2);
    semantics.dispose();
  });

  testWidgets('nothing jumps while the list is looked at', (tester) async {
    final stores = await pump(tester);
    final before = order(tester);
    await tester.enterText(find.byType(TextField), 'Buy');
    // As another device, or somebody asking again, would.
    list(tester).setPriority('songs', TodoImportance.high);
    list(tester).setPriority('bulbs', TodoImportance.high);
    await tester.pumpAndSettle();
    expect(order(tester), before);
    expect(find.text('Buy'), findsOneWidget);
    expect(marks(stores, 'songs').level, TodoImportance.high);

    shown.value = false;
    await tester.pump();
    shown.value = true;
    await tester.pumpAndSettle();
    expect(order(tester), isNot(before));
    expect(find.text(en.todoSectionImportant), findsOneWidget);
  });

  testWidgets('the to-do says why, and by hand moves it at once', (
    tester,
  ) async {
    DateTime at(int hours) => todoNow.subtract(Duration(hours: hours));
    TodoItem asked(String id, String chat, String title) => TodoItem(
      id: id,
      title: title,
      createdAt: at(40),
      chatId: chat,
      chatTitle: title,
      fromAi: true,
      marks: TodoMarks(signals: TodoSignals(asks: [at(30), at(5)])),
    );
    final stores = await pump(
      tester,
      items: [
        asked('photos', '!nora:example.org', 'Send the photos'),
        asked('notes', '!choir:example.org', 'Print the notes'),
        TodoItem(id: 'lamp', title: 'Buy a lamp', createdAt: at(3)),
      ],
    );
    Future<String> why(String id) async {
      await tester.tap(
        find.descendant(
          of: card(id),
          matching: find.byTooltip(en.todoEditTitle),
        ),
      );
      await tester.pumpAndSettle();
      return tester.widget<Text>(find.byKey(const ValueKey('todo-why'))).data!;
    }

    expect(await why('photos'), 'High · Nora Lind asked twice');
    await tester.tap(find.text(en.commonCancel));
    await tester.pumpAndSettle();
    // Who of a group it was is not known.
    expect(await why('notes'), isNot(contains('Choir')));
    await tester.tap(find.text(en.commonCancel));
    await tester.pumpAndSettle();

    expect(await why('lamp'), 'Normal');
    await tester.tap(find.byKey(const ValueKey('todo-priority-high')));
    await tester.pumpAndSettle();
    expect(find.text(en.todoWhyByHand), findsOneWidget);
    await tester.tap(find.text(en.commonSave));
    await tester.pumpAndSettle();
    expect(marks(stores, 'lamp').level, TodoImportance.high);
    expect(order(tester).first, 'lamp');
    expect(find.byIcon(Icons.keyboard_double_arrow_up_rounded), findsWidgets);
  });

  testWidgets('the reason follows the day, and another day the place', (
    tester,
  ) async {
    final stores = await pump(tester);
    await dragOnto(tester, card('bulbs'), card('cake'));
    list(tester).edit('bulbs', title: 'Buy bright bulbs');
    expect(marks(stores, 'bulbs').pin, isNotNull);
    list(tester).edit('bulbs', title: 'Buy bulbs', due: todoDay(9));
    expect(marks(stores, 'bulbs').pin, isNull);
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: card('library'),
        matching: find.byTooltip(en.todoEditTitle),
      ),
    );
    await tester.pumpAndSettle();
    String why() =>
        tester.widget<Text>(find.byKey(const ValueKey('todo-why'))).data!;
    expect(why(), contains(en.todoGroupOverdue));
    await tester.tap(find.byTooltip(en.todoClearDue));
    await tester.pumpAndSettle();
    expect(why(), isNot(contains(en.todoGroupOverdue)));
  });

  testWidgets('says once that the list is sorted now', (tester) async {
    final note = find.byKey(const ValueKey('todo-order-note'));
    Future<WeftStores> updated({TodoOrder? order, List<TodoItem>? items}) =>
        pump(tester, order: order, items: items, noteClosed: false);

    // Smart without having chosen it, and a line that says so.
    var stores = await updated();
    expect(stores.settings.getString(TodoSettings.order), isNull);
    expect(order(tester).first, 'library');
    expect(note, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('todo-order-note-close')));
    await tester.pumpAndSettle();
    expect(note, findsNothing);
    expect(stores.settings.getString(TodoSettings.order), isNull);
    expect(stores.settings.getBool(TodoStore.orderNoteClosed), isTrue);

    // An order somebody chose stays, and there is nothing to say.
    stores = await updated(order: TodoOrder.day);
    expect(note, findsNothing);
    expect(stores.settings.getString(TodoSettings.order), 'day');

    // Nor to somebody who never knew it otherwise.
    await updated(
      items: [
        for (final id in ['a', 'b'])
          TodoItem(id: id, title: id, createdAt: DateTime(2027, 2)),
      ],
    );
    expect(note, findsNothing);
  });

  testWidgets('automatic priority can be switched off', (tester) async {
    final stores = await pump(tester);
    await tester.tap(find.byTooltip(en.todoSettingsTooltip));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('todo-auto-priority'));
    expect(tester.widget<SwitchListTile>(row).value, isTrue);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(stores.settings.getString(TodoSettings.autoPriority), 'false');
  });

  for (final design in WeftDesign.values) {
    testWidgets('fits in ${design.id}, right to left and large', (
      tester,
    ) async {
      for (final variant in weftAccessibilityVariants) {
        for (final order in [TodoOrder.smart, TodoOrder.mine]) {
          await pump(tester, order: order, variant: variant, design: design);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byIcon(Icons.edit_outlined).first);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
      }
    });
  }
}
