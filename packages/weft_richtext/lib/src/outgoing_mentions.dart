import 'package:meta/meta.dart';

import 'mentions.dart';
import 'span.dart';

/// A message about to be sent, with its user links turned into mentions.
///
/// What [linkMentions] returns: the same message three ways, because a Matrix
/// mention lives in three places at once. The formatted body carries the pill,
/// the plain body carries the name a client without pills shows, and
/// `m.mentions` carries who gets notified — which is also what a bridge reads
/// to turn the pill into the network's own mention.
@immutable
class LinkedMentions {
  const LinkedMentions({
    required this.plain,
    required this.markdown,
    required this.userIds,
  });

  /// The message with every user link replaced by the person's name.
  final String plain;

  /// The message with every user link written as `[name](permalink)`, ready
  /// for the markdown renderer to make a pill of.
  final String markdown;

  /// Everyone mentioned, in order of first appearance, without repeats.
  final List<String> userIds;

  /// Whether the message named nobody, so it can go out as it was written.
  bool get isEmpty => userIds.isEmpty;
}

/// The link prefixes that can name a user.
const String _userLink = r'(?:https?://matrix\.to/#/|matrix:u/)';

/// One user link in any of the three shapes a writer — usually a program
/// following the MCP tool description — puts it in: a markdown link with a
/// label, an angle-bracket autolink, or the bare url.
final RegExp _linkInText = RegExp(
  r'\[((?:[^\[\]\\]|\\.)*)\]\(\s*<?(' +
      _userLink +
      r'[^\s()<>]+)>?\s*\)' +
      r'|<(' +
      _userLink +
      r'[^\s<>]+)>' +
      r'|(' +
      _userLink +
      r'[^\s<>"()\[\]]+)',
  caseSensitive: false,
);

/// Code the writer fenced or backticked: a sample, never a ping.
final RegExp _code = RegExp(r'```[\s\S]*?(?:```|$)|`[^`\n]*`');

/// Sentence punctuation after a bare link belongs to the sentence.
final RegExp _trailingPunctuation = RegExp(r'[.,;:!?]+$');

final RegExp _markdownEscape = RegExp(r'\\(.)');
final RegExp _markdownSpecial = RegExp(r'[\\`*_~\[\]<>|@#!]');

/// Turns every link to a Matrix user in [body] into a mention of them.
///
/// Accepts `https://matrix.to/#/@alice:example.org` (raw or percent-encoded,
/// with or without `?via=`), `matrix:u/alice:example.org`, either one in angle
/// brackets, and either one as a markdown link `[Alice](…)`. Links to rooms,
/// events or anything else stay links. Links inside code stay as written.
///
/// The name shown is [displayNameFor] the user — their name in the room, so
/// the pill reads the way everyone in the room already knows them — then a
/// markdown link's own label, then the id.
LinkedMentions linkMentions(
  String body, {
  String? Function(String userId)? displayNameFor,
}) {
  final code = [for (final m in _code.allMatches(body)) (m.start, m.end)];
  bool inCode(int index) => code.any((r) => index >= r.$1 && index < r.$2);

  final plain = StringBuffer();
  final markdown = StringBuffer();
  final userIds = <String>[];
  var cursor = 0;

  for (final match in _linkInText.allMatches(body)) {
    if (inCode(match.start)) continue;

    var end = match.end;
    var url = match[2] ?? match[3];
    final label = match[1];
    if (url == null) {
      url = match[4]!;
      final tail = _trailingPunctuation.firstMatch(url);
      if (tail != null) {
        end -= tail[0]!.length;
        url = url.substring(0, tail.start);
      }
    }

    final target = mentionTargetFromUrl(url);
    if (target == null ||
        target.kind != MentionKind.user ||
        target.eventId != null) {
      continue;
    }

    final name = _nameFor(target.id, label, displayNameFor);
    final before = body.substring(cursor, match.start);
    plain
      ..write(before)
      ..write(name);
    markdown
      ..write(before)
      ..write('[${_escape(name)}](${permalinkFor(target.id)})');
    if (!userIds.contains(target.id)) userIds.add(target.id);
    cursor = end;
  }

  if (userIds.isEmpty) {
    return LinkedMentions(plain: body, markdown: body, userIds: const []);
  }
  final rest = body.substring(cursor);
  plain.write(rest);
  markdown.write(rest);
  return LinkedMentions(
    plain: plain.toString(),
    markdown: markdown.toString(),
    userIds: List.unmodifiable(userIds),
  );
}

/// The matrix.to link to [id], written the way Matrix clients and the
/// bridges write a pill's link: the id as it is, not percent-encoded.
String permalinkFor(String id) => 'https://matrix.to/#/$id';

/// The matrix.to link to one message: event [eventId] in room [roomId].
///
/// [via] names servers that can find the room for someone who is not in it
/// yet — a room id says nothing about where the room lives. Blank and
/// repeated names are dropped and at most three are kept, which keeps the
/// link short and still gives a joining server more than one to ask. Ids stay
/// as they are,
/// like [permalinkFor]; a via server is percent-encoded, because it sits in
/// a query.
String messagePermalink(
  String roomId,
  String eventId, {
  Iterable<String> via = const [],
}) {
  final servers = <String>{
    for (final server in via)
      if (server.trim().isNotEmpty) server.trim(),
  }.take(3);
  final query = servers
      .map((server) => 'via=${Uri.encodeQueryComponent(server)}')
      .join('&');
  return 'https://matrix.to/#/$roomId/$eventId${query.isEmpty ? '' : '?$query'}';
}

String _nameFor(
  String userId,
  String? label,
  String? Function(String userId)? displayNameFor,
) {
  final known = displayNameFor?.call(userId)?.trim();
  if (known != null && known.isNotEmpty) return known;
  final written = label?.replaceAllMapped(_markdownEscape, (m) => m[1]!).trim();
  // A label that is the link itself (`[https://matrix.to/…](…)`) is no name.
  if (written != null &&
      written.isNotEmpty &&
      mentionTargetFromUrl(written) == null) {
    return written;
  }
  return userId;
}

/// [name] as literal markdown text. `@`, `#` and `!` are escaped too, so a
/// name that looks like an id does not become a second pill inside the first.
String _escape(String name) =>
    name.replaceAllMapped(_markdownSpecial, (m) => '\\${m[0]}');
