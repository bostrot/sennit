import 'package:weft_domain/weft_domain.dart';

import 'localisation.dart';

/// The networks and bridges a chat comes in on, as a reader would say them:
/// "WhatsApp", "WhatsApp and Signal". Null for a chat with none known.
String? chatNetworkHint(AppL10n l10n, Chat chat) {
  final names = [for (final network in chat.inboxNetworks) network.label];
  return switch (names.length) {
    0 => null,
    1 => names.single,
    2 => l10n.networkNamesTwo(names.first, names.last),
    _ => l10n.networkNamesMany(
      names.sublist(0, names.length - 1).join(l10n.listSeparator),
      names.last,
    ),
  };
}

/// Whether [chat] is one the user typing [query] is looking for.
///
/// Every word of the query has to turn up in the chat's name, a handle behind
/// it, or the name of a network it comes in on — in any case and with or
/// without accents, so "jose" finds "José" and "whatsapp anna" finds Anna on
/// WhatsApp. Phone numbers are `phoneMatchesProvider`'s.
bool chatMatchesQuery(Chat chat, String query) {
  final wanted = foldForSearch(query);
  if (wanted.isEmpty) return true;
  final haystack = [
    chat.title,
    for (final source in chat.sources) ?source.handleId,
    for (final network in chat.inboxNetworks) network.label,
  ];

  final folded = haystack.map(foldForSearch).join('\n');
  return wanted.split(' ').every(folded.contains);
}

/// Lower case, accents taken off, runs of whitespace made one space.
String foldForSearch(String value) {
  final lower = value.trim().toLowerCase();
  final out = StringBuffer();
  for (final rune in lower.runes) {
    final char = String.fromCharCode(rune);
    out.write(_unaccented[char] ?? char);
  }
  return out.toString().replaceAll(_whitespace, ' ');
}

final RegExp _whitespace = RegExp(r'\s+');

/// Lower-case Latin letters with a mark, and what they read as without it.
const Map<String, String> _unaccented = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', //
  'ă': 'a', 'ą': 'a', 'æ': 'ae', 'ç': 'c', 'ć': 'c', 'č': 'c', 'ĉ': 'c', //
  'ď': 'd', 'đ': 'd', 'ð': 'd', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', //
  'ē': 'e', 'ė': 'e', 'ę': 'e', 'ě': 'e', 'ğ': 'g', 'ģ': 'g', 'ì': 'i', //
  'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'į': 'i', 'ı': 'i', 'ķ': 'k', //
  'ł': 'l', 'ļ': 'l', 'ľ': 'l', 'ĺ': 'l', 'ñ': 'n', 'ń': 'n', 'ň': 'n', //
  'ņ': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', //
  'ō': 'o', 'ő': 'o', 'œ': 'oe', 'ŕ': 'r', 'ř': 'r', 'ś': 's', 'š': 's', //
  'ş': 's', 'ș': 's', 'ß': 'ss', 'ť': 't', 'ţ': 't', 'ț': 't', 'þ': 'th', //
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u', 'ű': 'u', //
  'ų': 'u', 'ý': 'y', 'ÿ': 'y', 'ź': 'z', 'ż': 'z', 'ž': 'z', //
};
