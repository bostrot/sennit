/// The orders of the to-do list: how they sort, what a drag writes, and that
/// the list holds still while somebody looks at it.
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_marks.dart';
import 'package:weft/services/todo/todo_order.dart';
import 'package:weft/services/todo/todo_priority.dart';

final DateTime now = DateTime(2026, 3, 12, 10);

TodoItem todo(
  String id, {
  int? due,
  int age = 1,
  TodoMarks marks = const TodoMarks(),
  String? chat,
  bool done = false,
}) => TodoItem(
  id: id,
  title: 'Errand $id',
  createdAt: now.subtract(Duration(days: 1, minutes: age)),
  due: due == null ? null : DateTime(2026, 3, 12 + due),
  marks: marks,
  chatId: chat,
  done: done,
);

TodoMarks level(TodoImportance level) =>
    const TodoMarks().withLevel(level, at: now);

TodoImportance levelOf(TodoItem item) => judgeTodo(item, now: now).level;

List<TodoPlaced> sorted(
  List<TodoItem> items, [
  TodoOrder order = TodoOrder.smart,
  DateTime? at,
]) => sortTodos(
  items,
  order,
  now: at ?? now,
  levelOf: (item) => judgeTodo(item, now: at ?? now).level,
);

List<String> ids(Iterable<TodoPlaced> rows) => [
  for (final row in rows) row.item.id,
];

/// [items] with [id] dropped between its new neighbours.
List<TodoItem> dropped(
  List<TodoItem> items,
  String id, {
  String? above,
  String? below,
}) {
  TodoItem? by(String? id) => items.where((i) => i.id == id).firstOrNull;
  return [
    for (final item in items)
      item.id != id
          ? item
          : item.copyWith(
              marks: item.marks.withPin(
                pinBetween(
                  item,
                  above: by(above),
                  below: by(below),
                  levelOf: levelOf,
                ),
              ),
            ),
  ];
}

