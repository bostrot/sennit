/// Renders a parsed [RichDocument] inside a chat bubble.
///
/// This is the only place in the app that turns Matrix's formatted bodies into
/// pixels, and it deliberately takes an *already parsed* document rather than a
/// string. `parseFormattedBody` is the security boundary — it is what refuses a
/// `javascript:` href and drops a `<script>` subtree — and a widget that took
/// HTML would be a second door into the renderer that could be opened without
/// going through it. Everything here works from [RichSpan], which has no field
/// an arbitrary attribute could survive in.
///
/// The consequence worth stating: a [RichLink] is tappable *because it exists*.
/// The parser only ever constructs one for an href that passed the scheme
/// allowlist, so this widget attaches a recogniser to every link it is given
/// without re-checking, and there is exactly one place where that check can be
/// got wrong.
///
/// Nothing here is Matrix-aware beyond that. It lives in the app rather than in
/// `weft_design` because the design system takes plain `weft_domain` values and
/// knows nothing about `RichSpan`.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

import '../../app/hot_path.dart';
import '../../app/localisation.dart';
import 'link_actions_sheet.dart';
import 'search_marks.dart';

/// Monospace stack for code, inline and block.
///
/// Sennit ships no fonts of its own, so this is a fallback chain rather than a
/// family: `monospace` resolves on Android and in tests, the rest cover the
/// desktops and iOS where it does not.
const List<String> _monospace = [
  'monospace',
  'Menlo',
  'Consolas',
  'Courier New',
];

/// Heading scale by level, relative to the body size.
///
/// Compressed compared to a document's: a bubble is 520 logical pixels wide and
/// an `<h1>` at web proportions would be a shout that pushes the rest of the
/// conversation off the screen.
const List<double> _headingScale = [1.42, 1.30, 1.18, 1.10, 1.04, 1.0];

/// The parsed form of a message body, memoised.
///
/// Parsing is not free — it is an HTML parse plus two tree walks — and a
/// `ListView.builder` rebuilds a bubble every time it scrolls back into view.
/// Without the cache the cost is paid per frame per bubble, which is the same
/// shape of problem the search-index write had in the chat view.
///
/// Keyed by `(roomId, eventId)` and *validated* against the body and formatted
/// body, so an edit that lands on an event already in the cache re-parses
/// rather than rendering the words it used to say. Eviction is first-inserted
/// rather than least-recently-used: the access pattern is a scroll, so the
/// oldest entry is almost always the furthest from the viewport, and a true LRU
/// would cost a reordering write on every hit.
RichDocument messageDocument(WeftMessage message) =>
    messageContent(message).document;

/// [messageDocument] together with the buttons a bridge wrote out as text —
/// see [splitBridgeButtons]. The same cache entry serves both, so the bubble
/// asking for its buttons costs nothing the text did not already pay for.
MessageContent messageContent(WeftMessage message) {
  final key = '${message.roomId}\u0000${message.eventId}';
  final hit = _documentCache[key];
  if (hit != null &&
      hit.body == message.body &&
      hit.formattedBody == message.formattedBody &&
      mapEquals(hit.mentionNames, message.mentionNames)) {
    return hit.content;
  }

  final content = HotPath.measure('richtext.parse', () {
    final sent = parseMessageContent(
      body: message.body,
      formattedBody: message.formattedBody,
    );
    return message.mentionNames.isEmpty
        ? sent
        : MessageContent(
            renameMentions(sent.document, message.mentionNames),
            buttons: sent.buttons,
          );
  });
  if (_documentCache.length >= _documentCacheLimit) {
    _documentCache.remove(_documentCache.keys.first);
  }
  _documentCache[key] = _CachedDocument(
    message.body,
    message.formattedBody,
    message.mentionNames,
    content,
  );
  return content;
}

