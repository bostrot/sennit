import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart' show PeopleLookup, nobodyKnown;

import 'parse.dart' show parseMessageDocument;
import 'span.dart';

/// What a permalink points at, once it has been unpicked.
@immutable
class MentionTarget {
  const MentionTarget(this.id, this.kind, {this.eventId});

  /// `@alice:example.org`, `#room:example.org`, `!abc:example.org`, or the
  /// literal `@room`.
  final String id;

  final MentionKind kind;

  /// `$event` when the link names one message in the room
  /// (`matrix.to/#/!abc:example.org/$event`), null when it names the room.
  final String? eventId;

  @override
  bool operator ==(Object other) =>
      other is MentionTarget &&
      other.id == id &&
      other.kind == kind &&
      other.eventId == eventId;

  @override
  int get hashCode => Object.hash(id, kind, eventId);

  @override
  String toString() =>
      'MentionTarget($id, $kind${eventId == null ? '' : ', $eventId'})';
}

/// Matches the two shapes a mention takes inside plain text.
///
/// A permalink written out in full (which is what a client that cannot make
/// pills sends, and what every bridge sends) and the bare `@room`. The
/// lookbehind keeps `foo@room` and an email local part from becoming a
/// room-wide ping, which would be a notification the sender never asked for.
final RegExp _mentionInText = RegExp(
  r'https?://matrix\.to/#/[^\s<>"]+'
  r'|matrix:(?:u|r|roomid)/[^\s<>"]+'
  r'|(?<![A-Za-z0-9_@.+-])@room\b',
);

/// Trailing punctuation that belongs to the sentence, not the permalink.
final RegExp _trailingPunctuation = RegExp(r'[.,;:!?)\]}>]+$');

/// Resolves a matrix.to permalink or a `matrix:` uri to what it names.
///
/// Returns null for anything else, including a matrix.to url with an empty or
/// unrecognised fragment — a link that does not name a user or a room is an
/// ordinary link and stays one.
MentionTarget? mentionTargetFromUrl(String url) {
  final Uri uri;
  try {
    uri = Uri.parse(url.trim());
  } on FormatException {
    return null;
  }

  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'matrix') return _fromMatrixUri(uri);
  if (scheme != 'http' && scheme != 'https') return null;
  if (uri.host.toLowerCase() != 'matrix.to') return null;

  // Ids are percent-encoded by well-behaved clients (`%40alice%3Aexample.org`)
  // and written raw by everyone else, so decode and accept both.
  final parts = uri.fragment
      .split('?')
      .first
      .split('/')
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) return null;

  final target = _fromId(_decode(parts.first));
  if (target == null || parts.length < 2) return target;
  return _withEvent(target, _decode(parts[1]));
}

/// [target] narrowed to [eventId], when that is a room and an event id.
///
/// A user link has nothing after the id worth keeping, and a second part that
/// is not `$…` is not an event; both leave the link naming what it named.
MentionTarget _withEvent(MentionTarget target, String eventId) {
  if (target.kind != MentionKind.roomAlias &&
      target.kind != MentionKind.roomId) {
    return target;
  }
  if (eventId.length < 2 || !eventId.startsWith(r'$')) return target;
  return MentionTarget(target.id, target.kind, eventId: eventId);
}

/// Rewrites [document] so every permalink and every `@room` is a mention span.
///
/// [parseFormattedBody] already does this for anchors as it walks, so running
/// this over a parsed document is idempotent. It earns its keep on the *plain*
/// path — a body with no `formatted_body` at all, which is what most bridges
/// send — where a permalink arrives as bare text and would otherwise render as
/// a wall of url that the reader has to decode by eye.
RichDocument parseMentions(RichDocument document) =>
    RichDocument(_resolveSpans(document.children));

List<RichSpan> _resolveSpans(List<RichSpan> spans) {
  final out = <RichSpan>[];
  for (final span in spans) {
    switch (span) {
      case RichTextRun():
        out.addAll(_resolveTextRun(span));
      case RichLink():
        final target = mentionTargetFromUrl(span.url);
        if (target != null) {
          final display = span.plainText.trim();
          out.add(
            RichMention(
              targetId: target.id,
              display: display.isEmpty ? target.id : display,
              kind: target.kind,
              eventId: target.eventId,
            ),
          );
        } else {
          out.add(
            RichLink(
              url: span.url,
              children: _resolveSpans(span.children),
              inferred: span.inferred,
            ),
          );
        }
      case RichBlock():
        // Code blocks are text the sender wrote as code; a permalink inside one
        // is a sample, not a ping.
        if (span.kind == RichBlockKind.codeBlock) {
          out.add(span);
        } else {
          out.add(
            RichBlock(
              kind: span.kind,
              children: _resolveSpans(span.children),
              level: span.level,
              language: span.language,
              start: span.start,
            ),
          );
        }
      case RichMention() || RichLineBreak() || RichRule() || RichImage():
        out.add(span);
    }
  }
  return out;
}

