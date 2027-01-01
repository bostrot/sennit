/// How pressing a to-do is: each rule by itself, in every language, and that
/// what the user set always stands.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/todo/todo_assistant.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_marks.dart';
import 'package:weft/services/todo/todo_priority.dart';
import 'package:weft/services/todo/todo_sources.dart';
import 'package:weft/services/todo/todo_words.dart';
import 'package:weft_domain/weft_domain.dart';

/// A Thursday.
final DateTime now = DateTime(2026, 3, 12, 10);

TodoItem todo(
  String title, {
  int? due,
  int age = 0,
  TodoSignals signals = const TodoSignals(),
}) => TodoItem(
  id: 'x',
  title: title,
  createdAt: now.subtract(Duration(days: age)),
  due: due == null ? null : DateTime(2026, 3, 12 + due),
  marks: TodoMarks(signals: signals),
);

TodoPriority judge(TodoItem item, {bool close = false}) =>
    judgeTodo(item, now: now, close: close);

DateTime ago(int days) => now.subtract(Duration(days: days, hours: 1));

WeftMessage said(String text, {bool own = false, DateTime? at}) => WeftMessage(
  eventId: '\$${text.hashCode}${at ?? ''}',
  roomId: '!nora:example.org',
  network: ChatNetwork.signal,
  senderId: own ? '@me:example.org' : '@nora:example.org',
  senderName: own ? 'Me' : 'Nora',
  body: text,
  timestamp: at ?? now,
  kind: MessageKind.text,
  isOwn: own,
);

