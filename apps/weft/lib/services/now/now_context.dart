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
/// that say what it is about in most languages. Hindi writes with fewer
/// letters.
List<String> nowSearchWords(String question) {
  final words = <String>{
    for (final match in RegExp(
      r'[\p{L}\p{M}\p{N}]+',
      unicode: true,
    ).allMatches(question.toLowerCase()))
      if (match[0]!.length >= 4 ||
          (match[0]!.length == 3 && _devanagari.hasMatch(match[0]!)))
        match[0]!,
  }.toList()..sort((a, b) => b.length.compareTo(a.length));
  return words.take(5).toList();
}

final RegExp _devanagari = RegExp('[\u0900-\u097F]');

/// Words of greetings, and of asking how somebody is: two of them in common
/// is no answer, only another greeting.
final Set<String> _greetingWords =
    'happy merry year years christmas xmas easter diwali holidays good great '
            'morning afternoon evening night weekend week today doing going '
            'have been hope hello dear everyone your yours family with this '
            'that what well thanks thank please wish wishes best '
            'frohe frohes frohen neue neues neuen jahr jahre weihnachten '
            'ostern guten gute gutes morgen abend nacht woche wochenende heute '
            'geht euch euer eure eurer alle allen dein deine deiner deinen '
            'ihnen ihre ihrer familie hallo liebe lieben schöne schönes '
            'schönen bitte danke grüß grüße wünsche '
            'feliz felices nuevo navidad fiestas buenos buenas días noches '
            'tardes semana estás está están todos todas para vuestra hola '
            'gracias cómo '
            'bonne année joyeux joyeuses noël fêtes bonjour bonsoir journée '
            'soirée semaine comment allez vous tous toute votre famille '
            'merci '
            'novo natal festas páscoa noite tarde semana você vocês como '
            'todos família obrigado obrigada '
            'साल नया नये नववर्ष मुबारक शुभकामनाएँ शुभकामनाएं शुभ आप आपको आपके '
            'आपका परिवार कैसे कैसी नमस्ते धन्यवाद क्या '
            'سعيدة سعيد جديدة مبارك بخير وانت وأنت صباح مساء الخير النور كيف '
            'حالك مرحبا شكرا عائلتك'
        .split(RegExp(r'\s+'))
        .toSet();

bool _onlyGreets(Iterable<String> words) => words.every(
  (w) => _greetingWords.contains(w) || RegExp(r'^20\d\d$').hasMatch(w),
);

/// "your" and "my", in the languages that have a word for it in front.
const String _your =
    'your|deine?[rsnm]?|eure?[rsnm]?|ihre?[rsnm]?|tu|su|vuestr[oa]|ton|ta|'
    'votre|teu|tua|seu|sua|आपका|आपकी|तुम्हारा|तुम्हारी|तेरा|तेरी';
const String _my =
    'my|our|meine?[rsnm]?|unsere?[rsnm]?|mi|nuestr[oa]|mon|ma|notre|meu|'
    'minha|nosso|nossa|मेरा|मेरी|हमारा|हमारी';

/// What [question] asks of the user's: "address" for "What is your address?".
Set<String> _askedOfYours(String question) => {
  for (final match in RegExp(
    '(?<![\\p{L}\\p{M}])(?:$_your) ([\\p{L}\\p{M}]{3,})',
    unicode: true,
  ).allMatches(question.toLowerCase()))
    if (!_greetingWords.contains(match[1])) match[1]!,
};

bool _tellsOfMine(String body, String what) => RegExp(
  '(?<![\\p{L}\\p{M}])(?:$_my) ${RegExp.escape(what)}(?![\\p{L}\\p{M}])',
  unicode: true,
).hasMatch(body.toLowerCase());

/// Looks for what the user already told the same person about what [message]
/// asks, in the index on this device. No model is asked, and nothing is sent.
///
/// Null when [message] asks nothing: only the sentences that do are looked at,
/// so the greeting before a question finds nothing either.
///
/// Only the user's own words, and only ones with a fact in them: a number, a
/// link or an address. Two words of the question have to be in such a message,
/// or in an earlier message that it answered, and not both from a greeting;
/// where the question is for something of the user's ("your address"), it is
/// enough that they wrote of theirs ("my address"). [chatIds] are the ids of the
/// person's chat, and [allowed] has the last word on each message: what was
/// said to somebody else must never get past it. [chatTitle] is the name the
/// chat has now: the one kept with a message may be of somebody who was merged
/// into it then.
Future<NowFound?> findOwnWords(
  String message, {
  required Set<String> chatIds,
  required String chatTitle,
  required Future<List<SearchResult>> Function(SearchQuery query) search,
  required bool Function(String senderId) isOwn,
  required bool Function(SearchResult message) allowed,
  required DateTime now,
}) async {
  final asked = askingSentences(message).join(' ');
  final words = nowSearchWords(asked);
  final yours = _askedOfYours(asked);
  if ((words.length < 2 && yours.isEmpty) || chatIds.isEmpty) return null;
  NowFound tell(SearchResult message) => NowFound(
    chatId: message.chatId,
    chatTitle: chatTitle,
    text: message.body.trim(),
    at: message.timestamp,
  );
  final found = <String, ({SearchResult message, Set<String> words})>{};
  for (final word in {...words, ...yours}) {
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
        words: {...?found[hit.eventId]?.words, word},
      );
    }
  }
  final ranked =
      [
        for (final hit in found.values)
          if ((hit.words.length > 1 && !_onlyGreets(hit.words)) ||
              (isOwn(hit.message.senderId) &&
                  yours.any((what) => _tellsOfMine(hit.message.body, what))))
            hit,
      ]..sort((a, b) {
        final byWords = b.words.length.compareTo(a.words.length);
        return byWords != 0
            ? byWords
            : b.message.timestamp.compareTo(a.message.timestamp);
      });
  // Each may cost another look into the index.
  for (final (:message, words: _) in ranked.take(8)) {
    if (isOwn(message.senderId)) {
      if (_saysSomething(message)) return tell(message);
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
    if (answers.isNotEmpty) return tell(answers.first);
  }
  return null;
}

bool _saysSomething(SearchResult message) {
  final text = message.body.trim();
  return message.kind == MessageKind.text &&
      text.length <= _maxChars &&
      !text.endsWith('?') &&
      !text.endsWith('؟') &&
      !text.endsWith('？') &&
      RegExp(r'\p{N}|://|\S@\S', unicode: true).hasMatch(text);
}
