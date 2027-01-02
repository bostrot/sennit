import 'package:weft_domain/weft_domain.dart';

import 'todo_assistant.dart';
import 'todo_item.dart';
import 'todo_words.dart';

/// How many messages one review names as an entry's sources.
const int kTodoSourcesPerReview = 3;

/// The messages in [reviewed] that [title] most likely came from, oldest
/// first.
///
/// The model is not asked which line it read a to-do from: small local models
/// copy numbers back unreliably, and a user's own prompt would not ask for
/// them. Instead the words are matched — "Send Anna the photos from Saturday"
/// against "Can you send the photos from Saturday?" — by word stems, so a
/// German verb in another form still counts, and by character pairs for
/// scripts written without spaces. Without any match it is the latest message
/// that reads like a request or a promise ([mightConcernTodo]), else the
/// latest one from the other side, else the latest one: a tap that lands near
/// the request beats one that lands nowhere.
List<TodoSource> todoSourcesFor(String title, List<WeftMessage> reviewed) =>
    mergeTodoSources(const [], [
      for (final m in todoMessagesFor(title, reviewed)) sourceOf(m),
    ]);

/// The messages [todoSourcesFor] names.
List<WeftMessage> todoMessagesFor(String title, List<WeftMessage> reviewed) {
  final candidates = [
    for (final message in reviewed)
      if (_usable(message)) message,
  ];
  if (candidates.isEmpty) return const [];

  final wanted = _stems(title);
  final scored = <(WeftMessage, int)>[
    for (final message in candidates)
      (message, _stems(_textOf(message)).intersection(wanted).length),
  ];
  final best = scored.fold(0, (n, e) => e.$2 > n ? e.$2 : n);
  List<WeftMessage> picked;
  if (best > 0) {
    // At least half as good as the best match, so a message that shares one
    // common word with a long title does not ride along.
    final floor = best == 1 ? 1 : (best + 1) ~/ 2;
    final matching =
        [
          for (final (message, score) in scored)
            if (score >= floor) (message, score),
        ]..sort((a, b) {
          final byScore = b.$2.compareTo(a.$2);
          return byScore != 0
              ? byScore
              : b.$1.timestamp.compareTo(a.$1.timestamp);
        });
    picked = [for (final (m, _) in matching.take(kTodoSourcesPerReview)) m];
  } else {
    final fallback =
        candidates.lastWhereOrNull((m) => mightConcernTodo(_textOf(m))) ??
        candidates.lastWhereOrNull((m) => !m.isOwn) ??
        candidates.last;
    picked = [fallback];
  }
  return picked;
}

/// Every proposal and edit in [changes] with the messages it came from.
///
/// An edit names the message that changed the entry — "call me Friday
/// instead" — matched on its new title, or the old one when only the day
/// moved.
TodoChanges withTodoSources(
  TodoChanges changes,
  List<WeftMessage> reviewed, {
  List<TodoItem> open = const [],
}) {
  if (changes.add.isEmpty && changes.edit.isEmpty) return changes;
  final titles = {for (final item in open) item.id: item.title};
  return TodoChanges(
    add: [
      for (final proposal in changes.add)
        if (todoMessagesFor(proposal.title, reviewed) case final from)
          TodoProposal(
            title: proposal.title,
            due: proposal.due,
            difficulty: proposal.difficulty,
            sources: mergeTodoSources(const [], [
              for (final message in from) sourceOf(message),
            ]),
            signals: readTodoSignals(from).merge(proposal.signals),
          ),
    ],
    complete: changes.complete,
    edit: {
      for (final MapEntry(key: id, value: edit) in changes.edit.entries)
        if (_latestFor(edit.title ?? titles[id] ?? '', reviewed)
            case final from)
          id: TodoEdit(
            title: edit.title,
            due: edit.due,
            sources: [for (final message in from) sourceOf(message)],
            signals: readTodoSignals(from, added: false),
          ),
    },
    remove: changes.remove,
  );
}

Iterable<WeftMessage> _latestFor(String title, List<WeftMessage> reviewed) => ([
  ...todoMessagesFor(title, reviewed),
]..sort((a, b) => b.timestamp.compareTo(a.timestamp))).take(1);

