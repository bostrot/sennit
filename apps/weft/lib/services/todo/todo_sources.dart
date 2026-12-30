import 'package:weft_domain/weft_domain.dart';

import 'todo_assistant.dart';
import 'todo_item.dart';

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
List<TodoSource> todoSourcesFor(String title, List<WeftMessage> reviewed) {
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
  return mergeTodoSources(const [], [for (final m in picked) sourceOf(m)]);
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
        TodoProposal(
          title: proposal.title,
          due: proposal.due,
          difficulty: proposal.difficulty,
          sources: todoSourcesFor(proposal.title, reviewed),
        ),
    ],
    complete: changes.complete,
    edit: {
      for (final MapEntry(key: id, value: edit) in changes.edit.entries)
        id: TodoEdit(
          title: edit.title,
          due: edit.due,
          sources: [
            ...todoSourcesFor(
              edit.title ?? titles[id] ?? '',
              reviewed,
            ).reversed.take(1),
          ],
        ),
    },
    remove: changes.remove,
  );
}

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