/// [message] as it was sent, for text that leaves the app: whom it
/// mentions goes by the sender's name for them, not by the user's own. See
/// `WeftMessage.mentionNames`.
RichDocument sentDocument(WeftMessage message) => message.mentionNames.isEmpty
    ? messageDocument(message)
    : parseMessageContent(
        body: message.body,
        formattedBody: message.formattedBody,
      ).document;

/// Parses one body into a document, reply fallback and all.
///
/// A one-line alias for [parseMessageDocument] kept for the call sites in this
/// feature. The composition itself lives in `weft_richtext` because the bubble
/// is not its only consumer: the search index and notification bodies take
/// [RichDocument.plainText] off the same function, so what the reader sees,
/// what is findable, and what the shade says can never disagree.
RichDocument parseMessageBody({required String body, String? formattedBody}) =>
    parseMessageDocument(body: body, formattedBody: formattedBody);

/// Empties the document cache. Tests only: a fixture reusing an event id with
/// different text would otherwise render the previous test's message.
@visibleForTesting
void clearMessageDocumentCache() => _documentCache.clear();

/// Whether [label] is pretending to be somewhere other than [destination].
///
/// The parser guarantees a link's *scheme* is safe. It cannot guarantee the
/// sender was honest, and it is not supposed to: an anchor reading
/// `bank.example` that points at `bank.example.evil.test` is well-formed HTML
/// with a permitted scheme. Formatted bodies arrive from bridged networks and
/// from anyone who can get an event into a room, so the one case worth stopping
/// is the one where the reader has been shown a host and sent to a different
/// one.
///
/// Only labels that look like a url are considered. A link written as "the
/// agenda" claims nothing about where it goes and asking about it would train
/// the reader to dismiss the question — which is how a confirmation stops
/// working. Host comparison ignores a leading `www.`, since `www.example.com`
/// and `example.com` are the same promise.
bool linkLabelMisleads(String label, Uri destination) {
  // An address written out is the address it opens; the host check below would
  // read `service@example.org` as a claim to a host a `mailto:` does not have.
  if (destination.scheme.toLowerCase() == 'mailto' &&
      label.trim().toLowerCase() == destination.path.toLowerCase()) {
    return false;
  }
  final claimed = _hostClaimedBy(label);
  if (claimed == null) return false;
  return claimed != _bareHost(destination.host);
}

/// The host a piece of anchor text is claiming, or null when it claims none.
String? _hostClaimedBy(String label) {
  final trimmed = label.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return null;

  final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
  final uri = Uri.tryParse(withScheme);
  if (uri == null || uri.host.isEmpty) return null;
  // A bare word is not a claim; a dot is what makes it look like a hostname.
  if (!uri.host.contains('.')) return null;
  return _bareHost(uri.host);
}

String _bareHost(String host) {
  final lower = host.toLowerCase();
  return lower.startsWith('www.') ? lower.substring(4) : lower;
}

const int _documentCacheLimit = 256;
final Map<String, _CachedDocument> _documentCache = {};

class _CachedDocument {
  const _CachedDocument(
    this.body,
    this.formattedBody,
    this.mentionNames,
    this.content,
  );

  final String body;
  final String? formattedBody;
  final Map<String, String> mentionNames;
  final MessageContent content;
}

/// A parsed message body as Flutter text.
class RichTextView extends StatefulWidget {
  const RichTextView({
    super.key,
    required this.document,
    required this.baseStyle,
    required this.accent,
    this.eventId,
    this.onTapLink,
    this.onTapMention,
  });

  /// Convenience for the common case: render [message]'s body.
  factory RichTextView.message({
    Key? key,
    required WeftMessage message,
    required TextStyle baseStyle,
    required Color accent,
    void Function(String url, String label)? onTapLink,
    void Function(RichMention mention)? onTapMention,
  }) {
    return RichTextView(
      key: key,
      document: messageDocument(message),
      baseStyle: baseStyle,
      accent: accent,
      eventId: message.eventId,
      onTapLink: onTapLink,
      onTapMention: onTapMention,
    );
  }

