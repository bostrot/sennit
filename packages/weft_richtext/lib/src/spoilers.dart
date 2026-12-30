import 'package:weft_domain/weft_domain.dart';

import 'mentions.dart' show renameMentions;
import 'parse.dart';
import 'span.dart';

/// What a sent message's plain `body` says in place of a spoiler.
///
/// The shape the Matrix spec gives for a spoiler's fallback, minus the upload
/// it suggests: `body` is what a push notification, a client without HTML and
/// a plain-text bridge show, and none of those should give the secret away.
/// English on purpose, like the spec's own example — it is read by whoever
/// receives the message, in whatever language their client speaks, and it is
/// also the marker [editableMessageText] finds again to rebuild the draft.
const String spoilerFallback = '[Spoiler]';

/// Whether anything in [document] is under a spoiler.
bool hasSpoiler(RichDocument document) => spoilerTexts(document).isNotEmpty;

/// [document] with each spoiler replaced by one run reading [mask].
///
/// A spoiler is a maximal stretch of hidden content: runs, mention pills and
/// emoji that carry [RichStyle.spoiler], with line breaks between two of them
/// counted in. One mask per stretch rather than per run, so a spoiler with a
/// bold word in the middle is still one "[Spoiler]", and the length of the
/// secret does not show through either.
RichDocument hideSpoilers(RichDocument document, String mask) =>
    RichDocument(_walk(document.children, (_) => RichTextRun(mask)));

/// The plain text of each spoiler in [document], in document order and
/// grouped as [hideSpoilers] groups them.
List<String> spoilerTexts(RichDocument document) {
  final found = <String>[];
  _walk(document.children, (text) {
    found.add(text);
    return RichTextRun(text);
  });
  return found;
}

List<RichSpan> _walk(
  List<RichSpan> spans,
  RichSpan Function(String hidden) replace,
) {
  final out = <RichSpan>[];
  for (var i = 0; i < spans.length; i++) {
    final span = spans[i];
    if (_hidden(span)) {
      final text = StringBuffer(span.plainText);
      // Gather the rest of the stretch: more hidden spans, and line breaks
      // only when hidden content follows them.
      while (i + 1 < spans.length) {
        final next = spans[i + 1];
        if (_hidden(next)) {
          text.write(next.plainText);
          i++;
        } else if (next is RichLineBreak &&
            i + 2 < spans.length &&
            _hidden(spans[i + 2])) {
          text
            ..write('\n')
            ..write(spans[i + 2].plainText);
          i += 2;
        } else {
          break;
        }
      }
      out.add(replace(text.toString()));
      continue;
    }
    out.add(switch (span) {
      RichLink() => RichLink(
        url: span.url,
        children: _walk(span.children, replace),
        inferred: span.inferred,
      ),
      RichBlock() when span.kind != RichBlockKind.codeBlock => RichBlock(
        kind: span.kind,
        children: _walk(span.children, replace),
        level: span.level,
        language: span.language,
        start: span.start,
      ),
      _ => span,
    });
  }
  return out;
}

bool _hidden(RichSpan span) => switch (span) {
  RichTextRun(:final style) => style.spoiler,
  RichMention(:final style) => style.spoiler,
  RichImage(:final style) => style.spoiler,
  // A link whose every word is hidden is hidden; one that is only partly
  // covered keeps its uncovered words and is walked into instead.
  RichLink(:final children) => children.isNotEmpty && children.every(_hidden),
  RichLineBreak() || RichRule() || RichBlock() => false,
};

/// The plain `body` to send beside [formattedBody], which [body] — the
/// composer's markdown — was rendered to.
///
/// [body] itself when nothing is spoilered. Otherwise each `||spoiler||` in
/// the markdown becomes [spoilerFallback] and the rest is left as written,
/// which is what the body of a message without a spoiler already is. When the
/// spoilers in the markdown cannot be matched one to one with the ones the
/// renderer made, the body is the formatted body's plain text instead, with
/// every spoiler masked: losing the markdown is better than leaking a secret.
String spoilerFallbackBody({
  required String body,
  required String formattedBody,
}) {
  final document = parseFormattedBody(formattedBody, body);
  final spoilers = spoilerTexts(document);
  if (spoilers.isEmpty) return body;
  final ranges = markdownSpoilerRanges(body);
  if (ranges.length != spoilers.length) {
    return hideSpoilers(document, spoilerFallback).plainText;
  }
  final out = StringBuffer();
  var at = 0;
  for (final (start, end) in ranges) {
    out
      ..write(body.substring(at, start))
      ..write(spoilerFallback);
    at = end;
  }
  out.write(body.substring(at));
  return out.toString();
}

