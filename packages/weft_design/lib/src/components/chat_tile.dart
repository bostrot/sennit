import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:weft_domain/weft_domain.dart';

import '../bidi.dart';
import '../designs/design_tokens.dart';
import '../ground.dart';
import '../focus.dart';
import '../semantics.dart';
import '../strings.dart';
import '../surface.dart';
import '../theme.dart';
import '../tokens.dart';
import 'unread_badge.dart';
import 'weft_avatar.dart';

/// One conversation in the inbox.
///
/// A merged chat is signalled so it never depends on colour alone: the avatar's
/// gradient ring and network badge, and the networks named in its
/// accessibility description. No pill on the row itself — a third line on
/// every merged conversation cost the inbox a row in five for a fact the
/// avatar already shows.
///
/// The row has two builds, chosen by [WeftSurface] and differing only in
/// metrics and in how selection is drawn. A phone gets a 46pt avatar and a
/// tinted selection; a Mac gets the
/// system's list row — 32pt avatar, 13pt title, 11pt preview, and selection as
/// a filled accent capsule with its ink flipped, which is the one thing that
/// makes a list look like it belongs on the platform. Everything else — the
/// semantics sentence, the preview vocabulary, the delivery glyphs — is shared,
/// because none of it is a question about the machine.
class ChatTile extends StatefulWidget {
  const ChatTile({
    super.key,
    required this.chat,
    required this.onTap,
    this.selected = false,
    this.timeLabel,
    this.onLongPress,
    this.avatarHeaders,
    this.leading,
    this.checked,
    this.typing = false,
    this.online = false,
    this.draft,
    this.mutedLabel,
    this.snoozeLabel,
    this.snoozeReturned = false,
    this.semanticsName,
    this.onLongPressHint,
    this.customSemanticsActions,
  });

  /// Who the conversation is with, for a screen reader, where the title alone
  /// does not say it. Null for the title.
  final String? semanticsName;

  /// What holding the row does. Null for [WeftDesignStrings.selectHint].
  final String? onLongPressHint;

  /// See [WeftFocusable.customSemanticsActions].
  final Map<CustomSemanticsAction, VoidCallback>? customSemanticsActions;

  /// What the snooze glyph beside the title says — "Snoozed until 18:00" or
  /// "Back from snooze" — or null for no glyph. Its tooltip and part of the
  /// row's screen-reader sentence.
  final String? snoozeLabel;

  /// The chat has just come back from snooze: the glyph takes the accent
  /// colour, so the row stands out from the ones that never left.
  final bool snoozeReturned;

  /// What the mute glyph says when it has more to say than
  /// [WeftDesignStrings.muted] — "Muted until 15:30" for a mute with an end —
  /// or null for the plain word.
  ///
  /// It replaces the word in the glyph's tooltip and in the row's
  /// screen-reader sentence alike, and only matters while [Chat.muted] is set.
  /// The row has no room to print it; the label is where it goes instead.
  final String? mutedLabel;

  /// What the user typed here and has not sent, or null.
  ///
  /// Takes the preview line, behind [WeftDesignStrings.draft], because it is
  /// the one thing on the row the user still has to do something about.
  /// Someone typing still wins: that is true only for the next few seconds.
  final String? draft;

  /// Someone in this conversation is writing.
  ///
  /// Replaces the preview while it lasts, which is what makes it worth having:
  /// the preview is what the reader's eye is already on, and a note tucked
  /// anywhere else is one nobody sees in the second it is true for.
  final bool typing;

  /// The other person is online. Only meaningful for a one-to-one chat, and
  /// only where the homeserver serves presence at all.
  final bool online;

  /// The tick state while the inbox is in selection mode, or null when it is
  /// not selecting.
  ///
  /// The [leading] checkbox is inside this tile's merged semantics node and is
  /// therefore not announced on its own — which is the point, since on its own
  /// it announced "checkbox" and never said which conversation. The state has
  /// to arrive as a value so the one node can carry it.
  final bool? checked;

  /// Replaces the avatar while the inbox is in selection mode.
  final Widget? leading;

  /// Headers for the avatar fetch — Matrix media is authenticated.
  final Map<String, String>? avatarHeaders;