  final RichDocument document;

  /// Text style for ordinary prose. Everything else is derived from it, so a
  /// bubble only has to say what colour its own text is.
  final TextStyle baseStyle;

  /// Colour for links, mention pills and the blockquote rule. The bubble passes
  /// its own — an own-bubble link on the primary colour needs a different
  /// answer from a peer-bubble one.
  final Color accent;

  /// The message this is, for the conversation's search to mark the words it
  /// found; see [SearchMarks]. Null draws no marks.
  final String? eventId;

  /// A link the reader tapped, with the anchor text they saw. Null makes links
  /// inert but still styled, which is what a preview surface wants.
  ///
  /// The label travels with the url because the handler is where the two can be
  /// compared — see [linkLabelMisleads]. A callback taking only the destination
  /// could not tell an honest link from a disguised one.
  final void Function(String url, String label)? onTapLink;

  final void Function(RichMention mention)? onTapMention;

  @override
  State<RichTextView> createState() => _RichTextViewState();
}

class _RichTextViewState extends State<RichTextView> {
  /// One recogniser per url, reused across rebuilds.
  ///
  /// Recognisers are gesture arena members with a lifetime of their own, so
  /// rebuilding them per frame would churn detectors while a tap is being
  /// recognised. Keyed by url rather than by span identity because the same
  /// link tapped twice is the same link.
  final Map<String, _LinkGestureRecognizer> _linkRecognizers = {};

  /// Spoilers revealed by a tap.
  ///
  /// One flag for the whole message rather than one per run: a sender who marks
  /// two halves of a sentence as spoilers meant one secret, and making the
  /// reader tap each fragment separately would read as the first tap having
  /// failed.
  bool _spoilersRevealed = false;
  TapGestureRecognizer? _spoilerRecognizer;

  @override
  void dispose() {
    for (final recognizer in _linkRecognizers.values) {
      recognizer.dispose();
    }
    _spoilerRecognizer?.dispose();
    super.dispose();
  }

  TapGestureRecognizer _recognizerFor(String url, String label) {
    return _linkRecognizers.putIfAbsent(
      '$url $label',
      // Reads `widget` at tap time, not at creation, so a recogniser cached
      // across a widget update still calls the current callback.
      () => _LinkGestureRecognizer()
        ..onTap = (() => widget.onTapLink?.call(url, label))
        ..onLinkLongPress = (() => _showLinkActions(url, label)),
    );
  }

  /// Open, copy or share, for a link held down. Only where links work at all:
  /// a preview surface with no [RichTextView.onTapLink] keeps them inert, and
  /// the long-press falls through to whatever the surface does with one.
  bool _showLinkActions(String url, String label) {
    final open = widget.onTapLink;
    if (open == null || !mounted) return false;
    unawaited(
      showLinkActions(
        context,
        url: url,
        label: label,
        onOpen: () => open(url, label),
      ),
    );
    return true;
  }

  TapGestureRecognizer get _revealRecognizer {
    return _spoilerRecognizer ??= TapGestureRecognizer()
      ..onTap = () {
        if (mounted) setState(() => _spoilersRevealed = true);
      };
  }

