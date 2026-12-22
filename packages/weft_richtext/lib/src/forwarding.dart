import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart' show stripReplyFallback;

import 'parse.dart';
import 'span.dart';

/// A text message as it goes out again: forwarded to other conversations.
///
/// Carries the original's own two bodies rather than a re-rendering of them,
/// so bold, links, spoilers, pills and custom emoji (`<img src="mxc://…">`)
/// arrive the way they were sent, and each bridge converts them for its
/// network exactly as it would the original. Only the reply fallback is
/// taken out: a forward is not a reply, and the quote would show as part of
/// the words.
@immutable
class FormattedText {
  const FormattedText({
    required this.body,
    required this.formattedBody,
    this.userIds = const [],
  });

  /// From the wire shape [toJson] writes; null when [json] is not one.
  static FormattedText? fromJson(Object? json) {
    if (json is! Map) return null;
    final body = json['body'];
    final html = json['formattedBody'];
    if (body is! String || html is! String) return null;
    return FormattedText(
      body: body,
      formattedBody: html,
      userIds: [
        for (final id in (json['userIds'] as List?) ?? const [])
          if (id is String) id,
      ],
    );
  }

  /// The plain `body`, reply fallback removed.
  final String body;

  /// The `org.matrix.custom.html` body, `<mx-reply>` removed.
  final String formattedBody;

  /// The people the pills name, for `m.mentions`. Never `@room`: a forward
  /// of an announcement must not ping everyone in the conversation it lands
  /// in.
  final List<String> userIds;

  /// The `m.room.message` content.
  ///
  /// `m.mentions` is always present, even empty, because its presence is what
  /// tells a server to stop matching the words against display names — the
  /// forwarded text may name someone it was never meant to notify.
  Map<String, Object?> toContent() => {
    'msgtype': 'm.text',
    'body': body,
    'format': 'org.matrix.custom.html',
    'formatted_body': formattedBody,
    'm.mentions': {if (userIds.isNotEmpty) 'user_ids': userIds},
  };

  Map<String, Object?> toJson() => {
    'body': body,
    'formattedBody': formattedBody,
    if (userIds.isNotEmpty) 'userIds': userIds,
  };

  @override
  bool operator ==(Object other) =>
      other is FormattedText &&
      other.body == body &&
      other.formattedBody == formattedBody &&
      const ListEquality<String>().equals(other.userIds, userIds);

  @override
  int get hashCode => Object.hash(
    body,
    formattedBody,
    const ListEquality<String>().hash(userIds),
  );
}

final RegExp _mxReply = RegExp(
  r'<mx-reply\b[^>]*>[\s\S]*?</mx-reply\s*>',
  caseSensitive: false,
);

/// [body] and [formattedBody] ready to send on, or null when there is no
/// formatting to keep and the plain send already carries everything.
FormattedText? forwardableText({required String body, String? formattedBody}) {
  if (formattedBody == null) return null;
  final html = formattedBody.replaceAll(_mxReply, '').trim();
  final plain = stripReplyFallback(body).trim();
  if (html.isEmpty || plain.isEmpty) return null;
  final document = parseFormattedBody(html, plain);
  final userIds = <String>{
    for (final mention in document.mentions)
      if (mention.kind == MentionKind.user) mention.targetId,
  };
  return FormattedText(
    body: plain,
    formattedBody: html,
    userIds: userIds.toList(),
  );
}

/// [document] written as the markdown Sennit's composer sends, or null when
/// it has no formatting the composer could carry and its plain text is all
/// there is.
///
/// What a copy inside Sennit puts back when it is pasted into the composer:
/// `**bold**`, `*italic*`, `~~struck~~`, `` `code` ``, `||spoiler||`, links,
/// quotes, lists and code blocks, and a mention as the `[name](permalink)`
/// link the send turns back into a pill. A custom emoji becomes its name —
/// the composer has no way to write an image. Underline has no markdown and
/// is dropped.
String? composerMarkdown(RichDocument document) {
  if (!_hasFormatting(document.children)) return null;
  final out = _blocks(document.children).trim();
  return out.isEmpty ? null : out;
}

bool _hasFormatting(List<RichSpan> spans) {
  for (final span in spans) {
    switch (span) {
      case RichTextRun(:final style):
        if (_carried(style)) return true;
      case RichImage(:final style):
        if (style.spoiler) return true;
      case RichMention(:final kind):
        if (kind != MentionKind.roomWide) return true;
      case RichLink(:final inferred):
        if (!inferred) return true;
      case RichRule():
        return true;
      case RichBlock(:final kind, :final children):
        if (kind != RichBlockKind.paragraph) return true;
        if (_hasFormatting(children)) return true;
      case RichLineBreak():
        break;
    }
  }
  return false;
}

bool _carried(RichStyle style) =>
    style.bold ||
    style.italic ||
    style.strikethrough ||
    style.code ||
    style.spoiler;