/// The one of [open], the open to-dos from the chat [message] is in, that it
/// asks about again, or null.
///
/// Decided here rather than by the model, which is told not to add an open
/// to-do a second time and so says nothing about it. Careful, because the
/// list then says "Nora asked twice": the message has to ask, and to share a
/// word with the title that is neither a name in [chatTitle] nor one of the
/// verbs every request has.
TodoItem? todoAskedAgain(
  WeftMessage message,
  List<TodoItem> open, {
  required String chatTitle,
}) {
  if (message.isOwn || !_usable(message) || !asksForTodo(message)) return null;
  final names = _stems(chatTitle);
  Set<String> telling(String text) => {
    for (final stem in _stems(text))
      if (!names.contains(stem) &&
          !_common.contains(stem) &&
          (stem.length > 3 || _cjk.hasMatch(stem)))
        stem,
  };
  final said = telling(_textOf(message));
  TodoItem? best;
  var most = 0;
  for (final item in open) {
    if (item.done) continue;
    final wanted = telling(item.title);
    final shared = wanted.intersection(said).length;
    // Two characters are half a word at most.
    final enough = wanted.any(_cjk.hasMatch) ? 2 : 1;
    if (shared < enough || shared * 3 < wanted.length || shared <= most) {
      continue;
    }
    best = item;
    most = shared;
  }
  return best;
}

/// Stems of the words any to-do or request may have, by [_stems]. Days are
/// among them: "Are you coming on Saturday?" does not ask for the photos from
/// Saturday again.
final Set<String> _common = _stems(
  'send bring call make give take come tell show from with this that your '
  'please could would have about when what need want '
  'schicken bringen anrufen machen geben nehmen kommen sagen zeigen holen '
  'kaufen bitte kannst könntest noch schon nicht eine einen dein deine mein '
  'meine wann mich dich für kaufst schickst bringst machst '
  'envoyer apporter appeler faire donner prendre dire pour avec peux vous '
  'enviar mandar traer llamar hacer comprar decir puedes para favor cuando '
  'trazer ligar fazer dizer podes quando '
  'भेजना लाना करना देना लेना बताना कृपया सकते '
  'إرسال ارسال إحضار احضار شراء اتصال من إلى الى فضلك هل يمكنك يمكن '
  'الأحد الأربعاء الإثنين '
  '${[
    for (final words in kTodoWords.values) ...[...words.today, ...words.tomorrow, ...words.weekdays.expand((d) => d), ...words.asking, ...words.urgent, ...words.stressed],
  ].join(' ')}',
);

/// [message] as a source.
TodoSource sourceOf(WeftMessage message) => TodoSource(
  roomId: message.roomId,
  eventId: message.eventId,
  at: message.timestamp,
);

bool _usable(WeftMessage message) =>
    message.eventId.isNotEmpty &&
    message.roomId.isNotEmpty &&
    !message.redacted &&
    !message.isNetworkNotice &&
    !message.isAutoReply &&
    _textOf(message).trim().isNotEmpty;

String _textOf(WeftMessage message) =>
    message.transcript?.trim().isNotEmpty ?? false
    ? message.transcript!
    : message.searchableText;

final _cjk = RegExp(r'[぀-ヿ㐀-䶿一-鿿가-힯]');
final _wordSplit = RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true);

/// The words of [text] as stems: the first five letters of each word of
/// three or more, and character pairs for runs in scripts without spaces.
Set<String> _stems(String text) {
  final out = <String>{};
  for (final word in text.toLowerCase().split(_wordSplit)) {
    if (word.isEmpty) continue;
    if (_cjk.hasMatch(word)) {
      final chars = word.runes.toList();
      for (var i = 0; i + 1 < chars.length; i++) {
        out.add(String.fromCharCodes(chars.sublist(i, i + 2)));
      }
      continue;
    }
    final letters = word.runes.toList();
    if (letters.length < 3) continue;
    out.add(String.fromCharCodes(letters.take(5)));
  }
  return out;
}

extension<T> on List<T> {
  T? lastWhereOrNull(bool Function(T) test) {
    for (var i = length - 1; i >= 0; i--) {
      if (test(this[i])) return this[i];
    }
    return null;
  }
}