  @override
  Widget build(BuildContext context) {
    final blocks = _renderSpans(widget.document.children, widget.baseStyle);
    if (blocks.isEmpty) return const SizedBox.shrink();
    // Every message resolves its own base direction from its own words, so a
    // Hebrew message in an English conversation reads right-to-left — with its
    // full stop on the correct end and any Latin or digits inside it in the
    // order the sender meant — and an English one in an Arabic conversation
    // does the reverse. This is the innermost wrapper on purpose: the bubble's
    // side of the thread, its tail and its row of ticks all belong to the
    // reader's locale and do not flip per message.
    return WeftDirectionality(
      text: widget.document.plainText,
      child: blocks.length == 1
          ? blocks.single
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < blocks.length; i++) ...[
                  if (i > 0) const SizedBox(height: WeftSpace.sm),
                  blocks[i],
                ],
              ],
            ),
    );
  }

  /// Turns a mixed run of blocks and inline spans into widgets.
  ///
  /// Consecutive inline spans are gathered into one paragraph rather than one
  /// widget each: a document whose top level is `text, <br>, text` is one
  /// paragraph the reader can select through, not three stacked `Text`s that
  /// wrap independently.
  List<Widget> _renderSpans(List<RichSpan> spans, TextStyle style) {
    final out = <Widget>[];
    final pending = <RichSpan>[];

    // Each block is one line as far as a copied selection is concerned. Stated
    // here rather than left to `SelectionArea`, which would otherwise weld a
    // paragraph onto the code block under it — see [WeftSelectionLine]. The
    // *paragraph* is the unit and not each span inside it: a mention pill is a
    // widget in the middle of a sentence, and a break around it would be wrong.
    void add(Widget block) => out.add(WeftSelectionLine(child: block));

    void flush() {
      if (pending.isEmpty) return;
      add(_paragraph(List.of(pending), style));
      pending.clear();
    }

    for (final span in spans) {
      switch (span) {
        case RichBlock():
          flush();
          add(_block(span, style));
        case RichRule():
          flush();
          add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: WeftSpace.xs),
              child: Divider(
                height: 1,
                color: (style.color ?? widget.accent).withValues(alpha: 0.3),
              ),
            ),
          );
        case RichTextRun() ||
            RichLineBreak() ||
            RichImage() ||
            RichMention() ||
            RichLink():
          pending.add(span);
      }
    }
    flush();
    return out;
  }

  Widget _paragraph(List<RichSpan> spans, TextStyle style) {
    final children = _marked(_inline(spans, style));
    if (children.isEmpty) return const SizedBox.shrink();
    return Text.rich(TextSpan(children: children), style: style);
  }

  List<InlineSpan> _marked(List<InlineSpan> spans) =>
      SearchMarks.of(context, widget.eventId)?.applyTo(spans) ?? spans;

  Widget _block(RichBlock block, TextStyle style) {
    switch (block.kind) {
      case RichBlockKind.paragraph:
      case RichBlockKind.listItem:
        return _paragraph(block.children, style);

      case RichBlockKind.heading:
        final level = block.level.clamp(1, _headingScale.length);
        final scale = _headingScale[level - 1];
        // A heading is a heading even inside a bubble. Rendered as a bigger,
        // bolder paragraph it is a heading only to someone who can see it, and
        // a bridged mail-style body full of sections becomes one flat run.
        return Semantics(
          header: true,
          child: _paragraph(
            block.children,
            style.copyWith(
              fontSize: (style.fontSize ?? 14) * scale,
              fontWeight: FontWeight.w700,
              height: 1.25,
            ),
          ),
        );

      case RichBlockKind.blockquote:
        // A rule down the leading edge rather than an indent alone: nested
        // quotes are common in bridged mail-style bodies, and two rules read as
        // two levels where two indents read as a margin. Directional, so a
        // quote inside a right-to-left message is ruled on its right — where
        // the text it is quoting begins.
        return Container(
          padding: const EdgeInsetsDirectional.only(start: WeftSpace.sm),
          decoration: BoxDecoration(
            border: BorderDirectional(
              start: BorderSide(
                color: widget.accent.withValues(alpha: 0.55),
                width: 3,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: _renderSpans(block.children, style),
          ),
        );

      case RichBlockKind.bulletList:
      case RichBlockKind.orderedList:
        return _list(block, style);

      case RichBlockKind.codeBlock:
        return _codeBlock(block, style);
    }
  }

  Widget _list(RichBlock block, TextStyle style) {
    final ordered = block.kind == RichBlockKind.orderedList;
    final markerStyle = style.copyWith(
      color: (style.color ?? widget.accent).withValues(alpha: 0.7),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // SCALE-16. The marker gutter is a box around text, so it scales with the
    // text — unlike the avatar and the network glyph, which are marks sized
    // from their own circle and opt out. Fixed at 26, a two-digit `10.` needed
    // 40dp at 2.0× and wrapped onto a second line inside its own 26dp box:
    // a number rendered as "10" over ".", once per item, for the whole list.
    // Unclamped on purpose — there is nothing behind the gutter for it to
    // cover, and an indent that stays put while the item beside it doubles is
    // the same defect read the other way round.
    final gutter = MediaQuery.textScalerOf(context).scale(ordered ? 26 : 16);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < block.children.length; i++)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : WeftSpace.xxs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // The ordered marker is information — "step 3" — and stays. The
                // bullet is not: it is announced as the *character* "bullet"
                // before every item, which is the list's shape read aloud once
                // per line.
                //
                // Deliberately not a `MergeSemantics` over the whole row, which
                // would read the marker and the body as one node and would also
                // swallow every link and mention pill inside the item into that
                // node — trading a small noise for controls that cannot be
                // reached at all.
                SizedBox(
                  width: gutter,
                  child: ExcludeSemantics(
                    excluding: !ordered,
                    child: Text(
                      ordered
                          ? context.l10n.richListMarker(block.start + i)
                          : '•',
                      style: markerStyle,
                    ),
                  ),
                ),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: _renderSpans([block.children[i]], style),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _codeBlock(RichBlock block, TextStyle style) {
    final ink = style.color ?? widget.accent;
    // Horizontally scrollable rather than wrapped: a wrapped line of code is a
    // line of code that has silently changed meaning, and the reader cannot
    // tell which wraps were the sender's.
    return Semantics(
      // Labelled because the region is scrollable and a reader is otherwise
      // never told there is more of the line off the edge — the horizontal
      // scroll is the only thing that says so, and it says it visually.
      label: context.l10n.richCodeBlock,
      container: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.sm,
          vertical: WeftSpace.xs,
        ),
        decoration: BoxDecoration(
          color: ink.withValues(alpha: 0.10),
          borderRadius: WeftRadius.allSm,
        ),
        // Pinned left-to-right whatever the message around it says. Code is
        // the one run of text in a bubble whose indentation *is* its meaning,
        // and a horizontal scroll view takes its axis from `Directionality` —
        // so in an RTL conversation an unpinned code block would start at the
        // right-hand end of every line and hang its indents off the wrong edge.
        child: WeftLtr(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text.rich(
              TextSpan(children: _marked([TextSpan(text: block.plainText)])),
              style: style.copyWith(
                fontFamily: _monospace.first,
                fontFamilyFallback: _monospace,
                fontSize: (style.fontSize ?? 14) - 1,
                height: 1.4,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Inline spans, with [recognizer] threaded down to every leaf.
  ///
  /// Threaded rather than attached to a wrapping span because Flutter's hit
  /// testing resolves to the innermost span carrying *text*: a `TextSpan` that
  /// only has children never receives the tap, so a link whose label is bold
  /// would be styled as a link and be inert.
  List<InlineSpan> _inline(
    List<RichSpan> spans,
    TextStyle style, {
    GestureRecognizer? recognizer,
  }) {
    final out = <InlineSpan>[];
    for (final span in spans) {
      switch (span) {
        case RichTextRun():
          out.add(_run(span, style, recognizer: recognizer));

        case RichLineBreak():
          out.add(const TextSpan(text: '\n'));

        case RichRule():
          out.add(const TextSpan(text: '\n'));

        case RichImage():
          out.add(_image(span, style));

        case RichMention() when span.style.spoiler && !_spoilersRevealed:
          out.add(_hiddenMention(span, style));

        case RichMention():
          out.add(_mention(span, style));

        case RichLink():
          final linkStyle = style.copyWith(
            color: widget.accent,
            decoration: TextDecoration.underline,
            decorationColor: widget.accent.withValues(alpha: 0.5),
          );
          final label = span.plainText;
          final children = _inline(
            span.children,
            linkStyle,
            recognizer: _recognizerFor(span.url, label),
          );
          // An anchor wrapping nothing but an image has no text to hang the
          // recogniser on, so the url becomes the label rather than vanishing.
          out.addAll(
            children.isEmpty
                ? [
                    TextSpan(
                      text: span.url,
                      style: linkStyle,
                      recognizer: _recognizerFor(span.url, span.url),
                    ),
                  ]
                : children,
          );

        case RichBlock():
          // A block nested inside inline content — a `<blockquote>` inside a
          // `<p>`, which malformed markup produces. Flattened rather than
          // dropped: the words are the message.
          out.addAll(_inline(span.children, style, recognizer: recognizer));
      }
    }
    return out;
  }

  InlineSpan _run(
    RichTextRun run,
    TextStyle style, {
    GestureRecognizer? recognizer,
  }) {
    final hidden = run.style.spoiler && !_spoilersRevealed;
    return TextSpan(
      text: run.text,
      // A spoiler is transparent ink over an opaque wash — a presentation hint,
      // which is all Matrix's spoiler ever was — so a screen reader reads the
      // hidden text out immediately. That is the honest behaviour and it is not
      // being changed here; what it should not be is a *surprise*. Saying
      // "spoiler" first is the reader's chance to stop listening.
      semanticsLabel: hidden ? context.l10n.richSpoiler(run.text) : null,
      style: _styleFor(run.style, style, hidden: hidden),
      // A hidden spoiler's tap belongs to the reveal, not to whatever link it
      // happens to sit inside — tapping a covered link would open a
      // destination the reader has not been allowed to read.
      recognizer: hidden ? _revealRecognizer : recognizer,
    );
  }

  TextStyle _styleFor(RichStyle rich, TextStyle base, {required bool hidden}) {
    var style = base;
    if (rich.bold) style = style.copyWith(fontWeight: FontWeight.w700);
    if (rich.italic) style = style.copyWith(fontStyle: FontStyle.italic);
    if (rich.code) {
      style = style.copyWith(
        fontFamily: _monospace.first,
        fontFamilyFallback: _monospace,
        backgroundColor: (base.color ?? widget.accent).withValues(alpha: 0.12),
      );
    }

    final lines = <TextDecoration>[
      if (rich.underline) TextDecoration.underline,
      if (rich.strikethrough) TextDecoration.lineThrough,
      if (base.decoration == TextDecoration.underline) TextDecoration.underline,
    ];
    if (lines.isNotEmpty) {
      style = style.copyWith(decoration: TextDecoration.combine(lines));
    }

    if (hidden) {
      // Ink the same colour as the block behind it. The text is still there and
      // still selectable, which is the honest version of a spoiler: Matrix's is
      // a presentation hint, not a secret the client is asked to keep.
      final ink = base.color ?? widget.accent;
      style = style.copyWith(
        color: Colors.transparent,
        backgroundColor: ink.withValues(alpha: 0.85),
        decoration: TextDecoration.none,
      );
    }
    return style;
  }

  /// An inline image — a custom emoji, in practice.
  ///
  /// Rendered as its alt text rather than fetched. The parser guarantees the
  /// src is an `mxc://` URI, and turning one of those into something loadable
  /// needs the homeserver's media endpoint and the session's bearer token,
  /// neither of which a text renderer has any business holding. Showing the
  /// name the sender gave it beats a broken-image box.
  InlineSpan _image(RichImage image, TextStyle style) {
    final label = image.alt.trim();
    if (label.isEmpty) return const TextSpan(text: '');
    // Under a spoiler an emoji is covered like the words around it: its name
    // in a softer colour would be the one thing left showing through.
    if (image.style.spoiler && !_spoilersRevealed) {
      return _run(RichTextRun(label, style: image.style), style);
    }
    return TextSpan(
      text: label,
      style: style.copyWith(
        color: (style.color ?? widget.accent).withValues(alpha: 0.85),
      ),
    );
  }

  /// A mention under a spoiler, not yet revealed: the name as covered text
  /// rather than a pill. A pill is tinted in the accent colour and tappable,
  /// so even with its name covered it would say "someone is named here" and
  /// open their profile — both things the sender meant to keep hidden.
  InlineSpan _hiddenMention(RichMention mention, TextStyle style) =>
      _run(RichTextRun(mention.display, style: mention.style), style);

  InlineSpan _mention(RichMention mention, TextStyle style) {
    // `@room` is louder on purpose: it is the one mention that pings everybody,
    // and a reader scanning back through a thread has to be able to see which
    // message was the one that shouted.
    final roomWide = mention.kind == MentionKind.roomWide;
    final tint = roomWide ? 0.28 : 0.18;

    final tappable = widget.onTapMention != null;

    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      // A pill is a control, and a `GestureDetector` around a `Text` inside a
      // `WidgetSpan` is not one: it announced as a bare run of text with no
      // suggestion that it goes anywhere. `@room` is the case that matters most
      // — it is the mention that pinged everybody, and it read as a word.
      // Its own node — a control that shares one with the prose around it is a
      // control the reader cannot land on separately, which is most of what
      // was wrong with it — and its own focus node, which is the other half:
      // a pill that is not in the traversal order is a link Tab cannot reach,
      // in the one place in the app where links are the point.
      child: WeftFocusable(
        button: tappable,
        onTap: tappable ? () => widget.onTapMention!(mention) : null,
        label: roomWide
            ? context.l10n.richMentionEveryone(mention.display)
            : context.l10n.richMention(mention.display),
        borderRadius: WeftRadius.pill,
        // Flush with the pill: a mention sits inline in a paragraph, and a ring
        // 2dp proud of it would overlap the line above.
        ringInset: 0,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.xs,
            vertical: 1,
          ),
          decoration: BoxDecoration(
            color: widget.accent.withValues(alpha: tint),
            borderRadius: WeftRadius.pill,
          ),
          child: Text(
            mention.display,
            style: style.copyWith(
              color: widget.accent,
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.none,
            ),
          ),
        ),
      ),
    );
  }
}

/// A link's tap, plus a long-press of its own.
///
/// A `TextSpan` takes one recogniser, and the bubble around it already answers
/// a long-press with the message's actions — so without this, holding a link
/// offered to forward the message rather than to copy the link. Built on the
/// tap recogniser rather than beside it so a short press is exactly the tap it
/// always was; past the long-press timeout it claims the gesture before the
/// bubble's own long-press does, being deeper in the tree and so first to
/// start its timer, and the tap that would follow the release is swallowed.
class _LinkGestureRecognizer extends TapGestureRecognizer {
  /// Answers whether the long-press was taken. When it was not — the link is
  /// inert here — the gesture is left to the bubble.
  bool Function()? onLinkLongPress;

  Timer? _longPressTimer;
  bool _longPressed = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _longPressed = false;
    _longPressTimer?.cancel();
    if (onLinkLongPress != null) {
      _longPressTimer = Timer(kLongPressTimeout, _longPress);
    }
  }

  void _longPress() {
    _longPressTimer = null;
    if (state != GestureRecognizerState.possible) return;
    if (!(onLinkLongPress?.call() ?? false)) return;
    _longPressed = true;
    resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _longPressTimer?.cancel();
      _longPressTimer = null;
    }
    super.handleEvent(event);
  }

  @override
  void handleTapUp({
    required PointerDownEvent down,
    required PointerUpEvent up,
  }) {
    if (_longPressed) return;
    super.handleTapUp(down: down, up: up);
  }

  @override
  void rejectGesture(int pointer) {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    super.rejectGesture(pointer);
  }

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
  }
}