/// Top-level or nested blocks, a blank line apart; inline runs between them
/// gathered into one paragraph.
String _blocks(List<RichSpan> spans) {
  final parts = <String>[];
  final inline = <RichSpan>[];
  void flush() {
    if (inline.isEmpty) return;
    final text = _inline(inline).trim();
    if (text.isNotEmpty) parts.add(text);
    inline.clear();
  }

  for (final span in spans) {
    if (span is RichBlock) {
      flush();
      final text = _block(span);
      if (text.trim().isNotEmpty) parts.add(text);
    } else if (span is RichRule) {
      flush();
      parts.add('---');
    } else {
      inline.add(span);
    }
  }
  flush();
  return parts.join('\n\n');
}

String _block(RichBlock block) {
  switch (block.kind) {
    case RichBlockKind.paragraph:
    case RichBlockKind.listItem:
      return _blocks(block.children);
    case RichBlockKind.heading:
      final level = block.level.clamp(1, 6);
      return '${'#' * level} ${_inline(block.children).trim()}';
    case RichBlockKind.blockquote:
      return _prefixLines(_blocks(block.children), '> ', '> ');
    case RichBlockKind.codeBlock:
      final code = block.plainText.replaceAll(RegExp(r'\n+$'), '');
      return '```${block.language ?? ''}\n$code\n```';
    case RichBlockKind.bulletList:
    case RichBlockKind.orderedList:
      final ordered = block.kind == RichBlockKind.orderedList;
      final items = block.children.whereType<RichBlock>().toList();
      return [
        for (final (i, item) in items.indexed)
          () {
            final marker = ordered ? '${block.start + i}. ' : '- ';
            return _prefixLines(
              _blocks(item.children),
              marker,
              ' ' * marker.length,
            );
          }(),
      ].join('\n');
  }
}

String _prefixLines(String text, String first, String rest) {
  final lines = text.split('\n');
  return [
    for (final (i, line) in lines.indexed)
      line.isEmpty
          ? (i == 0 ? first : rest).trimRight()
          : '${i == 0 ? first : rest}$line',
  ].join('\n');
}

String _inline(List<RichSpan> spans) {
  final out = StringBuffer();
  // Adjacent runs in one style are one piece of formatting: `**a****b**`
  // would read as nothing at all.
  final merged = <RichSpan>[];
  for (final span in spans) {
    final last = merged.lastOrNull;
    if (span is RichTextRun &&
        last is RichTextRun &&
        last.style == span.style) {
      merged[merged.length - 1] = RichTextRun(
        last.text + span.text,
        style: span.style,
      );
    } else {
      merged.add(span);
    }
  }
  for (final span in merged) {
    switch (span) {
      case RichTextRun(:final text, :final style):
        out.write(_styled(text, style));
      case RichLineBreak():
        out.write('\n');
      case RichImage(:final alt, :final style):
        out.write(_styled(alt, style));
      case RichMention(
        :final kind,
        :final display,
        :final targetId,
        :final style,
      ):
        final text = switch (kind) {
          MentionKind.roomWide => '@room',
          _ => '[${_escapeLabel(display)}](https://matrix.to/#/$targetId)',
        };
        out.write(_wrap(text, style));
      case RichLink(:final url, :final children, :final inferred):
        final label = _inline(children);
        final plain = children.map((c) => c.plainText).join();
        out.write(
          inferred || plain == url
              ? url
              : '[${label.trim()}](${_escapeUrl(url)})',
        );
      case RichRule():
        out.write('\n---\n');
      case RichBlock():
        out.write(_block(span));
    }
  }
  return out.toString();
}

/// [text] in [style]'s markers, with the whitespace at either end left
/// outside them: `** bold**` is not bold in any markdown.
String _styled(String text, RichStyle style) {
  if (text.isEmpty) return '';
  if (!_carried(style)) return _escape(text);
  final lead = RegExp(r'^\s*').stringMatch(text)!;
  final trail = RegExp(r'\s*$').stringMatch(text.substring(lead.length))!;
  final core = text.substring(lead.length, text.length - trail.length);
  if (core.isEmpty) return text;
  final inner = style.code ? _codeSpan(core) : _escape(core);
  return '$lead${_wrap(inner, style)}$trail';
}

String _wrap(String text, RichStyle style) {
  var out = text;
  if (style.italic) out = '*$out*';
  if (style.bold) out = '**$out**';
  if (style.strikethrough) out = '~~$out~~';
  if (style.spoiler) out = '||$out||';
  return out;
}

String _codeSpan(String code) {
  final ticks = RegExp('`+')
      .allMatches(code)
      .fold<int>(
        0,
        (longest, m) =>
            m.group(0)!.length > longest ? m.group(0)!.length : longest,
      );
  final fence = '`' * (ticks + 1);
  final pad = code.startsWith('`') || code.endsWith('`') ? ' ' : '';
  return '$fence$pad$code$pad$fence';
}

/// The characters that would otherwise start formatting of their own.
final RegExp _special = RegExp(r'([\\`*_~|\[\]<>])');

String _escape(String text) =>
    text.replaceAllMapped(_special, (m) => '\\${m.group(1)}');

String _escapeLabel(String text) =>
    text.replaceAllMapped(RegExp(r'([\\\[\]])'), (m) => '\\${m.group(1)}');

String _escapeUrl(String url) =>
    url.replaceAll('(', '%28').replaceAll(')', '%29').replaceAll(' ', '%20');