  final Chat chat;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool selected;

  /// Preformatted, locale-aware time string. Formatting lives in the app layer
  /// so this package stays free of `intl`.
  final String? timeLabel;

  /// What a row says about its conversation's [last] message.
  static String previewOf(WeftDesignStrings words, WeftMessage? last) =>
      _ChatTileState._preview(words, last);

  @override
  State<ChatTile> createState() => _ChatTileState();
}

/// [message] in a line of words, as the chat list says it: the text without
/// what it quotes, "📷 Photo", a poll's question.
String messageLine(BuildContext context, WeftMessage message) =>
    _ChatTileState._messagePreview(WeftDesignStringsScope.of(context), message);

class _ChatTileState extends State<ChatTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final chat = widget.chat;
    final colors = context.colors;
    final mac = context.isMac;
    final style = context.design.chatRow;
    final avatarSize = mac ? 32.0 : style.avatarSize;

    // On a Mac a selected row is filled with the accent colour, so every piece
    // of ink inside it has to move to `onPrimary` or become unreadable. Held
    // as one flag rather than tested at each of the seven text sites.
    final inverted = mac && widget.selected;
    final ink = inverted ? colors.onPrimary : colors.onSurface;
    final quiet = inverted
        ? colors.onPrimary.withValues(alpha: 0.78)
        : colors.onSurfaceVariant;

    final words = WeftDesignStringsScope.of(context);
    final radius = mac
        ? BorderRadius.circular(MacMetrics.listRowRadius)
        : style.radius;

    // Exclusive, and that is the whole fix for what a reader hears. The label
    // was right and the node was not a container, so the title, the pin, the
    // mute glyph, the delivery tick, the preview, the time and the unread badge
    // were *also* announced underneath it — the "five separate nodes read in
    // isolation" failure, with the correct sentence sitting on top of them.
    // `WeftFocusable` carries that recipe and adds the half the row was still
    // missing: a `GestureDetector` is not focusable, so Tab skipped every
    // conversation in the inbox.
    //
    // It has to be the outermost widget. `tester.getSemantics` and every
    // screen reader alike resolve a node by walking *up* from the widget, so a
    // `Padding` on top of it would hand back the list's node instead of the
    // row's, and the row's label would read as absent.
    return WeftFocusable(
      selected: widget.selected,
      checked: widget.checked,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onLongPressHint: widget.onLongPressHint ?? words.selectHint,
      customSemanticsActions: widget.customSemanticsActions,
      label: _semanticsLabel(words),
      borderRadius: radius,
      // Flush with the row's own box rather than 2dp outside it: the inbox
      // list clips its viewport, and a ring that overhangs is a ring with its
      // left and right edges shaved off.
      ringInset: 0,
      onHoverChanged: (value) => setState(() => _hovered = value),
      child: Padding(
        // The gap between one row's selection capsule and the next. Half a
        // step on the Mac, where the list is denser and the capsules are
        // meant to read as a stack rather than as cards.
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.sm,
          vertical: WeftSpace.xxs,
        ),
        child: AnimatedContainer(
          duration: mac ? context.motion.instant : context.motion.fast,
          curve: context.motion.standard,
          padding: mac
              ? const EdgeInsets.symmetric(
                  horizontal: WeftSpace.sm,
                  vertical: WeftSpace.dense,
                )
              : style.padding,
          decoration: BoxDecoration(
            color: switch ((widget.selected, _hovered, mac)) {
              (true, _, true) => colors.primary,
              (true, _, false) => context.palette.selection,
              (_, true, true) => colors.onSurface.withValues(alpha: 0.06),
              (_, true, false) => colors.surfaceContainerHigh,
              _ => Colors.transparent,
            },
            borderRadius: radius,
          ),
          // The trailing column is capped at a share of the row, and the
          // badges in it shrink to fit that share rather than push the row
          // past its edge. Without the cap a pinned, muted row with a mention
          // and "99+" at large text on a narrow pane asked for more width than
          // the pane had: the badges took their natural size, the body got
          // less than the pin and mute glyphs need, and the title line
          // overflowed.
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                widget.leading ??
                    WeftAvatar(
                      label: chat.title,
                      imageUrl: chat.avatarUrl,
                      imageHeaders: widget.avatarHeaders,
                      networks: chat.networks,
                      bridge: chat.soleBridge,
                      online: widget.online,
                      size: avatarSize,
                    ),
                SizedBox(width: mac ? WeftSpace.sm : WeftSpace.md),
                Expanded(
                  child: _body(
                    context,
                    words: words,
                    ink: ink,
                    quiet: quiet,
                    mac: mac,
                  ),
                ),
                const SizedBox(width: WeftSpace.sm),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.max(
                      constraints.maxWidth * _trailingShare,
                      constraints.maxWidth -
                          (avatarSize + (mac ? WeftSpace.sm : WeftSpace.md)) -
                          WeftSpace.sm -
                          _minimumBody,
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.topEnd,
                    child: _trailing(
                      context,
                      quiet: quiet,
                      mac: mac,
                      inverted: inverted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The whole row as one sentence, in reading order.
  ///
  /// Everything a sighted user gets from the row is in here, in the order they
  /// scan it: who, on what, in what state, what they said, when, and how much
  /// is unread. The three things the old label omitted are the ones that decide
  /// whether the row is worth opening at all — the preview, the time and the
  /// delivery state — and the network *names*, since "merged across 3 networks"
  /// never said which three.
  String _semanticsLabel(WeftDesignStrings words) {
    final chat = widget.chat;
    final last = chat.lastActivity;
    return semanticsSentence([
      widget.semanticsName ?? chat.title,
      if (chat.isMerged)
        words.mergedAcross(
          chat.networks.length,
          chat.networks.map((n) => n.label).join(', '),
        )
      else
        chat.networks.firstOrNull?.label,
      if (chat.pinned) words.pinned,
      if (chat.muted) widget.mutedLabel ?? words.muted,
      widget.snoozeLabel,
      if (_showsDelivery(last)) words.deliveryState(last!.deliveryState),
      // The glyph's meaning, as a clause. A screen reader gets "…, reply, see
      // you at six, …" where a sighted reader gets an arrow in front of the
      // same words — and neither gets the mxid that used to be there instead.
      if (!widget.typing && _draft == null && _isReply(last)) words.reply,
      if (widget.typing)
        words.typing
      else if (_draft case final draft?)
        '${words.draft} $draft'
      else
        _preview(words, last),
      if (widget.online) words.online,
      widget.timeLabel,
      if (chat.unreadCount > 0) words.unreadCount(chat.unreadCount),
      if (_mentioned) words.mentioned,
    ]);
  }

  /// The time and badges take their natural width while the body keeps at
  /// least [_minimumBody] — room for the pin and mute glyphs and a few letters
  /// of the title. Past that they may still have [_trailingShare] of the row,
  /// and beyond that they shrink.
  static const double _minimumBody = 96;
  static const double _trailingShare = 0.4;

  bool get _mentioned =>
      widget.chat.unreadCount > 0 && widget.chat.unreadMention;

  /// An unread mention, as the `@` Telegram and Slack put beside the count.
  Widget _mentionBadge(Color color, Color ink) {
    final extent = MediaQuery.textScalerOf(context).scale(20);
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: WeftSpace.xs),
      child: Container(
        width: extent,
        height: extent,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Icon(
          Icons.alternate_email_rounded,
          size: extent * 0.65,
          color: ink,
        ),
      ),
    );
  }

  /// [ChatTile.draft] on one line, or null when there is none worth showing.
  String? get _draft {
    final text = widget.draft?.trim().replaceAll(RegExp(r'\s+'), ' ');
    return text == null || text.isEmpty ? null : text;
  }

  Widget _body(
    BuildContext context, {
    required WeftDesignStrings words,
    required Color ink,
    required Color quiet,
    required bool mac,
  }) {
    final chat = widget.chat;
    final unread = chat.unreadCount > 0;
    final last = chat.lastActivity;
    final draft = widget.typing ? null : _draft;

    return LayoutBuilder(
      builder: (context, constraints) => _bodyColumn(
        context,
        words: words,
        ink: ink,
        quiet: quiet,
        mac: mac,
        chat: chat,
        unread: unread,
        last: last,
        draft: draft,
        bodyWidth: constraints.maxWidth,
      ),
    );
  }

  Widget _bodyColumn(
    BuildContext context, {
    required WeftDesignStrings words,
    required Color ink,
    required Color quiet,
    required bool mac,
    required Chat chat,
    required bool unread,
    required WeftMessage? last,
    required String? draft,
    required double bodyWidth,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                chat.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                // Content, not chrome: a Hebrew name in an English inbox reads
                // right-to-left and truncates from the correct end, and so does
                // an English one in an Arabic inbox. Null for a title with no
                // strong character in it — "🎉" — which then inherits the row's.
                textDirection: textDirectionOf(chat.title),
                style: (mac ? context.text.bodyMedium : context.text.titleSmall)
                    ?.copyWith(
                      color: ink,
                      fontWeight: mac
                          ? (unread ? FontWeight.w700 : FontWeight.w600)
                          : unread
                          ? context.design.chatRow.unreadTitleWeight
                          : context.design.chatRow.titleWeight,
                    ),
              ),
            ),
            // Tooltips on the state glyphs, not labels: the row's own merged
            // node already says "pinned, muted" to a reader, and what these
            // add is the answer for a *sighted* user who does not recognise a
            // 13dp pictogram.
            if (chat.pinned) ...[
              const SizedBox(width: WeftSpace.xs),
              Tooltip(
                message: words.pinned,
                child: Icon(Icons.push_pin_rounded, size: 13, color: quiet),
              ),
            ],
            if (chat.muted) ...[
              const SizedBox(width: WeftSpace.xs),
              Tooltip(
                message: widget.mutedLabel ?? words.muted,
                child: Icon(
                  Icons.notifications_off_rounded,
                  size: 13,
                  color: quiet,
                ),
              ),
            ],
            if (widget.snoozeLabel case final snooze?) ...[
              const SizedBox(width: WeftSpace.xs),
              Tooltip(
                message: snooze,
                child: Icon(
                  Icons.snooze_rounded,
                  size: 13,
                  color:
                      widget.snoozeReturned && ink != context.colors.onPrimary
                      ? context.colors.primary
                      : quiet,
                ),
              ),
            ],
            // On a Mac the time belongs on the title's line, right-aligned —
            // the trailing column is the unread count's alone, so a row with
            // no unread does not leave a hole where a badge would have been.
            if (mac && widget.timeLabel != null) ...[
              const SizedBox(width: WeftSpace.sm),
              // Capped like the trailing column, for the same reason: a long
              // date at large text must give way before the title's glyphs do.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: bodyWidth * 0.4),
                child: Text(
                  widget.timeLabel!,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.labelSmall?.copyWith(color: quiet),
                ),
              ),
            ],
          ],
        ),
        // The gap between a row's title line and its preview line. One step on
        // both surfaces — the Mac's density comes from the row's own insets,
        // not from crushing two lines of type together.
        const SizedBox(height: WeftSpace.xxs),
        Row(
          children: [
            // `read` and `delivered` are the same double tick and differ only
            // in colour — the one distinction a colour-blind reader cannot
            // make. The tooltip is what names it for them; the row's merged
            // node is what names it for a screen reader. A shape that told the
            // two apart on sight would be a change to the mark itself, and
            // that belongs to whoever owns the design, not to a semantics pass.
            if (_showsDelivery(last) && !widget.typing && draft == null) ...[
              Tooltip(
                message: words.deliveryState(last!.deliveryState),
                child: Icon(
                  _deliveryIcon(last.deliveryState),
                  size: 14,
                  color: switch (last.deliveryState) {
                    // Inside a selected, accent-filled row the blue would sit
                    // on a purple fill; the row's own ink is what stays
                    // readable there.
                    DeliveryState.read when ink == context.colors.onPrimary =>
                      ink,
                    DeliveryState.read => context.palette.readReceiptOn(
                      widget.selected
                          ? context.palette.selection
                          : WeftGround.of(context),
                    ),
                    _ => quiet,
                  },
                ),
              ),
              const SizedBox(width: WeftSpace.xs),
            ],
            // The reply marker. A glyph rather than a quoted line, because the
            // preview has one line and spending it on what somebody else said
            // is what the fallback was already doing wrong — the reader wants
            // the answer, and that it is an answer.
            //
            // Excluded from semantics here and named in the row's own sentence
            // instead: the row is one merged node, so a `Semantics` label on
            // this icon would be swallowed by it, and the tooltip is what
            // explains the pictogram to a sighted reader who does not know it.
            if (_isReply(last) && !widget.typing && draft == null) ...[
              Tooltip(
                message: words.reply,
                child: ExcludeSemantics(
                  child: Icon(Icons.reply_rounded, size: 13, color: quiet),
                ),
              ),
              const SizedBox(width: WeftSpace.xs),
            ],
            Expanded(
              child: widget.typing
                  ? Text(
                      '${words.typing}…',
                      maxLines: 1,
                      style:
                          (mac
                                  ? context.text.labelSmall
                                  : context.text.bodySmall)
                              ?.copyWith(
                                // Inside a selected, accent-filled row the
                                // accent is the background; the row's ink is
                                // what stays legible.
                                color: ink == context.colors.onPrimary
                                    ? ink
                                    : context.colors.primary,
                                fontWeight: FontWeight.w600,
                              ),
                    )
                  : draft != null
                  ? Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${words.draft} ',
                            style: TextStyle(
                              // In a selected, accent-filled row the error
                              // red would fight the fill; the ink holds.
                              color: ink == context.colors.onPrimary
                                  ? ink
                                  : context.colors.error,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          TextSpan(text: draft),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          (mac
                                  ? context.text.labelSmall
                                  : context.text.bodySmall)
                              ?.copyWith(color: quiet),
                    )
                  : Text(
                      _preview(words, last),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      // Same rule as the title: the preview is somebody's
                      // words, and its direction is theirs rather than the
                      // reader's locale.
                      textDirection: textDirectionOf(_preview(words, last)),
                      style:
                          (mac
                                  ? context.text.labelSmall
                                  : context.text.bodySmall)
                              ?.copyWith(
                                color: unread ? ink : quiet,
                                fontWeight: unread
                                    ? FontWeight.w500
                                    : FontWeight.w400,
                              ),
                    ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _trailing(
    BuildContext context, {
    required Color quiet,
    required bool mac,
    required bool inverted,
  }) {
    final chat = widget.chat;
    final palette = context.palette;

    if (mac) {
      if (chat.unreadCount == 0) return const SizedBox.shrink();
      // Inside a selected, accent-filled row the badge cannot also be the
      // accent — it would vanish. It becomes the row's ink instead, with
      // the fill's colour as its own text.
      final fill = inverted ? context.colors.onPrimary : palette.unreadDot;
      final digits = inverted
          ? context.colors.primary
          : context.colors.onPrimary;
      return Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_mentioned) _mentionBadge(fill, digits),
            WeftUnreadBadge(count: chat.unreadCount, color: fill, ink: digits),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.timeLabel != null)
          Text(
            widget.timeLabel!,
            style: context.text.labelSmall?.copyWith(
              color: chat.unreadCount > 0 ? context.colors.primary : quiet,
              fontWeight: chat.unreadCount > 0
                  ? FontWeight.w700
                  : FontWeight.w400,
            ),
          ),
        const SizedBox(height: WeftSpace.sm),
        if (chat.unreadCount > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_mentioned)
                _mentionBadge(palette.unreadDot, palette.onUnreadDot),
              WeftUnreadBadge(
                count: chat.unreadCount,
                color: palette.unreadDot,
                ink: palette.onUnreadDot,
              ),
            ],
          ),
      ],
    );
  }

  /// The emoji stay here and the words come from [words]: a picture of a
  /// camera means the same in every language, and putting it in the ARB would
  /// give a translator a chance to drop it.
  ///
  /// The text cases go through [stripReplyFallback] because [WeftMessage.body]
  /// is the event as sent, and a Matrix rich reply's body *opens with the
  /// message it answers* — `> <@signal_1234:bridge.local> see you at six`,
  /// then a blank line, then the actual reply. The bubble has always stripped
  /// it, through `parseMessageBody`; this line did not, so the inbox showed the
  /// quoted mxid where the answer belonged, and never showed the answer at all
  /// because the fallback is what fits in one line.
  ///
  /// An edit needs no special handling and gets none: `applyEdits` has already
  /// replaced [WeftMessage.body] with the replacement's, and a replacement
  /// carries its own fallback in the same shape.
  ///
  /// A reaction names its emoji and what it was put on, in the words that
  /// message's own preview would use — "📷 Photo", "see you at six" — or the
  /// emoji alone when that message is not at hand.
  static String _preview(WeftDesignStrings words, WeftMessage? last) {
    if (last == null) return words.noMessagesYet;
    if (last.reactionKey case final emoji?) {
      final target = last.body.isEmpty && last.kind == MessageKind.text
          ? null
          : _messagePreview(words, last);
      return words.reacted(
        own: last.isOwn,
        emoji: emoji,
        message: target == null || target.isEmpty ? null : target,
      );
    }
    return _messagePreview(words, last);
  }

  static String _messagePreview(WeftDesignStrings words, WeftMessage last) {
    if (last.redacted) return words.messageDeleted;
    if (last.undecryptable) return words.messageUndecryptable;
    if (last.mms case final mms?) return words.mms(mms.state);
    String kind(String emoji) => '$emoji ${words.messageKind(last.kind)}';
    return switch (last.kind) {
      MessageKind.image => kind('📷'),
      MessageKind.video => kind('🎥'),
      MessageKind.voice =>
        last.transcript != null ? '🎙 ${last.transcript}' : kind('🎙'),
      MessageKind.audio => kind('🎵'),
      MessageKind.file => kind('📎'),
      MessageKind.location => kind('📍'),
      MessageKind.sticker => words.messageKind(last.kind),
      MessageKind.poll => _pollPreview(words, last),
      MessageKind.event => _ownWords(words, last),
      MessageKind.text => _ownWords(words, last),
    };
  }

  /// "📊 Lunch where?": the question, which is what a poll is about; the
  /// word "Poll" only when there is no question to show.
  static String _pollPreview(WeftDesignStrings words, WeftMessage last) {
    final question = (last.poll?.question ?? last.body).trim();
    return question.isEmpty
        ? '📊 ${words.messageKind(last.kind)}'
        : '📊 $question';
  }

  /// [last]'s own text, with any quoted context removed.
  ///
  /// Falls back to the word for a reply when there is nothing left. That is a
  /// real case and not a defensive branch: a reply whose entire body is the
  /// fallback arrives from bridges that quote and say nothing — and an empty
  /// preview line reads as a conversation with no messages in it, which is the
  /// one thing it is not.
  static String _ownWords(WeftDesignStrings words, WeftMessage last) {
    final own = stripReplyFallback(
      last.body,
    ).replaceAll(spoilerFallbackText, words.spoiler).trim();
    if (own.isNotEmpty) return own;
    return last.replyToEventId != null ? words.reply : '';
  }

  /// Whether the row should carry the small reply glyph.
  ///
  /// The relation decides, not the body: a reply to a photo has no text to
  /// strip and is still a reply, and a message that merely opens with a
  /// quotation is not one. `m.in_reply_to` is the only thing that knows.
  static bool _isReply(WeftMessage? last) =>
      last != null &&
      !last.redacted &&
      last.reactionKey == null &&
      last.replyToEventId != null;

  /// Whether the row carries the ticks: the user's own message. Not their own
  /// reaction, whose delivery nobody tracks and whose ticks would read as the
  /// message's.
  /// In the note to self nobody receives or reads anything, so only a message
  /// that has not left yet has something to say.
  bool _showsDelivery(WeftMessage? last) =>
      last != null &&
      last.isOwn &&
      last.reactionKey == null &&
      (!widget.chat.isNoteToSelf ||
          last.deliveryState == DeliveryState.sending ||
          last.deliveryState == DeliveryState.failed);

  /// One tick sent, two ticks arrived, two blue ticks read.
  static IconData _deliveryIcon(DeliveryState? state) => switch (state) {
    DeliveryState.sending => Icons.schedule_rounded,
    DeliveryState.failed => Icons.error_outline_rounded,
    DeliveryState.read || DeliveryState.delivered => Icons.done_all_rounded,
    _ => Icons.done_rounded,
  };
}
