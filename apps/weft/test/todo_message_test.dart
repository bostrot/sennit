import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_message.dart';

/// What of a to-do goes out when it is shared, and how it reads.
void main() {
  setUpAll(initializeDateFormatting);
  final now = DateTime(2026, 12, 28);

  TodoItem item(String title, {DateTime? due, bool done = false}) => TodoItem(
    id: title,
    title: title,
    createdAt: now,
    due: due,
    done: done,
    chatId: '!secret:example.org',
    chatTitle: 'Theo Falk',
    fromAi: true,
    difficulty: 4,
    sources: [
      TodoSource(roomId: '!secret:example.org', eventId: r'$event', at: now),
    ],
  );

  String text(List<TodoItem> items, {String locale = 'en'}) => todoMessageText(
    items,
    heading: 'To-dos:',
    withDue: (title, day) => '$title (by $day)',
    locale: locale,
    now: now,
  );

  test('one to-do is one line, with nothing of where it came from', () {
    expect(text([item('Buy light bulbs')]), '☐ Buy light bulbs');
  });

  test('several get a heading and a box each', () {
    expect(
      text([
        item('Return the books', due: DateTime(2026, 12, 30)),
        item('Water the plants', done: true),
      ]),
      'To-dos:\n☐ Return the books (by Wed, Dec 30)\n☑ Water the plants',
    );
  });

  test('a day in another year says which', () {
    expect(
      text([item('Renew the pass', due: DateTime(2027, 1, 4))]),
      '☐ Renew the pass (by Mon, Jan 4, 2027)',
    );
  });

  test('the day is in the language of the sender', () {
    expect(
      text([item('Bücher', due: DateTime(2026, 12, 30))], locale: 'de'),
      '☐ Bücher (by Mi., 30. Dez.)',
    );
  });

  test('a title over several lines stays one line of the list', () {
    expect(text([item('Milk\n  and   eggs')]), '☐ Milk and eggs');
  });

  test('nothing chosen is no message', () => expect(text([]), isEmpty));

  test('a title is sent as typed, not as formatting', () {
    final sent = todoMessageFormatted('☐ a *b* <c> & d\n☐ e_f_g');
    expect(sent.body, '☐ a *b* <c> & d\n☐ e_f_g');
    expect(sent.formattedBody, '☐ a *b* &lt;c&gt; &amp; d<br>☐ e_f_g');
    expect(sent.userIds, isEmpty);
  });
}
