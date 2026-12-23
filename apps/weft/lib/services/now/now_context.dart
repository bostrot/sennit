import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_search/weft_search.dart';

/// Something the user wrote in another chat that may answer the question in
/// front.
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

/// How soon after somebody else's question the user's answer to it came.
const Duration _answeredWithin = Duration(minutes: 30);

/// A word in this many messages at most says by itself what a message is
/// about.
const int _rare = 12;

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

/// Looks for what the user already told somebody else about [question], in
/// the index on this device. No model is asked, and nothing is sent.
///
/// Only the user's own words, and only ones with a fact in them: a number, a
/// link or an address. Either such a message shares words with the question,
/// or it answered a message that does. [allowed] keeps out the chat itself
/// and every chat that is kept from AI.
Future<NowFound?> findOwnWords(
  String question, {
  required Future<List<SearchResult>> Function(SearchQuery query) search,
  required bool Function(String senderId) isOwn,
  required bool Function(SearchResult message) allowed,
  required DateTime now,
}) async {
  final words = nowSearchWords(question);
  if (words.isEmpty) return null;
  final found = <String, ({SearchResult message, int words, bool rare})>{};
  for (final word in words) {
    final hits = await search(
      // l10n-ignore: a search for one word of the question, not shown.
      SearchQuery(text: '"$word"', mode: SearchMode.keyword, limit: 60),
    );
    for (final hit in hits) {
      if (now.difference(hit.timestamp) > kNowFoundMaxAge || !allowed(hit)) {
        continue;
      }
      final before = found[hit.eventId];
      found[hit.eventId] = (
        message: hit,
        words: (before?.words ?? 0) + 1,
        rare: (before?.rare ?? false) || hits.length <= _rare,
      );
    }
  }
  final ranked = found.values.toList()
    ..sort((a, b) {
      final byWords = b.words.compareTo(a.words);
      return byWords != 0
          ? byWords
          : b.message.timestamp.compareTo(a.message.timestamp);
    });
  // Each may cost another look into the index.
  for (final hit in ranked.take(8)) {
    final message = hit.message;
    if (isOwn(message.senderId)) {
      if ((hit.words > 1 || hit.rare) && _saysSomething(message)) {
        return _found(message);
      }
      continue;
    }
    if (hit.words < 2) continue;
    final after = await search(
      SearchQuery(
        text: '',
        chatIds: {message.chatId},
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
