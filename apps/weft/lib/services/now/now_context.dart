import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart' show askingSentences;
import 'package:weft_search/weft_search.dart';

/// Something the user already told the person in front that may answer what
/// they ask.
@immutable
class NowFound {
  const NowFound({
    required this.chatId,
    required this.chatTitle,
    required this.text,
    required this.at,
  });

  final String chatId;
  final String chatTitle;

  /// The user's own words, as they wrote them.
  final String text;
  final DateTime at;

  @override
  bool operator ==(Object other) =>
      other is NowFound &&
      other.chatId == chatId &&
      other.chatTitle == chatTitle &&
      other.text == text &&
      other.at == at;

  @override
  int get hashCode => Object.hash(chatId, chatTitle, text, at);
}

/// How far back the user's own words are looked for.
const Duration kNowFoundMaxAge = Duration(days: 365);

/// The longest text offered: an address or a time, not a letter.
const int _maxChars = 160;

/// How soon after their earlier question the user's answer to it came.
const Duration _answeredWithin = Duration(minutes: 30);

/// The words of [question] worth looking for: the longest, which are the ones
/// that say what it is about in most languages.
List<String> nowSearchWords(String question) {
  final words = <String>{
    for (final match in RegExp(
      r'[\p{L}\p{N}]+',
      unicode: true,
    ).allMatches(question.toLowerCase()))
      if (match[0]!.length >= 4) match[0]!,
  }.toList()..sort((a, b) => b.length.compareTo(a.length));
  return words.take(5).toList();
}

/// Looks for what the user already told the same person about what [message]
/// asks, in the index on this device. No model is asked, and nothing is sent.
///
/// Null when [message] asks nothing: only the sentences that do are looked at,
/// so the greeting before a question finds nothing either.
///
/// Only the user's own words, and only ones with a fact in them: a number, a
/// link or an address. Two words of the question have to be in such a message,
/// or in an earlier message that it answered. [chatIds] are the ids of the
/// person's chat, and [allowed] has the last word on each message: what was
/// said to somebody else must never get past it.
Future<NowFound?> findOwnWords(
  String message, {
  required Set<String> chatIds,
  required Future<List<SearchResult>> Function(SearchQuery query) search,
  required bool Function(String senderId) isOwn,
  required bool Function(SearchResult message) allowed,
  required DateTime now,
}) async {
  final words = nowSearchWords(askingSentences(message).join(' '));
  if (words.length < 2 || chatIds.isEmpty) return null;
  final found = <String, ({SearchResult message, int words})>{};
  for (final word in words) {
    final hits = await search(
      SearchQuery(
        // l10n-ignore: a search for one word of the question, not shown.
        text: '"$word"',
        mode: SearchMode.keyword,
        chatIds: chatIds,
        limit: 60,
      ),
    );
    for (final hit in hits) {
      if (now.difference(hit.timestamp) > kNowFoundMaxAge || !allowed(hit)) {
        continue;
      }
      found[hit.eventId] = (
        message: hit,
        words: (found[hit.eventId]?.words ?? 0) + 1,
      );
    }
  }
  final ranked =
      [
        for (final hit in found.values)
          if (hit.words > 1) hit,
      ]..sort((a, b) {
        final byWords = b.words.compareTo(a.words);
        return byWords != 0
            ? byWords
            : b.message.timestamp.compareTo(a.message.timestamp);
      });
  // Each may cost another look into the index.
  for (final (:message, words: _) in ranked.take(8)) {
    if (isOwn(message.senderId)) {
      if (_saysSomething(message)) return _found(message);
      continue;
    }
    final after = await search(
      SearchQuery(
        text: '',
        chatIds: chatIds,
        after: message.timestamp,
        before: message.timestamp.add(_answeredWithin),
        limit: 20,
      ),
    );
    final answers = [
      for (final m in after)
        if (isOwn(m.senderId) && allowed(m) && _saysSomething(m)) m,
    ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    if (answers.isNotEmpty) return _found(answers.first);
  }
  return null;
}

NowFound _found(SearchResult message) => NowFound(
  chatId: message.chatId,
  chatTitle: message.chatTitle,
  text: message.body.trim(),
  at: message.timestamp,
);

bool _saysSomething(SearchResult message) {
  final text = message.body.trim();
  return message.kind == MessageKind.text &&
      message.chatTitle.trim().isNotEmpty &&
      text.length <= _maxChars &&
      !text.endsWith('?') &&
      !text.endsWith('؟') &&
      !text.endsWith('？') &&
      RegExp(r'\p{N}|://|\S@\S', unicode: true).hasMatch(text);
}