/// [document] with the people in [names], by user id, called that instead of
/// what the sender's client wrote. See `WeftMessage.mentionNames`.
RichDocument renameMentions(RichDocument document, Map<String, String> names) =>
    names.isEmpty
    ? document
    : RichDocument(_renameSpans(document.children, names));

List<RichSpan> _renameSpans(
  List<RichSpan> spans,
  Map<String, String> names,
) => [
  for (final span in spans)
    switch (span) {
      RichMention(kind: MentionKind.user) => switch (names[span.targetId]) {
        null => span,
        final name => RichMention(
          targetId: span.targetId,
          // "@anna" stays an "@Anna", as the sender's app writes them.
          display: span.display.startsWith('@') && span.display != span.targetId
              ? '@$name'
              : name,
          kind: span.kind,
          eventId: span.eventId,
          style: span.style,
        ),
      },
      RichLink() => RichLink(
        url: span.url,
        children: _renameSpans(span.children, names),
        inferred: span.inferred,
      ),
      RichBlock() => RichBlock(
        kind: span.kind,
        children: _renameSpans(span.children, names),
        level: span.level,
        language: span.language,
        start: span.start,
      ),
      _ => span,
    },
];

/// What [people] calls the merged contacts a message mentions, for
/// `WeftMessage.mentionNames`. Parses only a message that links to a user.
Map<String, String> mentionNamesIn({
  required String body,
  required String? formattedBody,
  required PeopleLookup people,
}) {
  if (identical(people, nobodyKnown)) return const {};
  if (!_userLink.hasMatch(formattedBody ?? body)) return const {};
  final document = parseMessageDocument(
    body: body,
    formattedBody: formattedBody,
  );
  return {
    for (final mention in document.mentions)
      if (mention.kind == MentionKind.user)
        if (people(mention.targetId) case final person?)
          mention.targetId: person.name,
  };
}

/// A link to a user, raw or percent-encoded: `matrix.to/#/@…`, `matrix:u/…`.
final RegExp _userLink = RegExp(
  r'matrix\.to/#/(@|%40)|matrix:u/',
  caseSensitive: false,
);

List<RichSpan> _resolveTextRun(RichTextRun run) {
  if (run.style.code) return [run];

  final matches = _mentionInText.allMatches(run.text).toList();
  if (matches.isEmpty) return [run];

  final out = <RichSpan>[];
  var cursor = 0;
  for (final match in matches) {
    var text = match[0]!;
    var end = match.end;
    // `…/@alice:example.org.` — the full stop ends the sentence, not the id.
    final tail = _trailingPunctuation.firstMatch(text);
    if (tail != null && text != '@room') {
      end -= tail[0]!.length;
      text = text.substring(0, tail.start);
    }

    final target = text == '@room'
        ? const MentionTarget('@room', MentionKind.roomWide)
        : mentionTargetFromUrl(text);
    if (target == null) continue;

    if (match.start > cursor) {
      out.add(
        RichTextRun(run.text.substring(cursor, match.start), style: run.style),
      );
    }
    out.add(
      RichMention(
        targetId: target.id,
        display: target.kind == MentionKind.roomWide ? '@room' : target.id,
        kind: target.kind,
        eventId: target.eventId,
        style: run.style,
      ),
    );
    cursor = end;
  }

  if (out.isEmpty) return [run];
  if (cursor < run.text.length) {
    out.add(RichTextRun(run.text.substring(cursor), style: run.style));
  }
  return out;
}

MentionTarget? _fromMatrixUri(Uri uri) {
  final parts = uri.path.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.length < 2) return null;
  final id = _decode(parts[1]);
  if (id.isEmpty) return null;
  final target = switch (parts[0]) {
    'u' => MentionTarget('@$id', MentionKind.user),
    'r' => MentionTarget('#$id', MentionKind.roomAlias),
    'roomid' => MentionTarget('!$id', MentionKind.roomId),
    _ => null,
  };
  // `matrix:roomid/abc:example.org/e/event` — MSC2312 writes the event
  // without its sigil.
  if (target == null || parts.length < 4 || parts[2] != 'e') return target;
  return _withEvent(target, '\$${_decode(parts[3])}');
}

MentionTarget? _fromId(String id) {
  if (id.length < 2) return null;
  return switch (id[0]) {
    '@' => MentionTarget(id, MentionKind.user),
    '#' => MentionTarget(id, MentionKind.roomAlias),
    '!' => MentionTarget(id, MentionKind.roomId),
    _ => null,
  };
}

String _decode(String value) {
  try {
    return Uri.decodeComponent(value);
  } on ArgumentError {
    // A stray `%` in an id is not worth losing the mention over.
    return value;
  } on FormatException {
    // Nor are escapes that are not text, such as `%FF`.
    return value;
  }
}