/// Where `||spoilers||` sit in [markdown], as `(start, end)` offsets that
/// include the bars.
///
/// A scanner rather than a parse, kept to the rules that matter for the
/// SDK's spoiler syntax: an escaped character is text, code spans are
/// verbatim, a run of exactly two bars opens when text follows it and closes
/// when text precedes it, and a blank line ends a paragraph and with it any
/// spoiler left open. [spoilerFallbackBody] checks the count against the
/// rendered HTML, so a miss here costs markdown in the body, never a secret.
List<(int, int)> markdownSpoilerRanges(String markdown) {
  final ranges = <(int, int)>[];
  int? open;
  var i = 0;
  bool space(int at) =>
      at < 0 || at >= markdown.length || markdown[at].trim().isEmpty;
  while (i < markdown.length) {
    final c = markdown[i];
    if (c == r'\') {
      i += 2;
      continue;
    }
    if (c == '`') {
      final run = _runOf(markdown, i, '`');
      final close = _closingRun(markdown, i + run, '`', run);
      i = close == null ? i + run : close + run;
      continue;
    }
    if (c == '|') {
      final run = _runOf(markdown, i, '|');
      if (run == 2) {
        if (open != null && !space(i - 1)) {
          ranges.add((open, i + 2));
          open = null;
        } else if (!space(i + 2)) {
          open = i;
        }
      }
      i += run;
      continue;
    }
    if (c == '\n' && markdown.startsWith(RegExp(r'\n[ \t]*\n'), i)) {
      open = null;
    }
    i++;
  }
  return ranges;
}

int _runOf(String text, int start, String char) {
  var end = start;
  while (end < text.length && text[end] == char) {
    end++;
  }
  return end - start;
}

int? _closingRun(String text, int from, String char, int length) {
  var i = from;
  while (i < text.length) {
    if (text[i] == char) {
      final run = _runOf(text, i, char);
      if (run == length) return i;
      i += run;
    } else {
      i++;
    }
  }
  return null;
}

/// The text to put back in the composer to edit a message: its [body], with
/// each [spoilerFallback] turned back into the `||spoiler||` it stood for.
///
/// The body is the sender's markdown, which is why editing starts from it;
/// but a spoiler's words are only in [formattedBody]. They come back in order,
/// one per fallback, as plain text inside bars — formatting inside a spoiler
/// is the one thing an edit loses. When the two do not line up — a body that
/// happens to say "[Spoiler]" itself — the body is returned as it is.
String editableMessageText({required String body, String? formattedBody}) {
  final own = stripReplyFallback(body);
  if (formattedBody == null || !own.contains(spoilerFallback)) return own;
  final spoilers = spoilerTexts(parseFormattedBody(formattedBody, own));
  final pieces = own.split(spoilerFallback);
  if (spoilers.isEmpty || pieces.length - 1 != spoilers.length) return own;
  final out = StringBuffer(pieces.first);
  for (var i = 0; i < spoilers.length; i++) {
    out
      ..write('||')
      ..write(escapeSpoilerText(spoilers[i]))
      ..write('||')
      ..write(pieces[i + 1]);
  }
  return out.toString();
}

/// [text] made safe to put between `||` bars.
///
/// The SDK reads `||reason|text||` as a spoiler with a reason, so a bar in
/// the secret itself would cut it in two and send its first half as the
/// reason. Escaped, it stays a bar.
String escapeSpoilerText(String text) => text.replaceAll('|', r'\|');

/// Whether the composer's [markdown] could render a spoiler, so its event has
/// to be built with [withSpoilerFallback] rather than sent as typed.
///
/// A command (`/me`, `/shrug`) is the SDK's to run and is never one.
bool mayHaveSpoiler(String markdown) =>
    !markdown.startsWith('/') && markdown.contains('||');

/// `m.room.message` [content] with its `body` made safe for a spoiler in its
/// `formatted_body` — see [spoilerFallbackBody]. Anything else is returned
/// unchanged.
Map<String, Object?> withSpoilerFallback(Map<String, Object?> content) {
  final html = content['formatted_body'];
  final body = content['body'];
  if (html is! String || body is! String) return content;
  if (!html.contains('data-mx-spoiler')) return content;
  return {
    ...content,
    'body': spoilerFallbackBody(body: body, formattedBody: html),
  };
}

/// [message] for a one-line preview: its body, unless a spoiler is in it.
/// Then the body is the formatted text with each spoiler as [spoilerFallback]
/// — another client's plain body may spell the secret out. A merged contact it
/// mentions is called what the user calls them.
WeftMessage spoilerSafePreview(WeftMessage message) {
  final formatted = message.formattedBody;
  final names = message.mentionNames;
  if (names.isEmpty &&
      (formatted == null || !formatted.contains('data-mx-spoiler'))) {
    return message;
  }
  final document = parseMessageDocument(
    body: message.body,
    formattedBody: formatted,
  );
  if (!hasSpoiler(document) && names.isEmpty) return message;
  return message.copyWith(
    body: hideSpoilers(
      renameMentions(document, names),
      spoilerFallback,
    ).plainText,
  );
}