void main() {
  group('smart', () {
    final items = [
      todo('undated'),
      todo('low', marks: level(TodoImportance.low)),
      todo('far', due: 40),
      todo('friday', due: 5),
      todo('important', marks: level(TodoImportance.high)),
      todo('important-dated', due: 9, marks: level(TodoImportance.high)),
      todo('today', due: 0),
      todo('late', due: -2),
      todo('later-late', due: -1),
      todo('done', due: -9, done: true),
    ];

    test('late, today, high, then by day', () {
      expect(
        [for (final r in sorted(items)) (r.item.id, r.section.kind)],
        [
          ('late', TodoSectionKind.overdue),
          ('later-late', TodoSectionKind.overdue),
          ('today', TodoSectionKind.today),
          ('important-dated', TodoSectionKind.important),
          ('important', TodoSectionKind.important),
          ('friday', TodoSectionKind.soon),
          ('far', TodoSectionKind.later),
          ('undated', TodoSectionKind.noDate),
          ('low', TodoSectionKind.noDate),
        ],
      );
    });

    test('the same whatever order they come in', () {
      final want = ids(sorted(items));
      for (var seed = 0; seed < 50; seed++) {
        expect(ids(sorted([...items]..shuffle(Random(seed)))), want);
      }
    });

    test('one dropped between two stays between them, alone', () {
      final next = dropped(
        items,
        'undated',
        above: 'late',
        below: 'later-late',
      );
      expect(ids(sorted(next)).take(3), ['late', 'undated', 'later-late']);
      expect(next.where((i) => i.marks.pin != null).map((i) => i.id), [
        'undated',
      ]);
    });

    test('and goes along with what it was dropped on', () {
      // On top of what is due on day 5: that is late on day 6, and so is it.
      final next = dropped(items, 'undated', below: 'friday');
      final later = sorted(next, TodoOrder.smart, DateTime(2026, 3, 18));
      final at = ids(later).indexOf('friday');
      expect(ids(later)[at - 1], 'undated');
      expect(later[at].section.kind, TodoSectionKind.overdue);
      expect(later[at - 1].section.kind, TodoSectionKind.overdue);
    });
  });

  test('by day knows no priority', () {
    final rows = sorted([
      todo('a', due: 3),
      todo('b', due: 5, marks: level(TodoImportance.high)),
      todo('c'),
    ], TodoOrder.day);
    expect(ids(rows), ['a', 'b', 'c']);
    expect(
      rows.map((r) => r.section.kind),
      isNot(contains(TodoSectionKind.important)),
    );
  });

  test('by chat: the most pressing chat first, each together', () {
    final rows = sorted([
      todo('a', chat: 'x', due: 5),
      todo('b', chat: 'y', due: 0),
      todo('c', chat: 'x', due: 1),
      todo('d'),
    ], TodoOrder.chat);
    expect(ids(rows), ['b', 'c', 'a', 'd']);
    expect([for (final r in rows) r.section.chat], ['y', 'x', 'x', null]);
  });

  group('my order', () {
    test('newest first until something is moved', () {
      expect(ids(sorted([todo('old', age: 9), todo('new')], TodoOrder.mine)), [
        'new',
        'old',
      ]);
    });

    test('a thousand drags at random land where they were let go', () {
      final random = Random(7);
      final keys = {
        for (var i = 0; i < 12; i++) 't$i': todoKeyOf(todo('t$i', age: i)),
      };
      List<String> order() =>
          keys.keys.toList()..sort((a, b) => keys[b]!.compareTo(keys[a]!));
      for (var i = 0; i < 1000; i++) {
        final list = order();
        final id = list.removeAt(random.nextInt(list.length));
        final to = random.nextInt(list.length + 1);
        final key = todoKeyBetween(
          to == 0 ? null : keys[list[to - 1]],
          to == list.length ? null : keys[list[to]],
          id: id,
        );
        expect(isTodoKey(key), isTrue, reason: key);
        keys[id] = key;
        expect(order(), list..insert(to, id), reason: 'drag $i');
      }
    });

    test('always into the same gap still finds room', () {
      var above = todoKeyOf(todo('a'));
      final below = todoKeyOf(todo('b', age: 2));
      for (var i = 0; i < 200; i++) {
        final key = todoKeyBetween(above, below, id: 'x$i');
        expect(key.compareTo(above), lessThan(0));
        expect(key.compareTo(below), greaterThan(0));
        above = key;
      }
    });

    test('two devices filling one gap never get the same place', () {
      final above = todoKeyOf(todo('a'));
      final below = todoKeyOf(todo('b', age: 2));
      expect(
        todoKeyBetween(above, below, id: 'x'),
        isNot(todoKeyBetween(above, below, id: 'y')),
      );
    });
  });

  group('holding still', () {
    final items = [
      todo('late', due: -1),
      todo('soon', due: 5),
      todo('a', age: 1),
      todo('b', age: 2),
    ];

    test('a level that changes by itself moves nothing', () {
      final before = TodoArrangement.of(sorted(items));
      final after = sorted([
        ...items.take(3),
        todo('b', marks: level(TodoImportance.high)),
      ]);
      expect(ids(after), ['late', 'b', 'soon', 'a']);
      expect(ids(before.settle(after).show(after)), ['late', 'soon', 'a', 'b']);
    });

    test('nor does midnight', () {
      final before = TodoArrangement.of(sorted(items));
      final after = sorted(items, TodoOrder.smart, DateTime(2026, 3, 30));
      expect(before.settle(after).show(after).map((r) => r.section.kind), [
        for (final row in sorted(items)) row.section.kind,
      ]);
    });

    test('a new one slots in, and one ticked off comes back in place', () {
      final before = TodoArrangement.of(sorted(items));
      final more = sorted([...items, todo('new', due: 0)]);
      expect(ids(before.settle(more).show(more)), [
        'late',
        'new',
        'soon',
        'a',
        'b',
      ]);
      final fewer = sorted([
        for (final item in items)
          if (item.id != 'soon') item,
      ]);
      final held = before.settle(fewer);
      expect(ids(held.show(fewer)), ['late', 'a', 'b']);
      expect(ids(held.show(sorted(items))), ['late', 'soon', 'a', 'b']);
    });

    test('only what the user changed goes to its new place', () {
      final before = TodoArrangement.of(sorted(items));
      final after = sorted([
        todo('late', due: 9),
        items[1],
        items[2],
        todo('b', due: -3),
      ]);
      expect(ids(before.settle(after, moved: {'b'}).show(after)), [
        'b',
        'late',
        'soon',
        'a',
      ]);
    });

    test('headings stay in one piece whatever is added and moved', () {
      final random = Random(3);
      TodoItem any(int i) => todo(
        'r$i',
        due: random.nextBool() ? random.nextInt(40) - 5 : null,
        age: random.nextInt(900),
        marks: random.nextInt(4) == 0
            ? level(TodoImportance.high)
            : const TodoMarks(),
      );
      var list = [for (var i = 0; i < 20; i++) any(i)];
      var held = TodoArrangement.of(sorted(list));
      for (var i = 20; i < 300; i++) {
        final change = random.nextInt(list.length);
        final id = list[change].id;
        list = [...list]..[change] = any(int.parse(id.substring(1)));
        if (random.nextBool()) list = [...list, any(i)];
        final rows = sorted(list);
        held = held.settle(rows, moved: random.nextBool() ? {id} : const {});
        final shown = held.show(rows);
        expect(ids(shown).toSet(), ids(rows).toSet());
        final seen = <TodoSection>[];
        for (final row in shown) {
          if (seen.isEmpty || seen.last != row.section) seen.add(row.section);
        }
        expect(seen.toSet(), hasLength(seen.length), reason: 'step $i: $seen');
      }
    });
  });

  test('two thousand are judged and sorted in no time', () {
    const said = [
      'Pay the invoice by Friday',
      'आज शाम तक किराया भेजना',
      'Den Keller aufräumen, eilt nicht',
      '周五之前交报告',
      'دفع الفاتورة قبل الجمعة',
    ];
    final items = [
      for (var i = 0; i < 2000; i++)
        TodoItem(
          id: 't$i',
          title: '${said[i % said.length]} $i',
          createdAt: now.subtract(Duration(minutes: i)),
          due: i % 3 == 0 ? DateTime(2026, 3, 12 + i % 50) : null,
        ),
    ];
    final watch = Stopwatch()..start();
    expect(sorted(items), hasLength(2000));
    final first = watch.elapsedMilliseconds;
    watch.reset();
    for (var i = 0; i < 10; i++) {
      sorted(items);
    }
    final again = watch.elapsedMilliseconds / 10;
    printOnFailure('first $first ms, then $again ms');
    // Far above what it takes, for a busy machine.
    expect(first, lessThan(6000));
    // Every one was read before, so a change does not read them all again.
    expect(again, lessThan(300));
  });
}
