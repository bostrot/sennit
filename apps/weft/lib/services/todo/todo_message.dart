import 'package:intl/intl.dart';
import 'package:weft_richtext/weft_richtext.dart' show FormattedText;

import 'todo_item.dart';

/// To-dos as a message anyone can read, on any network and in any client.
///
/// Takes the title, the day and the tick of each to-do and nothing else: not
/// the chat or the message it came from, not who wrote it and not how much
/// work it is. A box per line rather than a list mark, which some networks
/// would turn into formatting and others would show as typed.
///
/// [withDue] puts a title and its day together in the sender's language. The
/// day carries its year when that is not [now]'s. [heading] goes over a list
/// of several.
String todoMessageText(
  Iterable<TodoItem> items, {
  required String heading,
  required String Function(String title, String day) withDue,
  required String locale,
  required DateTime now,
}) {
  String line(TodoItem item) {
    final title = item.title.replaceAll(RegExp(r'\s+'), ' ').trim();
    final due = item.due;
    final words = due == null
        ? title
        : withDue(
            title,
            (due.year == now.year
                    ? DateFormat.MMMEd(locale)
                    : DateFormat.yMMMEd(locale))
                .format(due),
          );
    return '${item.done ? '☑' : '☐'} $words';
  }

  final lines = items.map(line).toList();
  return lines.length < 2 ? lines.join() : [heading, ...lines].join('\n');
}

/// [text] to be sent as it stands. A title is not markdown: `*` and `_` in it
/// are what somebody typed.
FormattedText todoMessageFormatted(String text) => FormattedText(
  body: text,
  formattedBody: text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('\n', '<br>'),
);
