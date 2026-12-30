import 'dart:convert';

import 'package:matrix/matrix.dart' as sdk;
// The SDK's own markdown renderer, so a message with a mention is formatted
// exactly like one without: same spoilers, pills, emotes and line breaks.
// ignore: implementation_imports
import 'package:matrix/src/utils/markdown.dart' as sdk_markdown;
import 'package:weft_richtext/weft_richtext.dart';

/// A room's `@room` as the SDK reads it: not inside an address or a word.
final RegExp _roomMention = RegExp(r'(?<![A-Za-z0-9_@.+-])@room\b');

/// The `m.room.message` content for [body] when it links to a Matrix user,
/// or null when it does not and the SDK's plain send fits.
///
/// Each user link becomes a pill in the formatted body, the person's name in
/// the plain body, and their id in `m.mentions` — the part bridges read to
/// send the network's own mention. [displayNameFor] names them as the room
/// knows them; [ownUserId] is never mentioned, as the SDK never does either;
/// [replyTo] is the sender of a message being answered, whom the spec says to
/// mention.
Map<String, Object?>? mentionTextContent(
  String body, {
  String? Function(String userId)? displayNameFor,
  String? Function(String mention)? getMention,
  String? ownUserId,
  String? replyTo,
  bool convertLinebreaks = true,
  bool enableLatex = true,
}) {
  // A command (`/me`, `/shrug`) is the SDK's to run; it handles its own text.
  if (body.startsWith('/')) return null;
  final linked = linkMentions(body, displayNameFor: displayNameFor);
  if (linked.isEmpty) return null;

  final userIds = {...linked.userIds, ?replyTo}..remove(ownUserId);
  final room = _roomMention.hasMatch(linked.plain);
  return {
    'msgtype': sdk.MessageTypes.Text,
    'body': linked.plain,
    'format': 'org.matrix.custom.html',
    'formatted_body': sdk_markdown.markdown(
      linked.markdown,
      getMention: getMention,
      convertLinebreaks: convertLinebreaks,
      enableLatex: enableLatex,
    ),
    if (room || userIds.isNotEmpty)
      'm.mentions': {
        if (room) 'room': true,
        if (userIds.isNotEmpty) 'user_ids': userIds.toList(),
      },
  };
}

/// The user ids [body] links to, so their names can be looked up before
/// [mentionTextContent] needs them.
List<String> linkedUserIds(String body) => linkMentions(body).userIds;

/// [body] as a formatted body, for a message that is shown but never sent:
/// the markdown a chat message may use, without mentions or formulas. Null
/// when it holds no formatting.
String? markdownFormattedBody(String body) {
  final html = sdk_markdown.markdown(body, enableLatex: false);
  final same = html
      .replaceAll(RegExp(r'<br ?/>\n?'), '\n')
      .replaceAll('&quot;', '"');
  return same == const HtmlEscape(HtmlEscapeMode.element).convert(body)
      ? null
      : html;
}