void main() {
  test('every language of the app has words', () {
    expect(kTodoWords.keys, {'en', 'de', 'fr', 'es', 'pt', 'zh', 'hi', 'ar'});
    for (final MapEntry(key: code, value: words) in kTodoWords.entries) {
      expect(words.weekdays, hasLength(7), reason: code);
      expect(words.deadline.every((d) => d.contains('{day}')), isTrue);
      for (final list in [
        words.urgent,
        words.relaxed,
        words.official,
        words.asking,
        words.today,
        words.tomorrow,
      ]) {
        expect(list, isNotEmpty, reason: code);
        expect(list, everyElement(predicate((String w) => w == w.trim())));
      }
    }
  });

  /// Urgent, no rush, an office's paper, by Friday, and nothing special.
  const titles = {
    'en': (
      'Urgent: call the plumber',
      'Sort the photos, no rush',
      'Pay the electricity bill',
      'Finish the slides by Friday',
      'Water the plants',
    ),
    'de': (
      'Dringend den Klempner anrufen',
      'Fotos sortieren, eilt nicht',
      'Stromrechnung bezahlen',
      'Folien bis Freitag fertig machen',
      'Blumen gießen',
    ),
    'fr': (
      'Urgent : appeler le plombier',
      'Trier les photos, rien ne presse',
      "Payer la facture d'électricité",
      'Finir les diapos avant vendredi',
      'Arroser les plantes',
    ),
    'es': (
      'Urgente: llamar al fontanero',
      'Ordenar las fotos, sin prisa',
      'Pagar la factura de la luz',
      'Terminar las diapositivas antes del viernes',
      'Regar las plantas',
    ),
    'pt': (
      'Urgente: ligar ao canalizador',
      'Organizar as fotos, sem pressa',
      'Pagar a fatura da luz',
      'Acabar os slides até sexta',
      'Regar as plantas',
    ),
    'zh': ('紧急：联系水管工', '整理照片，不急', '交电费账单', '周五之前完成幻灯片', '给植物浇水'),
    'hi': (
      'तुरंत प्लंबर को बुलाना है',
      'तस्वीरें छाँटना, कोई जल्दी नहीं',
      'बिजली का बिल भरना',
      'शुक्रवार तक स्लाइड पूरी करना',
      'पौधों को पानी देना',
    ),
    'ar': (
      'عاجل: الاتصال بالسباك',
      'ترتيب الصور، لا داعي للعجلة',
      'دفع فاتورة الكهرباء',
      'إنهاء العرض قبل الجمعة',
      'سقي النباتات',
    ),
  };

  for (final MapEntry(key: code, value: (urgent, rest, bill, friday, plain))
      in titles.entries) {
    test('words in $code', () {
      TodoWhyKind? why(String title, {int? due}) =>
          judge(todo(title, due: due)).why.firstOrNull?.kind;
      expect(why(urgent), TodoWhyKind.urgent);
      expect(judge(todo(rest)).level, TodoImportance.low);
      expect(why(rest), TodoWhyKind.noRush);
      expect(judge(todo(bill)).level, TodoImportance.normal);
      expect(why(bill, due: 5), TodoWhyKind.official);
      expect(judge(todo(friday)).why, [
        TodoWhy(TodoWhyKind.by, day: DateTime(2026, 3, 13)),
      ]);
      expect(judge(todo(plain)), const TodoPriority(TodoImportance.normal));
    });
  }

  test('the day', () {
    (TodoImportance, TodoWhyKind?) at(int due) {
      final got = judge(todo('Water the plants', due: due));
      return (got.level, got.why.firstOrNull?.kind);
    }

    expect(at(-1), (TodoImportance.high, TodoWhyKind.overdue));
    expect(at(0), (TodoImportance.high, TodoWhyKind.today));
    expect(at(1), (TodoImportance.normal, null));
    expect(at(20), (TodoImportance.normal, null));
    // Today needs no second mark: the list says it.
    expect(judge(todo('Water the plants', due: 0)).dayOnly, isTrue);
    expect(judge(todo('Urgent: the plants', due: 0)).dayOnly, isFalse);
  });

  test('people: asked twice, waiting, a promise, somebody pinned', () {
    TodoPriority on(TodoSignals signals, {bool close = false}) =>
        judge(todo('The photos', signals: signals), close: close);
    expect(on(TodoSignals(asks: [ago(0)])).level, TodoImportance.normal);
    expect(on(TodoSignals(asks: [ago(1), ago(0)])).why, const [
      TodoWhy(TodoWhyKind.asked, count: 2),
    ]);
    // Two messages in a row are one question.
    expect(
      TodoSignals(asks: [ago(0), now]).timesAsked +
          TodoSignals(
            asks: [now, now.add(const Duration(minutes: 5))],
          ).timesAsked,
      3,
    );
    expect(on(TodoSignals(asks: [ago(3)])).level, TodoImportance.normal);
    expect(on(TodoSignals(asks: [ago(3)]), close: true).why, const [
      TodoWhy(TodoWhyKind.waiting),
      TodoWhy(TodoWhyKind.close),
    ]);
    expect(
      on(TodoSignals(asks: [ago(0)], promised: ago(3))).level,
      TodoImportance.high,
    );
  });

  test('old and asked for by nobody goes down, asked for does not', () {
    expect(judge(todo('Learn the ukulele', age: 40)).why, const [
      TodoWhy(TodoWhyKind.old),
    ]);
    expect(
      judge(
        todo('The photos', age: 40, signals: TodoSignals(asks: [ago(40)])),
      ).level,
      TodoImportance.normal,
    );
  });

  test('a model has a say only where the rules have none', () {
    const low = TodoSignals(model: TodoImportance.low);
    const high = TodoSignals(model: TodoImportance.high);
    expect(judge(todo('The plants', signals: high)).why, const [
      TodoWhy(TodoWhyKind.model),
    ]);
    expect(judge(todo('The plants', due: 0, signals: low)).why, const [
      TodoWhy(TodoWhyKind.today),
    ]);
  });

  test('by hand wins over everything, and automatic brings it back', () {
    final late = todo('Urgent: pay the bill', due: -4);
    final set = late.copyWith(
      marks: late.marks.withLevel(TodoImportance.low, at: now),
    );
    for (final automatic in [true, false]) {
      final got = judgeTodo(set, now: now, automatic: automatic);
      expect((got.level, got.byHand), (TodoImportance.low, true));
    }
    final back = set.copyWith(marks: set.marks.withLevel(null, at: now));
    expect(judge(back), judge(late));
    expect(
      judgeTodo(late, now: now, automatic: false).level,
      TodoImportance.normal,
    );
  });

  group('asked again', () {
    final open = [
      todo('Send Nora the photos from the trip'),
      TodoItem(id: 'y', title: 'Buy a lamp', createdAt: now),
    ];
    String? again(String text, {bool own = false}) =>
        todoAskedAgain(said(text, own: own), open, chatTitle: 'Nora')?.id;

    test('only by a request about the same thing', () {
      expect(again('Could you send the photos please?'), 'x');
      expect(again('Did you find a lamp yet?'), 'y');
      expect(again('The photos were lovely'), isNull);
      expect(again('Nora says hi, can you send me the address?'), isNull);
      expect(again('Could you send the photos please?', own: true), isNull);
    });

    test('not by a day both happen to name', () {
      for (final (title, text) in [
        ('Send the photos from Saturday', 'Are you coming on Saturday?'),
        ('Fotos vom Samstag schicken', 'Kommst du am Samstag?'),
        ('周六的照片发给她', '你周六来吗？'),
      ]) {
        final item = TodoItem(id: 'x', title: title, createdAt: now);
        expect(
          todoAskedAgain(said(text), [item], chatTitle: 'Nora'),
          isNull,
          reason: text,
        );
      }
    });
  });

  test('signals keep times and no words', () {
    final signals = readTodoSignals([
      said('Can you send the secret recipe? It is urgent', at: ago(2)),
      said('Yes, I will send the secret recipe', own: true, at: ago(1)),
    ]);
    expect(signals.timesAsked, 1);
    expect(signals.tone, TodoTone.urgent);
    expect('${signals.toJson()}', isNot(contains('recipe')));
    expect(TodoSignals.fromJson(signals.toJson()), signals);
  });

  test('a question back is no promise, and news is no request', () {
    final cake = said('Can you bring a cake?', at: ago(2));
    expect(
      readTodoSignals([cake, said('Which cake?', own: true)]).promised,
      isNull,
    );
    expect(
      readTodoSignals([cake, said('I will bring one', own: true)]).promised,
      isNotNull,
    );
    final news = said('The party is on Friday now');
    expect(readTodoSignals([news], added: false).timesAsked, 0);
    expect(readTodoSignals([cake], added: false).timesAsked, 1);
    expect(readTodoSignals([news]).timesAsked, 1);
  });

  test('signals of two devices meet the same either way round', () {
    final a = TodoSignals(
      asks: [ago(5), ago(3)],
      tone: TodoTone.relaxed,
      toneAt: ago(5),
      model: TodoImportance.low,
    );
    final b = TodoSignals(
      asks: [ago(3), ago(1)],
      promised: ago(2),
      tone: TodoTone.urgent,
      toneAt: ago(1),
      by: DateTime(2026, 3, 14),
      byAt: ago(1),
    );
    expect(a.merge(b), b.merge(a));
    expect(a.merge(b).merge(b), a.merge(b));
    expect(a.merge(b).timesAsked, 3);
    expect(a.merge(b).tone, TodoTone.urgent);
  });

  test('a priority in the answer of the model is optional', () {
    TodoImportance? read(String answer) =>
        parseTodoChanges(answer).add.single.signals.model;
    expect(
      read('{"add":[{"title":"Call the vet","priority":"high"}]}'),
      TodoImportance.high,
    );
    expect(read('{"add":[{"title":"Call the vet"}]}'), isNull);
    expect(read('{"add":[{"title":"Call the vet","priority":7}]}'), isNull);
  });
}
