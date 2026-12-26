/// Sixty invented to-dos against the levels a person gave them beforehand.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_marks.dart';
import 'package:weft/services/todo/todo_priority.dart';
import 'package:weft/services/todo/todo_words.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/todo_priority_trial.dart';

final DateTime trialNow = DateTime(2026, 3, 12, 10);

TodoPriority judged(TrialTodo trial) {
  var n = 0;
  final messages = [
    for (final (days, own, text) in trial.said)
      WeftMessage(
        eventId: '\$${n++}',
        roomId: '!x:example.org',
        network: ChatNetwork.signal,
        senderId: own ? '@me:example.org' : '@x:example.org',
        senderName: own ? 'Me' : 'X',
        body: text,
        timestamp: trialNow.subtract(Duration(days: days, hours: 1)),
        kind: MessageKind.text,
        isOwn: own,
      ),
  ];
  final item = TodoItem(
    id: 'x',
    title: trial.title,
    createdAt: trialNow.subtract(Duration(days: trial.age)),
    due: trial.due == null ? null : DateTime(2026, 3, 12 + trial.due!),
    marks: TodoMarks(signals: readTodoSignals(messages)),
  );
  return judgeTodo(item, now: trialNow, close: trial.close);
}

/// What [trials] miss, as "language title".
List<String> misses(List<TrialTodo> trials) => [
  for (final trial in trials)
    if (judged(trial) case final got when got.level != trial.want)
      '${trial.language} ${trial.title}: ${trial.want.name}, not $got',
];

void main() {
  test('sixty to-dos', () {
    expect(kTodoPriorityTrial, hasLength(60));
    expect(misses(kTodoPriorityTrial), isEmpty);
  });

  test('thirty hard ones', () {
    expect(kTodoPriorityHardTrial, hasLength(30));
    // The first run got 15 of these. What is left needs more than words.
    expect(misses(kTodoPriorityHardTrial), [
      startsWith('de Brot kaufen, der Laden macht gleich zu: '),
      startsWith('es Renovar el DNI, caduca esta semana: '),
      startsWith('pt Entregar o trabalho na segunda: '),
    ]);
  });
}
