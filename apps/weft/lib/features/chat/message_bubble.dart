import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

import '../../app/a11y.dart';
import '../../app/emoji_only.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/shortcuts.dart';
import '../../app/text_size.dart';
import '../../services/audio/voice_player.dart';
import 'poll_card.dart';
import 'agenda_chip.dart';
import 'attachment_bubble.dart';
import 'bridge_buttons_bar.dart';
import 'jump_to_date.dart';
import 'link_preview_card.dart';
import 'mms_placeholder_content.dart';
import 'reaction_bar.dart';
import 'reply_chip.dart';
import 'rich_text_view.dart';
import 'thread_indicator.dart';
import 'voice_playback_problem.dart';

/// Which network the messages below came over, in a merged conversation whose
/// design names it only where it changes ([WeftNetworkMark.change]).
///
/// Silent and out of the selection, as the caption in a bubble is: each
/// bubble says its network to a screen reader, and nobody wrote this.
class NetworkChangeLine extends StatelessWidget {
  const NetworkChangeLine({
    super.key,
    required this.network,
    this.bridge,
    this.imageHeaders,
  });

  final ChatNetwork network;

  /// The bridge, when Weft has no network for it.
  final BridgeIdentity? bridge;

  /// Sent with the request for its picture.
  final Map<String, String>? imageHeaders;

  /// Whether one belongs between [older] and [message].
  static bool belongs(
    BuildContext context,
    WeftMessage message,
    WeftMessage? older,
  ) =>
      context.design.message.networkMark == WeftNetworkMark.change &&
      older?.network != message.network;

  @override
  Widget build(BuildContext context) => SelectionContainer.disabled(
    child: ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(top: WeftSpace.md, bottom: WeftSpace.xs),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            NetworkGlyph(
              network: network,
              bridge: bridge,
              imageHeaders: imageHeaders,
              size: 16,
            ),
            const SizedBox(width: WeftSpace.dense),
            Flexible(
              child: Text(
                bridge?.name ?? network.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text.labelMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class DayDivider extends StatelessWidget {
  const DayDivider({super.key, required this.date, this.onTap});

  final DateTime date;

  /// Opens the jump-to-date picker. The divider itself is the control: the
  /// date is where someone looking for "what did we say in March" is already
  /// looking, and the whole row is a target a thumb finds.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final onTap = this.onTap;
    // A heading, which is what it is: the two rules either side are the visual
    // form of "a new section starts here", and marking it as a header is what
    // lets a reader jump between days instead of scrolling through them.
    Widget divider = Padding(
      padding: const EdgeInsets.symmetric(vertical: WeftSpace.lg),
      child: Row(
        children: [
          Expanded(child: Divider(color: context.palette.divider)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
            child: Text(
              DateFormat.MMMd().format(date),
              style: context.text.labelSmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Divider(color: context.palette.divider)),
        ],
      ),
    );
    if (onTap != null) {
      divider = Tooltip(
        message: context.l10n.chatJumpToDate,
        child: InkWell(onTap: onTap, child: divider),
      );
    }
    return Semantics(
      header: true,
      container: true,
      excludeSemantics: true,
      label: context.l10n.chatMessagesFromDate(DateFormat.MMMd().format(date)),
      hint: onTap == null ? null : context.l10n.chatJumpToDate,
      onTap: onTap,
      child: divider,
    );
  }
}

/// Where the messages that were unread when the chat was opened begin.
class NewMessagesDivider extends StatelessWidget {
  const NewMessagesDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.chatNewMessages;
    final color = context.colors.primary;
    final rule = Expanded(child: Divider(color: color));
    // A heading, like the day's, so that a screen reader can jump to it. Not
    // part of what a drag across the messages copies.
    return Semantics(
      header: true,
      container: true,
      excludeSemantics: true,
      label: label,
      child: SelectionContainer.disabled(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
          // The label takes what it needs, up to where a piece of each rule
          // would no longer fit, and the rules share the rest evenly.
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                rule,
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.8,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: WeftSpace.md,
                    ),
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: context.text.labelSmall?.copyWith(color: color),
                    ),
                  ),
                ),
                rule,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SwipeToReply extends StatefulWidget {
  const SwipeToReply({
    super.key,
    required this.enabled,
    required this.onReply,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onReply;
  final Widget child;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply> {
  double _drag = 0;
  bool _armed = false;

  static const double _trigger = 56;
  static const double _max = 84;

  void _update(DragUpdateDetails details, double direction) {
    final next = (_drag + details.delta.dx * direction).clamp(0.0, _max);
    if (next == _drag) return;
    final arming = next >= _trigger;
    if (arming && !_armed) unawaited(HapticFeedback.lightImpact());
    setState(() {
      _drag = next;
      _armed = arming;
    });
  }

  void _settle() {
    if (_armed) widget.onReply();
    setState(() {
      _drag = 0;
      _armed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || context.hasPointer) return widget.child;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final direction = rtl ? -1.0 : 1.0;

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: (details) => _update(details, direction),
      onHorizontalDragEnd: (_) => _settle(),
      onHorizontalDragCancel: _settle,
      child: Stack(
        children: [
          PositionedDirectional(
            start: 0,
            top: 0,
            bottom: 0,
            child: Opacity(
              opacity: (_drag / _trigger).clamp(0.0, 1.0),
              child: Icon(
                Icons.reply_rounded,
                color: _armed
                    ? context.colors.primary
                    : context.colors.onSurfaceVariant,
              ),
            ),
          ),
          AnimatedContainer(
            // Instant under the finger, sprung on release.
            duration: _drag == 0 ? WeftMotion.fast : Duration.zero,
            curve: Curves.easeOut,
            transform: Matrix4.translationValues(_drag * direction, 0, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

/// Hover and right-click, for platforms that have a pointer.
///
/// The Slack shape: resting, the bubble is clean; hovering slides in a small
/// cluster — reply, react, more — at the bubble's shoulder, and a secondary
/// click anywhere on the bubble opens the full context menu at the cursor.
/// On touch platforms this is a pass-through and costs one widget.
class _BubbleHoverShell extends StatefulWidget {
  const _BubbleHoverShell({
    required this.own,
    required this.child,
    this.onQuickReply,
    this.onQuickReact,
    this.onActionsAt,
    this.onHover,
  });

  final bool own;
  final Widget child;
  final VoidCallback? onQuickReply;
  final ValueChanged<BuildContext>? onQuickReact;
  final void Function(Offset globalPosition)? onActionsAt;
  final ValueChanged<bool>? onHover;

  @override
  State<_BubbleHoverShell> createState() => _BubbleHoverShellState();
}

class _BubbleHoverShellState extends State<_BubbleHoverShell> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    if (!context.hasPointer) return widget.child;

    return MouseRegion(
      onEnter: (_) {
        setState(() => _hovered = true);
        widget.onHover?.call(true);
      },
      onExit: (_) {
        setState(() => _hovered = false);
        widget.onHover?.call(false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        // Silent to a screen reader. A `GestureDetector` that declares any tap
        // recogniser exports a tappable node, and a right-click-only one
        // exports it with nothing to say — an unnamed control the width of the
        // row, sitting over the named one. The route walk found ten of them on
        // the Mac inbox and nine more in a conversation. The menu itself loses
        // nothing: every verb in it is reachable from the row's own actions,
        // and a pointer is the only thing that can raise it.
        excludeFromSemantics: true,
        onSecondaryTapUp: widget.onActionsAt == null
            ? null
            : (details) => widget.onActionsAt!(details.globalPosition),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            widget.child,
            PositionedDirectional(
              top: -10,
              // At the bubble's shoulder: the side away from the screen edge,
              // so the cluster never hangs outside the window.
              start: widget.own ? 0 : null,
              end: widget.own ? null : 0,
              child: IgnorePointer(
                ignoring: !_hovered,
                child: AnimatedOpacity(
                  opacity: _hovered ? 1 : 0,
                  duration: WeftMotion.fast,
                  child: Material(
                    elevation: 3,
                    borderRadius: WeftRadius.pill,
                    color: context.colors.surfaceContainerHigh,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.onQuickReply != null)
                          IconButton(
                            tooltip: context.l10n.messageActionReply,
                            visualDensity: VisualDensity.compact,
                            iconSize: 17,
                            icon: const Icon(Icons.reply_rounded),
                            onPressed: widget.onQuickReply,
                          ),
                        if (widget.onQuickReact != null)
                          Builder(
                            builder: (anchor) => IconButton(
                              tooltip: context.l10n.chatQuickReact,
                              visualDensity: VisualDensity.compact,
                              iconSize: 17,
                              icon: const Icon(Icons.add_reaction_outlined),
                              onPressed: () => widget.onQuickReact!(anchor),
                            ),
                          ),
                        if (widget.onActionsAt != null)
                          Builder(
                            builder: (buttonContext) => IconButton(
                              tooltip: context.l10n.commonMore,
                              visualDensity: VisualDensity.compact,
                              iconSize: 17,
                              icon: const Icon(Icons.more_horiz_rounded),
                              onPressed: () {
                                final box =
                                    buttonContext.findRenderObject()!
                                        as RenderBox;
                                widget.onActionsAt!(
                                  box.localToGlobal(
                                    box.size.bottomCenter(Offset.zero),
                                  ),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A stable, readable colour for one sender, derived from their id.
///
/// Hue from the hash, saturation fixed, lightness picked per theme so the
/// name clears the peer bubble's fill in both modes.
Color _senderColor(BuildContext context, String senderId) {
  final hue = (senderId.hashCode & 0x7fffffff) % 360;
  final dark = Theme.of(context).brightness == Brightness.dark;
  return HSLColor.fromAHSL(
    1,
    hue.toDouble(),
    0.55,
    dark ? 0.72 : 0.34,
  ).toColor();
}

class MessageBubble extends ConsumerWidget {
  const MessageBubble({
    super.key,
    required this.message,
    this.bridge,
    this.replyBridge,
    this.delivery,
    this.deliveryIsComplete = true,
    this.sendFailure,
    required this.showNetwork,
    this.showSender = false,
    required this.groupedWithPrevious,
    this.groupedWithNext = false,
    this.previousAt,
    this.senderAvatar,
    this.replyPreview,
    this.onVote,
    this.onEndPoll,
    this.onRespondInvite,
    this.onAddInviteToCalendar,
    this.onOpenInviteInApp,
    this.onEditInvite,
    this.onCancelInvite,
    this.inviteSaved = false,
    this.content,
    this.highlighted = false,
    this.waiting = false,
    this.transcribing = false,
    this.onOpen,
    this.onTranscribe,
    this.transcriptionError,
    this.transcriptionNeedsSetup = false,
    this.onRetranscribe,
    this.onActions,
    this.onActionsAt,
    this.onCopy,
    this.onQuickReply,
    this.onQuickReact,
    this.onEdit,
    this.onDelete,
    this.onReact,
    this.onHover,
    this.onJumpToReply,
    this.onToggleReaction,
    this.onAddReaction,
    this.onShowReactionSenders,
    this.onTapLink,
    this.onTapMention,
    this.onOpenSender,
    this.thread,
    this.onOpenThread,
    this.conversation,
    this.onDevice = false,
    this.noReceiver = false,
  });

  /// The bridge [message] came over, when Weft has no network for it.
  final BridgeIdentity? bridge;

  /// The same for the message [replyPreview] quotes.
  final BridgeIdentity? replyBridge;

  /// Whether nobody else receives the message, as in the note to self: it is
  /// then marked only while it is sending or when it failed.
  final bool noReceiver;

  bool get _showsDelivery =>
      !onDevice &&
      (!noReceiver ||
          const {
            DeliveryState.sending,
            DeliveryState.failed,
          }.contains(delivery ?? message.deliveryState));

  /// Whether the message exists on this device only, as the AI companion's
  /// do. Nothing about it is looked up anywhere — no link card, which would
  /// ask the homeserver, and no calendar chip, which may ask the AI — and it
  /// has no network to have been sent on, so no ticks.
  final bool onDevice;

  /// The loaded messages of this conversation, for the calendar chip's title.
  /// Read only when the chip is tapped.
  final Iterable<WeftMessage> Function()? conversation;

  /// The thread hanging off this message, when one does. Null for the
  /// overwhelming majority of bubbles, and null inside a thread view — where
  /// the root is already the thing being read and an indicator pointing at it
  /// would be a way back to where the reader already is.
  final ThreadSummary? thread;

  /// Opens [thread]. Null in a preview, where nothing on a message acts.
  final VoidCallback? onOpenThread;

  /// Opens the attachment full screen. Null for a message that has none.
  final VoidCallback? onOpen;

  /// Sends the local user's new selection on this message's poll. Null for
  /// everything else.
  final ValueChanged<Set<String>>? onVote;

  /// Ends this message's poll. Null unless the reader may.
  final VoidCallback? onEndPoll;

  /// Answers this message's calendar invitation.
  final void Function(CalendarReply reply, DateTime? proposedStart)?
  onRespondInvite;

  /// Puts this message's invitation into the device calendar.
  final VoidCallback? onAddInviteToCalendar;

  /// Hands the invitation to a calendar app the user picks. Null where the
  /// platform has no way to. The rectangle is the button's, on the screen.
  final void Function(Rect? origin)? onOpenInviteInApp;

  /// Sender only: re-times this message's invitation.
  final VoidCallback? onEditInvite;

  /// Sender only: calls this message's invitation off.
  final VoidCallback? onCancelInvite;

  /// Whether this message's invitation was saved to the device calendar,
  /// which then follows it.
  final bool inviteSaved;

  /// Whether to print the sender's name above the content — group chats,
  /// where "who wrote this" is not answered by which side it sits on.
  final bool showSender;

  /// What this message is answering, already resolved across every leg of a
  /// merged chat. Null when it is not a reply.
  final ReplyPreview? replyPreview;

  /// Long-press: the action sheet.
  final VoidCallback? onActions;

  /// Right-click and the hover cluster's "more": the context menu, at the
  /// pointer.
  final void Function(Offset globalPosition)? onActionsAt;

  /// ⌘C while this bubble holds focus.
  ///
  /// Registered on the bubble rather than on the list so that the *focused*
  /// message is the one copied — `Actions` resolves from the focus outwards, so
  /// the innermost handler is by definition the bubble the reader is on. The
  /// chat's own handler sits above it and is what answers when the focus is
  /// anywhere else in the thread, which is where a live selection puts it.
  final VoidCallback? onCopy;

  /// The hover cluster's one-click verbs.
  final VoidCallback? onQuickReply;
  final ValueChanged<BuildContext>? onQuickReact;

  /// E, Delete and ⌘⇧\ with this bubble focused — null where the verb does
  /// not apply, so the key carries on to the chat, which answers for the
  /// bubble under the pointer instead. R is [onQuickReply].
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onReact;

  /// The pointer arriving on the bubble (true) or leaving it (false).
  final ValueChanged<bool>? onHover;

  /// The sheet's everyday verbs, offered on the bubble itself.
  ///
  /// A screen reader reaches the action sheet through the long-press action,
  /// but that is a gesture to know about and a sheet to walk through for every
  /// reply. As custom actions the same verbs are in TalkBack's actions menu, on
  /// VoiceOver's rotor and in Switch Access's menu, one step from the message.
  /// Each one only where the bubble already offers it — a message that cannot
  /// be edited has no Edit here either.
  Map<CustomSemanticsAction, VoidCallback> _semanticsActions(AppL10n l10n) {
    final react = onReact;
    final hasText =
        message.kind == MessageKind.text && message.body.trim().isNotEmpty;
    return {
      if (onQuickReply case final reply? when !message.redacted)
        CustomSemanticsAction(label: l10n.messageActionReply): reply,
      if (react != null && !message.redacted)
        CustomSemanticsAction(label: l10n.chatQuickReact): react,
      if (onCopy case final copy? when hasText && !message.redacted)
        CustomSemanticsAction(label: l10n.messageActionCopy): copy,
      CustomSemanticsAction(label: l10n.messageActionEdit): ?onEdit,
      CustomSemanticsAction(label: l10n.commonDelete): ?onDelete,
      CustomSemanticsAction(label: l10n.groupMemberProfile): ?onOpenSender,
    };
  }

  /// Reply-chip tap. Takes the target's event id rather than closing over it,
  /// so the bubble does not need to know how the list scrolls.
  final ValueChanged<String>? onJumpToReply;

  final ValueChanged<ReactionTally>? onToggleReaction;
  final ValueChanged<BuildContext>? onAddReaction;
  final ValueChanged<ReactionTally>? onShowReactionSenders;

  final void Function(String url, String label)? onTapLink;
  final void Function(RichMention mention)? onTapMention;

  /// A tap on the sender's picture or name; null when there is nobody to open.
  final VoidCallback? onOpenSender;

  /// Replaces the bubble's own content.
  ///
  /// Set for an in-flight upload, which is driven by an `UploadTask` rather
  /// than by the stand-in message supplying the chrome around it, and for an
  /// album, which draws several messages inside the chrome of its newest.
  final Widget? content;

  /// Pulse marking the message a jump landed on.
  final bool highlighted;

  /// Whether it is the question the user has not answered.
  final bool waiting;

  /// A transcription is running for this message.
  final bool transcribing;

  final WeftMessage message;

  /// The ticks to draw, which is not always what the message carries: a read
  /// receipt is the only thing that can turn `delivered` into `read`, and it
  /// arrives separately from the event that is being ticked.
  final DeliveryState? delivery;

  /// Why a [DeliveryState.failed] message did not leave, when that is known.
  /// One that is only waiting for the connection draws the clock it drew
  /// while sending, because it is still on its way.
  final SendFailure? sendFailure;

  /// Whether [delivery] is the whole truth, or as far as anything can see.
  ///
  /// False when the user has read receipts switched off. Bridges relay the
  /// public receipt to the remote network as its own read marker and nearly all
  /// of them stop relaying the other direction in return, so the user who
  /// turned it off is also the user whose blue ticks will never arrive — and two
  /// grey ticks then say "they have not looked at it" about a message that may
  /// well have been read an hour ago. Saying so is the honest version; leaving
  /// the mark to be misread is not.
  final bool deliveryIsComplete;

  /// Set for an untranscribed voice message when an endpoint is configured.
  final VoidCallback? onTranscribe;

  /// Why the last transcription of this message failed, shown with a
  /// retry; null when it did not.
  final String? transcriptionError;

  /// Whether it failed because nothing is set up to transcribe: the line
  /// says so and [onTranscribe] sets it up instead of retrying.
  final bool transcriptionNeedsSetup;

  /// Long-press action on an existing transcript.
  final VoidCallback? onRetranscribe;

  /// In a merged chat every bubble states which network it came from —
  /// otherwise the merged view loses information the user needs.
  final bool showNetwork;

  final bool groupedWithPrevious;

  /// When the message above was sent. Where a run says the time once, over its
  /// first message, one sent in a later minute says its own.
  final DateTime? previousAt;

  /// The sender's face at a size, silent, for one the repository does not
  /// know, such as the AI companion.
  final Widget Function(double size)? senderAvatar;

  /// Whether the message under this one continues its run.
  final bool groupedWithNext;

  /// Who said this, and on what — the two facts a reader cannot get from the
  /// words, because the side of the screen a bubble sits on and the hairline
  /// down its edge are both purely visual.
  ///
  /// Deliberately *not* the whole bubble as one node. The body carries links
  /// and mention pills that have to stay reachable as controls, and merging
  /// them into a sentence would trade six findings for a worse one.
  String _senderLabel(AppL10n l10n) => semanticsSentence([
    message.isOwn ? l10n.commonYou : message.senderName,
    if (showNetwork) l10n.chatOnNetwork(bridge?.name ?? message.network.label),
  ]);

  /// The metadata row as one clause: when it was sent, and — for the user's own
  /// messages — how far it got. Currently three nodes, one of which is an
  /// unlabelled 13dp tick.
  String _metaLabel(AppL10n l10n) => semanticsSentence([
    l10n.chatSentAt(clockFormat().format(message.timestamp)),
    // The effective state, so a reader is told "Read" exactly when the ticks
    // are blue. Two answers to the same question is worse than either.
    if (_showsDelivery &&
        message.isOwn &&
        sendFailure?.retriesAutomatically != true)
      l10n.deliveryState(delivery ?? message.deliveryState),
    if (message.isOwn && sendFailure != null)
      l10n.sendFailureReason(sendFailure!),
    // And, when the ticks cannot say more, *why*. Two grey ticks with receipts
    // switched off do not mean "they have not looked at it" — they mean nobody
    // is telling us, and the difference is the whole reason the tick is looked
    // at. A screen reader gets it in the same clause the sighted reader gets
    // from the tooltip.
    if (message.isOwn && !noReceiver && !deliveryIsComplete)
      l10n.deliveryUnknownReason,
  ]);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rewrites the bubble's times when the device's 12/24-hour setting changes.
    MediaQuery.alwaysUse24HourFormatOf(context);
    final palette = context.palette;
    final own = message.isOwn;
    final accent = palette.networkColor(message.network);

    // Without a bubble, a run stands beside its sender's face, under a line
    // with their name and the time.
    final style = context.design.message;
    final plain = WeftMessageFrame.isPlain(context, own: own);
    final headed = plain && !groupedWithPrevious;
    final repeatsTime =
        groupedWithPrevious &&
        previousAt != null &&
        message.timestamp.difference(previousAt!).inMinutes == 0 &&
        message.timestamp.minute == previousAt!.minute;
    final showClock = !plain || !headed && !repeatsTime;
    final marked =
        !message.redacted && (message.isAutoReply || message.isEdited);
    final gutter = plain ? style.avatarSize + WeftSpace.md : 0.0;

    // Whether the words and the time share a line: only for a plain text
    // body. Media, polls, invitations and voice notes have a shape of their
    // own, and the time goes under them as it always has.
    final inlineMeta =
        content == null &&
        !message.redacted &&
        !rendersAsAttachment(message) &&
        message.kind != MessageKind.location &&
        message.calendarInvite == null &&
        !(message.kind == MessageKind.poll && message.poll != null) &&
        message.kind != MessageKind.voice;

    // A few emoji and nothing else are drawn large, the way every messenger
    // draws them: a single 👍 at body size is a speck in its bubble.
    final emojiCount = inlineMeta && message.kind == MessageKind.text
        ? emojiOnlyCount(messageDocument(message).plainText)
        : 0;
    // And, if the reader asked, without the bubble behind them — though not
    // on a reply, whose quote needs the bubble to belong to anything.
    final bare =
        emojiCount > 0 &&
        replyPreview == null &&
        !ref.watch(emojiOnlyBubbleProvider);
    // The clock and the ticks are coloured for the fill they sit on, which
    // without a bubble is the page.
    final metaGround = bare ? context.colors.surface : palette.ownBubble;
    final metaInk = bare ? context.colors.onSurface : palette.ownBubbleText;
    final metaMuted = bare
        ? context.colors.onSurfaceVariant
        : palette.mutedOnBubble(own);

    final meta = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        // Before the edited marker and before the
        // clock, because it is the one fact about this
        // bubble a reader could not work out for
        // themselves: nobody typed it. Six months
        // later, "did I say that or did the model" is
        // not a question a transcript should leave
        // open.
        if (message.isAutoReply && !message.redacted) ...[
          _AutoReplyMarker(own: own),
          const SizedBox(width: WeftSpace.xs),
        ],
        if (message.isEdited && !message.redacted) ...[
          _EditedMarker(message: message, own: own),
          const SizedBox(width: WeftSpace.xs),
        ],
        // The time and the tick are one clause — "Sent
        // 14:32, Read" — rather than a bare number followed
        // by an unlabelled 13dp glyph whose only difference
        // between delivered and read is its colour.
        //
        // And out of the selection: dragging across an
        // exchange to paste it into a mail should give
        // what was said, not `Hello there 13:56 See you
        // at six 13:57`. The clock is chrome about the
        // message, the same as the tick beside it, and
        // the reader who wants it can see it on screen.
        if (showClock)
          SelectionContainer.disabled(
            child: Semantics(
              container: true,
              excludeSemantics: true,
              // Said with the sender where there is not always a clock.
              label: plain ? null : _metaLabel(context.l10n),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    clockFormat().format(message.timestamp),
                    style: context.text.labelSmall?.copyWith(
                      fontSize: 10,
                      color: metaMuted,
                    ),
                  ),
                  if (own && _showsDelivery) ...[
                    const SizedBox(width: WeftSpace.xxs),
                    Tooltip(
                      // The reason rides on the tooltip, not
                      // on a second glyph. There is no mark
                      // for "we are not being told" that a
                      // reader would not have to be taught,
                      // and a third tick shape would be one
                      // more thing to learn in a vocabulary
                      // whose whole value is that it is
                      // already known.
                      message: semanticsSentence([
                        if (sendFailure?.retriesAutomatically != true)
                          context.l10n.deliveryState(delivery),
                        if (sendFailure != null)
                          context.l10n.sendFailureReason(sendFailure!),
                        if (!deliveryIsComplete)
                          context.l10n.deliveryUnknownReason,
                      ]),
                      // On a tap, not a hold. Holding a bubble is how its
                      // actions are reached, and a hold that happened to land
                      // on the tick raised this label instead and swallowed
                      // the gesture. A pointer still gets it on hover.
                      triggerMode: TooltipTriggerMode.tap,
                      excludeFromSemantics: true,
                      child: Icon(
                        // The vocabulary everyone already
                        // knows: one tick sent, two ticks
                        // arrived, two blue ticks read. Every
                        // state past sending used to draw the
                        // same double tick in the same
                        // colour, so the mark said only "not
                        // failed" — and the one thing it is
                        // looked at for is whether the other
                        // side has seen it.
                        switch (delivery) {
                          DeliveryState.sending => Icons.schedule_rounded,
                          DeliveryState.failed
                              when sendFailure?.retriesAutomatically ?? false =>
                            Icons.schedule_rounded,
                          DeliveryState.failed => Icons.error_outline_rounded,
                          DeliveryState.sent => Icons.done_rounded,
                          _ => Icons.done_all_rounded,
                        },
                        size: 13,
                        color: switch (delivery) {
                          // Corrected against the bubble it
                          // sits on, not taken raw. In high
                          // contrast `colorScheme.error` is
                          // a near-white pink meant for a
                          // dark surface, and the own bubble
                          // there is near-white too — so the
                          // one tick that says a message
                          // never left was invisible at
                          // 1.05:1. Found by the golden, not
                          // by reading this line.
                          DeliveryState.failed
                              when !(sendFailure?.retriesAutomatically ??
                                  false) =>
                            WeftContrast.beside(
                              metaInk,
                              context.colors.error,
                              metaGround,
                            ),
                          // Against the bubble, not the
                          // page: the token is corrected for
                          // the inbox row's background, and
                          // in a dark theme that blue lands
                          // on the own bubble's pale fill at
                          // 1.3:1 — the most important of the
                          // five marks, and the hardest to
                          // see.
                          DeliveryState.read => palette.readReceiptOn(
                            metaGround,
                            ink: metaInk,
                          ),
                          _ =>
                            bare
                                ? metaMuted
                                : palette.mutedOnBubble(true, alpha: 0.7),
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );

    final Widget? agenda = content == null && !message.redacted && !onDevice
        ? AgendaChip(message: message, conversation: conversation)
        : null;
    // A card is as wide as the conversation, so it goes under the message
    // rather than into its column.
    final agendaIsCard = WeftSuggestionCard.isCard(context);

    // What belongs to a message without a bubble stands in its column.
    Widget under(Widget child) => plain
        ? Padding(
            padding: EdgeInsetsDirectional.only(start: gutter),
            child: child,
          )
        : child;

    final bubble = AnimatedContainer(
      duration: WeftMotion.slow,
      curve: WeftMotion.standard,
      decoration: BoxDecoration(
        color: highlighted
            ? context.colors.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: WeftRadius.allMd,
      ),
      // Held off the far edge on a phone, so the two sides of a conversation
      // read as two sides: a bubble that runs the full width of the screen is
      // told apart from its reply by colour alone. A Mac window already caps
      // the reading column, and insetting it again would only narrow it.
      padding: EdgeInsetsDirectional.only(
        top: groupedWithPrevious
            ? 2
            : WeftMessageFrame.isPlain(context, own: false)
            ? WeftSpace.md
            : WeftSpace.sm,
        start: own && !context.isMac ? WeftSpace.huge : 0,
        // Nothing on the page has a side to be told apart by.
        end: !own && !plain && !context.isMac ? WeftSpace.huge : 0,
      ),
      child: Column(
        crossAxisAlignment: own
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: own
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            crossAxisAlignment: plain
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.end,
            children: [
              // Who said it, as a face. A group named its senders in text and
              // showed no picture at all, which leaves a wall of identical
              // bubbles to be told apart by reading — and the name only
              // appears on the first message of a run, so most of them said
              // nothing. The gutter is held even on grouped messages, so a run
              // stays aligned under its own avatar.
              if (plain || showSender && !own) ...[
                SizedBox(
                  width: plain ? style.avatarSize : style.avatarSize + 2,
                  child: groupedWithPrevious
                      ? null
                      : senderAvatar?.call(style.avatarSize) ??
                            _SenderTap(
                              onTap: onOpenSender,
                              child: Consumer(
                                builder: (context, ref, _) => WeftAvatar(
                                  label: message.senderName,
                                  // Asked again after each sync, and redrawn when
                                  // the answer changes. The repository may only be
                                  // *fetching* the picture the first time it is
                                  // asked, and nothing else tells this bubble when
                                  // it has arrived.
                                  imageUrl: ref.watch(
                                    chatsProvider.select(
                                      (_) => ref
                                          .read(chatRepositoryProvider)
                                          .avatarUrlFor(
                                            message.senderId,
                                            roomId: message.roomId,
                                          ),
                                    ),
                                  ),
                                  imageHeaders: ref.watch(mediaHeadersProvider),
                                  size: style.avatarSize,
                                  bridge: bridge,
                                  networks: [
                                    if (showNetwork &&
                                        style.networkMark ==
                                            WeftNetworkMark.avatar)
                                      message.network,
                                  ],
                                  badgeShare: 0.45,
                                  // The bubble's own node already opens with the
                                  // sender's name; a second one would say it twice.
                                  semanticsLabel: '',
                                ),
                              ),
                            ),
                ),
                SizedBox(width: plain ? WeftSpace.md : WeftSpace.xs),
              ],
              Flexible(
                child: _BubbleHoverShell(
                  own: own,
                  onQuickReply: onQuickReply,
                  onQuickReact: onQuickReact,
                  onActionsAt: onActionsAt,
                  onHover: onHover,
                  child: Actions(
                    actions: <Type, Action<Intent>>{
                      CopyMessageIntent: WeftGuardedAction<CopyMessageIntent>(
                        onInvoke: () => onCopy?.call(),
                        enabled: () => onCopy != null,
                      ),
                      ...messageKeyActions(
                        reply: onQuickReply,
                        edit: onEdit,
                        delete: onDelete,
                        react: onReact,
                      ),
                    },
                    child: WeftFocusable(
                      // The bubble is a group, not a control: it holds a body whose
                      // links and mention pills must stay individually reachable,
                      // so its children keep speaking and keep their own focus
                      // nodes. What the group adds is the header a sighted user
                      // reads off the bubble's position and colour — who, and on
                      // what leg.
                      button: false,
                      excludeSemantics: false,
                      label: plain
                          ? semanticsSentence([
                              _senderLabel(context.l10n),
                              _metaLabel(context.l10n),
                            ])
                          : _senderLabel(context.l10n),
                      // Long-press rather than a visible affordance: a button per
                      // bubble is six controls per screen the reader has to look
                      // past to read the conversation. On a keyboard the same
                      // sheet is Enter, since there is no long-press to make — and
                      // deliberately not a tap, which would put a menu in front of
                      // anyone who touched a message.
                      //
                      // Not on a pointer, though. A mouse's long-press is a click
                      // held still for half a second, which is how a careful
                      // drag-select *starts* — and a menu opening under the
                      // cursor mid-selection is the worst possible answer to it.
                      // Desktop has two better affordances for the same sheet
                      // already: right-click and the hover cluster.
                      onActivate: onActions,
                      onLongPress: context.hasPointer ? null : onActions,
                      onLongPressHint: context.l10n.chatShowActionsHint,
                      customSemanticsActions: _semanticsActions(context.l10n),
                      borderRadius: WeftRadius.allLg,
                      child: WeftMessageFrame(
                        own: own,
                        bare: bare,
                        joinsAbove: groupedWithPrevious,
                        joinsBelow: groupedWithNext,
                        // A merged chat marks each bubble's origin with a
                        // hairline in the network's colour — readable without
                        // stealing attention.
                        networkEdge: showNetwork ? accent : null,
                        outline: waiting
                            ? WeftContrast.ensure(
                                context.todoColors.medium.strong,
                                context.colors.surfaceContainerLowest,
                                minRatio: 3,
                              )
                            : null,
                        // Never shorter than a finger. With the time on
                        // the text's own line a one-line message is 36
                        // points tall, and the bubble is a long-press target:
                        // under the 48 the touch guideline asks for. A
                        // pointer needs no such floor.
                        //
                        // Nor does a line in a run without bubbles: the rows
                        // touch, so there is no gap between them to give it,
                        // and the run would fall apart into single messages.
                        minHeight: context.hasPointer
                            ? 0
                            : plain && !headed
                            ? _plainLineHeight
                            : kWeftMinTapTarget,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          // Centred in whatever the floor above adds.
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (showNetwork &&
                                !groupedWithPrevious &&
                                context.design.message.networkMark ==
                                    WeftNetworkMark.bubble) ...[
                              // Silent, all of it. The bubble's group node opens
                              // with "Anna Maven, on WhatsApp"; the glyph carries
                              // the network's name and the caption beside it
                              // repeats the same word, so on a device a merged
                              // thread announced every leg three times over —
                              // "Anna Maven, on WhatsApp. WhatsApp. WhatsApp."
                              // This row is how a *sighted* reader learns which
                              // network a bubble came from, and a reader who has
                              // already been told does not need it twice more.
                              //
                              // And out of the selection, for the reason the
                              // clock under the bubble is: it is a badge about
                              // the message, not a word anybody wrote, and an
                              // excerpt dragged out of a merged thread should
                              // not paste as `Signal Got it, thanks`.
                              SelectionContainer.disabled(
                                child: ExcludeSemantics(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      NetworkGlyph(
                                        network: message.network,
                                        bridge: bridge,
                                        imageHeaders: ref.watch(
                                          mediaHeadersProvider,
                                        ),
                                        size: 12,
                                      ),
                                      const SizedBox(width: WeftSpace.xs),
                                      Text(
                                        bridge?.name ?? message.network.label,
                                        style: context.text.labelSmall?.copyWith(
                                          // The label is text and owes 4.5:1; the
                                          // hairline beside it is a graphic and owes
                                          // 3:1, which is why they are two tokens.
                                          color: own
                                              ? palette.mutedOnBubble(
                                                  true,
                                                  alpha: 0.8,
                                                )
                                              : palette.networkTextColor(
                                                  message.network,
                                                ),
                                          fontWeight: FontWeight.w700,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: WeftSpace.xxs),
                            ],
                            // Groups say who wrote each message. Coloured by a
                            // stable hash of the sender so the same person keeps
                            // the same colour all the way up the thread; excluded
                            // from semantics because the bubble's group node
                            // already opens with the sender's name.
                            if (headed)
                              _SenderTap(
                                onTap: onOpenSender,
                                child: _PlainHeader(message: message),
                              )
                            else if (showSender &&
                                !own &&
                                !groupedWithPrevious) ...[
                              _SenderTap(
                                onTap: onOpenSender,
                                child: ExcludeSemantics(
                                  child: Text(
                                    message.senderName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.text.labelSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: _senderColor(
                                        context,
                                        message.senderId,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 2),
                            ],
                            // Inside the bubble, above everything: the quote is
                            // part of what this message says, not chrome around it.
                            if (replyPreview != null)
                              ReplyChip(
                                preview: replyPreview!,
                                own: own,
                                bridge: replyBridge,
                                imageHeaders: ref.watch(mediaHeadersProvider),
                                onTap: onJumpToReply == null
                                    ? null
                                    : () =>
                                          onJumpToReply!(replyPreview!.eventId),
                              ),
                            if (content != null)
                              content!
                            // Before the attachment and voice branches, not after:
                            // a redacted event keeps whatever `attachmentUrl` it
                            // was mapped with, and a deleted photo that still drew
                            // its own bubble would be a deletion that did nothing.
                            else if (message.redacted)
                              Text(
                                context.l10n.chatMessageDeleted,
                                style: context.text.bodyMedium?.copyWith(
                                  fontStyle: FontStyle.italic,
                                  color: palette.mutedOnBubble(own),
                                ),
                              )
                            // Before the attachment branch too: an encrypted
                            // event's metadata says nothing about what is in it.
                            else if (message.undecryptable)
                              _UndecryptableContent(own: own)
                            else if (message.mms case final mms?)
                              MmsPlaceholderContent(mms: mms, own: own)
                            else if (rendersAsAttachment(message))
                              AttachmentBubble(
                                message: message,
                                own: own,
                                onOpen: onOpen,
                                transcribing: transcribing,
                                onTranscribe: onTranscribe,
                                transcriptionError: transcriptionError,
                                transcriptionNeedsSetup:
                                    transcriptionNeedsSetup,
                                onRetranscribe: onRetranscribe,
                                // A caption is message text under a picture, so
                                // it takes the same accent and the same handlers
                                // the text branch below does — a link the reader
                                // taps must open the same way whichever bubble it
                                // is in.
                                accent: accent,
                                onTapLink: onTapLink,
                                onTapMention: onTapMention,
                              )
                            else if (message.kind == MessageKind.location)
                              _LocationContent(message: message, own: own)
                            else if (message.calendarInvite != null)
                              _CalendarInviteContent(
                                message: message,
                                own: own,
                                onRespond: onRespondInvite,
                                onAddToCalendar: onAddInviteToCalendar,
                                onOpenInApp: onOpenInviteInApp,
                                onEditTime: own ? onEditInvite : null,
                                onCancel: own ? onCancelInvite : null,
                                saved: inviteSaved,
                              )
                            else if (message.kind == MessageKind.poll &&
                                message.poll != null)
                              PollCard(
                                poll: message.poll!,
                                own: own,
                                onVote: onVote,
                                onEnd: onEndPoll,
                              )
                            else if (message.kind == MessageKind.voice)
                              _VoiceContent(
                                message: message,
                                own: own,
                                transcribing: transcribing,
                                onTranscribe: onTranscribe,
                                transcriptionError: transcriptionError,
                                transcriptionNeedsSetup:
                                    transcriptionNeedsSetup,
                                onRetranscribe: onRetranscribe,
                              )
                            else ...[
                              // The time rides the last line of the words
                              // when there is room beside them and drops
                              // under, at the trailing edge, when there is
                              // not. A line of its own under every message
                              // made a one-word reply three rows tall, and a
                              // thread mostly whitespace and timestamps.
                              Wrap(
                                alignment: WrapAlignment.end,
                                crossAxisAlignment: WrapCrossAlignment.end,
                                spacing: WeftSpace.sm,
                                runSpacing: 0,
                                children: [
                                  MessageTextScale(
                                    child: RichTextView.message(
                                      message: message,
                                      baseStyle:
                                          context.text.bodyMedium?.copyWith(
                                            fontSize: emojiCount > 0
                                                ? _emojiOnlySize(
                                                    context,
                                                    emojiCount,
                                                  )
                                                : null,
                                            color: own
                                                ? palette.ownBubbleText
                                                : palette.peerBubbleText,
                                          ) ??
                                          TextStyle(
                                            color: own
                                                ? palette.ownBubbleText
                                                : palette.peerBubbleText,
                                          ),
                                      // Links and mention pills take the
                                      // network's colour on a peer bubble and
                                      // the bubble's own ink on the user's,
                                      // where the accent would be invisible
                                      // against the primary fill it is
                                      // derived from.
                                      accent: own
                                          ? palette.ownBubbleText
                                          : accent,
                                      onTapLink: onTapLink,
                                      onTapMention: onTapMention,
                                    ),
                                  ),
                                  if (showClock || marked) meta,
                                ],
                              ),
                              // Buttons a business sent, which the bridge
                              // could only write out as text — see
                              // [BridgeButtonsBar].
                              if (messageContent(message).buttons
                                  case final buttons
                                  when buttons.isNotEmpty && !onDevice)
                                BridgeButtonsBar(
                                  buttons: buttons,
                                  senderId: message.senderId,
                                  accent: own ? palette.ownBubbleText : accent,
                                  onTapLink: onTapLink,
                                ),
                            ],
                            if (!inlineMeta && (showClock || marked)) ...[
                              const SizedBox(height: 2),
                              meta,
                            ],
                            if (waiting)
                              Text(
                                context.l10n.chatWaitingForYou,
                                style: context.text.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: WeftContrast.ensure(
                                    context.todoColors.medium.strong,
                                    palette.peerBubble,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          // Under the bubble rather than inside it, for the same reason the
          // reaction bar is: the card is *about* the message, not part of what
          // the sender said. It draws nothing at all unless the reader has
          // switched previews on and the homeserver had an answer — see
          // [LinkPreviewCard].
          if (content == null && !onDevice)
            under(
              LinkPreviewCard(message: message, own: own, onTapUrl: onTapLink),
            ),
          // Same reasoning, same place: the chip is an action *about* the
          // message. It renders nothing unless the detector found a date
          // worth offering — see [AgendaChip].
          if (agenda != null && !agendaIsCard) agenda,
          // Outside the bubble's decoration, deliberately. A chip on the own
          // bubble's primary fill would have to fight it for contrast, and the
          // bar belongs to the message rather than being part of what it says.
          //
          // Two points above it and no more. Outside the bubble is not the same
          // as *away* from it: a bar a thumb's width below reads as belonging to
          // the gap rather than to the message, which is what it looked like
          // while the chips' tap padding was centred. The chips now grow
          // downwards, so this is the whole of the gap and it is deliberate.
          // Directional insets throughout, so a mirrored thread keeps the bar
          // under the edge the bubble is anchored to.
          // Under the bubble, above the reactions. A thread is *where the rest
          // of this conversation went*, so it belongs closer to the message
          // than a tally of emoji does — and outside the bubble for the same
          // reason the bar is: it is about the message rather than part of what
          // was said.
          if (thread != null)
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: plain ? gutter : WeftSpace.xs,
                end: WeftSpace.xs,
                top: WeftSpace.xxs,
              ),
              child: ThreadIndicator(
                thread: thread!,
                own: own,
                onOpen: onOpenThread,
              ),
            ),
          if (message.reactions.isNotEmpty && onToggleReaction != null)
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: plain ? gutter : WeftSpace.xs,
                end: WeftSpace.xs,
                top: WeftSpace.xxs,
              ),
              child: ReactionBar(
                tallies: message.reactions,
                own: own,
                onToggle: onToggleReaction!,
                onShowSenders: onShowReactionSenders,
                onAdd: onAddReaction,
              ),
            ),
        ],
      ),
    );
    if (agenda == null || !agendaIsCard) return bubble;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [bubble, agenda],
    );
  }
}

/// The least height of a line in a run without bubbles, for a finger.
const double _plainLineHeight = 28;

/// Who and when, once over a run of messages that has no bubble. The message
/// itself says both to a screen reader, and nobody typed this into the chat,
/// so it is out of the selection.
/// The sender's picture or name, opening who they are. Not a control of its
/// own to a screen reader, which finds the same thing among the bubble's
/// actions.
class _SenderTap extends StatelessWidget {
  const _SenderTap({required this.onTap, required this.child});

  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => onTap == null
      ? child
      : MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onTap,
            excludeFromSemantics: true,
            behavior: HitTestBehavior.opaque,
            child: child,
          ),
        );
}

class _PlainHeader extends StatelessWidget {
  const _PlainHeader({required this.message});

  final WeftMessage message;

  @override
  Widget build(BuildContext context) => SelectionContainer.disabled(
    child: ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Flexible(
            child: Text(
              message.senderName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.titleSmall?.copyWith(
                color: context.palette.peerBubbleText,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: WeftSpace.dense),
          Text(
            clockFormat().format(message.timestamp),
            style: context.text.labelSmall?.copyWith(
              color: context.palette.mutedOnBubble(false),
            ),
          ),
        ],
      ),
    ),
  );
}

/// The size of an emoji-only message's glyphs: largest alone, a little smaller
/// for each one beside it, so three still sit on one line in a narrow bubble.
double _emojiOnlySize(BuildContext context, int count) {
  final body = context.text.bodyMedium?.fontSize ?? 14;
  return body *
      switch (count) {
        1 => 3.0,
        2 => 2.5,
        _ => 2.0,
      };
}

/// The "sent automatically" marker.
///
/// A glyph and a tooltip rather than the word, because it sits in the busiest
/// eight pixels of the bubble beside the clock, the tick and possibly "edited"
/// — and because unlike those it appears on a handful of messages in a
/// conversation rather than on every one. The screen reader gets the sentence;
/// the eye gets a small mark it can learn once.
///
/// Drawn for a peer's auto-reply as well as the user's own, which is the honest
/// reading of the flag: another Sennit saying "this was written by a machine" is
/// exactly as worth showing as our own having said it.
class _AutoReplyMarker extends StatelessWidget {
  const _AutoReplyMarker({required this.own});

  final bool own;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: context.l10n.chatAutoReplyTooltip,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        excludeSemantics: true,
        label: context.l10n.chatAutoReplyLabel,
        child: Icon(
          Icons.smart_toy_outlined,
          size: 12,
          color: context.palette.mutedOnBubble(own),
        ),
      ),
    );
  }
}

/// The "edited" marker, and the way into the history behind it.
///
/// A marker with nothing behind it asks the reader to take the sender's word
/// for what a message used to say, which in a conversation that can be
/// screenshotted is exactly the wrong default. The tap target is the whole
/// marker rather than an added icon: the row it sits in is already the busiest
/// eight pixels of the bubble.
class _EditedMarker extends StatelessWidget {
  const _EditedMarker({required this.message, required this.own});

  final WeftMessage message;
  final bool own;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final ink = palette.mutedOnBubble(own);
    final editedAt = message.editedAt;
    final hasHistory = message.editHistory.isNotEmpty;

    return Tooltip(
      message: hasHistory
          ? context.l10n.chatEditedTooltipWithHistory
          : context.l10n.chatEditedTooltip,
      excludeFromSemantics: true,
      // A statement, not a control. It used to open the edit history on tap,
      // which made a 10dp italic run the entire target for the operation
      // (TAP-15) — and a run of text inside a metadata line cannot be grown to
      // 48dp without pushing the bubble apart. The history moved to the
      // message actions sheet, where the other eight operations on a message
      // already are and where the keyboard can reach it.
      //
      // Still its own node rather than a fragment merged into the words above
      // it: "edited at 13:58" qualifies the message, and a reader who meets it
      // inside the paragraph cannot tell it apart from something that was said.
      child: Semantics(
        container: true,
        excludeSemantics: true,
        label: semanticsSentence([
          editedAt == null
              ? context.l10n.chatEditedLabel
              : context.l10n.chatEditedAtLabel(clockFormat().format(editedAt)),
          if (hasHistory) context.l10n.chatEditedVersionsHint,
        ]),
        child: Text(
          editedAt == null
              ? context.l10n.chatEditedShort
              : context.l10n.chatEditedAtShort(clockFormat().format(editedAt)),
          style: context.text.labelSmall?.copyWith(
            fontSize: 10,
            fontStyle: FontStyle.italic,
            color: ink,
          ),
        ),
      ),
    );
  }
}

/// Voice message with a waveform placeholder and, when available, the
/// transcript produced by the user's own STT endpoint.
class _VoiceContent extends ConsumerWidget {
  const _VoiceContent({
    required this.message,
    required this.own,
    this.transcribing = false,
    this.onTranscribe,
    this.transcriptionError,
    this.transcriptionNeedsSetup = false,
    this.onRetranscribe,
  });

  final WeftMessage message;
  final bool own;
  final bool transcribing;
  final VoidCallback? onTranscribe;

  /// Why the last transcription of this message failed, shown with a
  /// retry; null when it did not.
  final String? transcriptionError;

  /// Whether it failed because nothing is set up to transcribe: the line
  /// says so and [onTranscribe] sets it up instead of retrying.
  final bool transcriptionNeedsSetup;
  final VoidCallback? onRetranscribe;

  Future<void> _toggle(BuildContext context, WidgetRef ref) async {
    try {
      await ref.read(voicePlayerProvider.notifier).toggle(message);
    } on Exception catch (e) {
      if (context.mounted) {
        showWeftMessage(context, voicePlaybackFailureText(context.l10n, e));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final onBubble = own ? palette.ownBubbleText : palette.peerBubbleText;
    final bubble = own ? palette.ownBubble : palette.peerBubble;

    final playback = ref.watch(voicePlayerProvider);
    final isCurrent = playback.eventId == message.eventId;
    final playing = isCurrent && playback.playing;
    final loading = isCurrent && playback.loading;
    final progress = isCurrent ? playback.progress : 0.0;

    // While playing, the clock counts up; at rest it states the length.
    final shownDuration = isCurrent && playback.position > Duration.zero
        ? formatMediaDuration(playback.position.inMilliseconds)
        : formatMediaDuration(message.durationMs);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          // Max, not min: a voice note is drawn as a full-width instrument the
          // way every messenger draws one, and the waveform below expands to
          // whatever the bubble has — bars that stopped mid-bubble read as a
          // rendering bug, and were reported as one.
          children: [
            // A real control, not an icon-shaped decoration: this is the
            // play/pause button the whole bubble is drawn around. Its own
            // semantics node, 48dp — the merged description beside it is a
            // label, and a label is not a button.
            Semantics(
              container: true,
              button: true,
              excludeSemantics: true,
              label: loading
                  ? context.l10n.chatVoiceLoading
                  : playing
                  ? context.l10n.chatVoicePause
                  : context.l10n.chatVoicePlay,
              child: SizedBox(
                width: 48,
                height: 48,
                child: loading
                    ? Padding(
                        padding: const EdgeInsets.all(14),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: onBubble,
                        ),
                      )
                    : IconButton(
                        padding: EdgeInsets.zero,
                        tooltip: playing
                            ? context.l10n.commonPause
                            : context.l10n.commonPlay,
                        icon: Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 26,
                          color: onBubble,
                        ),
                        onPressed: () => _toggle(context, ref),
                      ),
              ),
            ),
            const SizedBox(width: WeftSpace.xs),
            // One node for the recording itself: a reader was told the duration
            // and never that this was a voice message at all, because "0:42"
            // beside a row of coloured bars is the entire visual signal.
            // Whether there is a transcript belongs here too — it is the
            // difference between a message this reader can read and one they
            // cannot.
            Expanded(
              child: Semantics(
                container: true,
                excludeSemantics: true,
                label: semanticsSentence([
                  context.l10n.messageKindVoice,
                  formatMediaDuration(message.durationMs),
                  if (playing) context.l10n.attachmentPlaying,
                  if (transcribing)
                    context.l10n.chatVoiceTranscribing
                  else if (message.transcript != null)
                    context.l10n.chatVoiceTranscriptBelow
                  else if (onTranscribe != null)
                    context.l10n.chatVoiceNoTranscript,
                ]),
                child: Row(
                  children: [
                    // Waveform takes the space the bubble actually has rather than a
                    // fixed 22 bars: previously the bubble stretched to full width
                    // while the bars and timestamp stopped around the middle.
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final barCount = (constraints.maxWidth / 5.5)
                              .floor()
                              .clamp(8, 160);
                          final playedBars = (progress * barCount).round();
                          return Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              // Deterministic pseudo-waveform: real amplitude data arrives with
                              // the recorder in M9. During playback the bars fill left
                              // to right — the progress indicator and the waveform are
                              // one drawing.
                              for (var i = 0; i < barCount; i++)
                                Container(
                                  width: 2.5,
                                  height:
                                      6 +
                                      ((message.eventId.hashCode >> (i % 28)) &
                                              0x0F)
                                          .toDouble(),
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    // A waveform bar is a graphic, not text, so 3:1
                                    // rather than 4.5:1 — it can stay fainter than the
                                    // duration beside it and still be seen.
                                    color: i < playedBars
                                        ? onBubble
                                        : WeftContrast.dim(
                                            onBubble,
                                            bubble,
                                            alpha: 0.55,
                                            minRatio: WeftContrast.uiComponent,
                                          ),
                                    borderRadius: WeftRadius.pill,
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: WeftSpace.sm),
                    Text(
                      shownDuration ?? '',
                      style: context.text.labelSmall?.copyWith(
                        color: palette.muted(onBubble, bubble, alpha: 0.75),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // Only on the note in hand: a speed button on every bubble is
            // noise, and the speed carries over to the next note anyway.
            if (isCurrent && !loading)
              _VoiceSpeedButton(
                speed: playback.speed,
                color: onBubble,
                onPressed: () =>
                    ref.read(voicePlayerProvider.notifier).cycleSpeed(),
              ),
          ],
        ),
        AttachmentTranscript(
          message: message,
          own: own,
          transcribing: transcribing,
          onTranscribe: onTranscribe,
          transcriptionError: transcriptionError,
          transcriptionNeedsSetup: transcriptionNeedsSetup,
          onRetranscribe: onRetranscribe,
        ),
      ],
    );
  }
}

/// The 1× / 1.5× / 2× button beside a playing voice note.
class _VoiceSpeedButton extends StatelessWidget {
  const _VoiceSpeedButton({
    required this.speed,
    required this.color,
    required this.onPressed,
  });

  final double speed;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final shown = context.l10n.chatVoiceSpeedValue(speed);
    return Semantics(
      container: true,
      button: true,
      excludeSemantics: true,
      label: context.l10n.chatVoiceSpeedLabel(speed),
      onTap: onPressed,
      child: Tooltip(
        message: context.l10n.chatVoiceSpeedTooltip,
        child: InkWell(
          borderRadius: WeftRadius.pill,
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.sm,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  borderRadius: WeftRadius.pill,
                  border: Border.all(color: color.withValues(alpha: 0.6)),
                ),
                child: Text(
                  shown,
                  style: context.text.labelSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A shared position: a pin, the coordinates, and a tap into the maps app.
///
/// No embedded map tile on purpose — fetching one would send the sender's
/// position to a tile server the user never chose. The maps app the tap opens
/// is the user's own.
class _LocationContent extends StatelessWidget {
  const _LocationContent({required this.message, required this.own});

  final WeftMessage message;
  final bool own;

  /// `geo:52.5,13.4;u=10` → (52.5, 13.4), or null when unparseable.
  (double, double)? get _coordinates {
    final raw = message.geoUri;
    if (raw == null) return null;
    final match = RegExp(
      r'^geo:(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)',
    ).firstMatch(raw.trim());
    if (match == null) return null;
    return (double.parse(match.group(1)!), double.parse(match.group(2)!));
  }

  Future<void> _open(BuildContext context) async {
    final coordinates = _coordinates;
    if (coordinates == null) return;
    final (lat, lng) = coordinates;
    // The geo: scheme reaches whatever maps app the platform has; the https
    // fallback covers a desktop with none registered.
    final geo = Uri.parse('geo:$lat,$lng?q=$lat,$lng');
    final web = Uri.parse('https://www.openstreetmap.org/?mlat=$lat&mlon=$lng');
    final opened = await launchUrl(
      geo,
      mode: LaunchMode.externalApplication,
    ).onError((_, _) => false);
    if (!opened) {
      await launchUrl(web, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final onBubble = own ? palette.ownBubbleText : palette.peerBubbleText;
    final coordinates = _coordinates;
    final label = coordinates == null
        ? context.l10n.messageKindLocation
        : '${coordinates.$1.toStringAsFixed(5)}, '
              '${coordinates.$2.toStringAsFixed(5)}';

    return WeftFocusable(
      button: coordinates != null,
      onTap: coordinates == null ? null : () => _open(context),
      label: semanticsSentence([
        context.l10n.chatSharedLocation,
        label,
        context.l10n.chatOpensInMaps,
      ]),
      borderRadius: WeftRadius.allSm,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_on_rounded, size: 28, color: onBubble),
          const SizedBox(width: WeftSpace.sm),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                context.l10n.messageKindLocation,
                style: context.text.bodyMedium?.copyWith(
                  color: onBubble,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                coordinates == null
                    ? message.body
                    : context.l10n.chatLocationOpenInMaps(label),
                style: context.text.labelSmall?.copyWith(
                  color: palette.mutedOnBubble(own),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A proposed calendar entry, with the negotiation the sender asked for.
///
/// The receiving side can accept — which also saves it to their device
/// calendar, because that is what accepting *means* — decline, or propose
/// another time. The sender watches the answers arrive, adopts a proposed time
/// with one tap (an edit, so the saved events move along), or calls it off.
class _CalendarInviteContent extends StatelessWidget {
  const _CalendarInviteContent({
    required this.message,
    required this.own,
    this.onRespond,
    this.onAddToCalendar,
    this.onOpenInApp,
    this.onEditTime,
    this.onCancel,
    this.saved = false,
  });

  final WeftMessage message;
  final bool own;
  final void Function(CalendarReply reply, DateTime? proposedStart)? onRespond;

  /// Sender only: calls the proposal off, sent as an edit.
  final VoidCallback? onCancel;

  /// Whether it was saved to the device calendar, which then follows it.
  final bool saved;

  /// Puts the sender's own proposal into the device calendar: they want it
  /// there too. Gone from the card once [saved].
  final VoidCallback? onAddToCalendar;

  /// Hands the event to a calendar app the user picks: for one that keeps
  /// its own calendar and never reads the device's. On every live card,
  /// [saved] or not.
  final void Function(Rect? origin)? onOpenInApp;

  /// Sender only: moves the proposal, sent as an edit.
  final VoidCallback? onEditTime;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final onBubble = own ? palette.ownBubbleText : palette.peerBubbleText;
    final invite = message.calendarInvite!;
    final when = DateFormat.yMMMEd().addClock().format(invite.start);
    // A cancelled invitation keeps its card, struck through, and loses its
    // verbs: there is nothing left to answer or move.
    final live = !invite.cancelled;
    final ownActions =
        (onAddToCalendar != null && !saved) ||
        onOpenInApp != null ||
        onEditTime != null ||
        onCancel != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          container: true,
          excludeSemantics: true,
          label: semanticsSentence([
            context.l10n.chatCalendarInvitation,
            invite.title,
            when,
            if (!live) context.l10n.chatInviteCancelled,
            if (live && saved) context.l10n.chatInviteInCalendar,
          ]),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.event_rounded, size: 26, color: onBubble),
              const SizedBox(width: WeftSpace.sm),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      invite.title,
                      style: context.text.bodyMedium?.copyWith(
                        color: onBubble,
                        fontWeight: FontWeight.w700,
                        decoration: live ? null : TextDecoration.lineThrough,
                      ),
                    ),
                    Text(
                      when,
                      style: context.text.labelSmall?.copyWith(
                        color: palette.mutedOnBubble(own),
                        decoration: live ? null : TextDecoration.lineThrough,
                      ),
                    ),
                    if (!live || saved)
                      Text(
                        live
                            ? context.l10n.chatInviteInCalendar
                            : context.l10n.chatInviteCancelled,
                        style: context.text.labelSmall?.copyWith(
                          color: onBubble,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // The answers, one line each — who, what, and any new time proposed.
        for (final response in invite.responses)
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.xs),
            child: Text(switch (response.reply) {
              CalendarReply.accepted => context.l10n.chatInviteAccepted(
                response.senderName,
              ),
              CalendarReply.declined => context.l10n.chatInviteDeclined(
                response.senderName,
              ),
              CalendarReply.reschedule => context.l10n.chatInviteReschedule(
                response.senderName,
                response.proposedStart == null
                    ? context.l10n.chatInviteAnotherTime
                    : DateFormat.MMMEd().addClock().format(
                        response.proposedStart!,
                      ),
              ),
            }, style: context.text.labelSmall?.copyWith(color: onBubble)),
          ),
        // One compact row: words for the main step, icons for the rest, so the
        // card stays small in every language and at every text size.
        if (live &&
            (own ? ownActions : onRespond != null || onOpenInApp != null))
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.xs),
            child: Wrap(
              spacing: WeftSpace.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (own && onAddToCalendar != null && !saved)
                  FilledButton.tonalIcon(
                    onPressed: onAddToCalendar,
                    // The bubble's colours turned round: the theme's tonal
                    // ones look switched off on it.
                    style: FilledButton.styleFrom(
                      backgroundColor: onBubble,
                      foregroundColor: palette.ownBubble,
                    ),
                    icon: const Icon(Icons.event_available_rounded, size: 16),
                    label: Text(context.l10n.chatInviteAddToCalendar),
                  ),
                if (!own && onRespond != null) ...[
                  FilledButton.tonal(
                    onPressed: () => onRespond!(CalendarReply.accepted, null),
                    child: Text(context.l10n.commonAccept),
                  ),
                  OutlinedButton(
                    onPressed: () => onRespond!(CalendarReply.declined, null),
                    child: Text(context.l10n.commonDecline),
                  ),
                ],
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onOpenInApp != null)
                      Builder(
                        builder: (context) => _InviteIconButton(
                          icon: Icons.open_in_new_rounded,
                          label: context.l10n.eventSheetOpenApp,
                          color: onBubble,
                          onPressed: () => onOpenInApp!(_originOf(context)),
                        ),
                      ),
                    if (!own && onRespond != null)
                      _InviteIconButton(
                        icon: Icons.more_time_rounded,
                        label: context.l10n.chatInviteNewTime,
                        color: onBubble,
                        onPressed: () async {
                          final when = await pickFutureDateTime(
                            context,
                            from: DateTime.now(),
                          );
                          if (when != null) {
                            onRespond!(CalendarReply.reschedule, when);
                          }
                        },
                      ),
                    if (own && onEditTime != null)
                      _InviteIconButton(
                        icon: Icons.edit_calendar_rounded,
                        label: context.l10n.chatInviteChangeTime,
                        color: onBubble,
                        onPressed: onEditTime!,
                      ),
                    if (own && onCancel != null)
                      _InviteIconButton(
                        icon: Icons.event_busy_rounded,
                        label: context.l10n.chatInviteCancel,
                        color: onBubble,
                        onPressed: onCancel!,
                      ),
                  ],
                ),
              ],
            ),
          ),
        // The sender's shortcut: someone proposed a time, make it the plan.
        if (live && onRespond != null && own)
          for (final response in invite.responses)
            if (response.reply == CalendarReply.reschedule &&
                response.proposedStart != null)
              Padding(
                padding: const EdgeInsets.only(top: WeftSpace.sm),
                child: OutlinedButton.icon(
                  onPressed: () => onRespond!(
                    CalendarReply.accepted,
                    response.proposedStart,
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: onBubble,
                    side: BorderSide(color: onBubble.withValues(alpha: 0.55)),
                  ),
                  icon: const Icon(Icons.update_rounded, size: 16),
                  label: Text(
                    context.l10n.chatInviteUseTime(
                      DateFormat.MMMEd().addClock().format(
                        response.proposedStart!,
                      ),
                    ),
                  ),
                ),
              ),
      ],
    );
  }
}

/// Where [context]'s widget is on the screen: an iPad points its share sheet
/// there and refuses to open one without it.
Rect? _originOf(BuildContext context) {
  final box = context.findRenderObject();
  return box is RenderBox && box.hasSize
      ? box.localToGlobal(Offset.zero) & box.size
      : null;
}

/// One of the event card's smaller steps, drawn in the bubble's own ink.
///
/// Explicit ink because the theme's button colours are picked for the
/// surface, and on the sender's filled bubble they vanish into it.
class _InviteIconButton extends StatelessWidget {
  const _InviteIconButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onPressed,
  });

  final IconData icon;

  /// The tooltip, which screen readers read as the button's name.
  final String label;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: label,
    onPressed: onPressed,
    iconSize: 20,
    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    color: color,
    icon: Icon(icon),
  );
}

/// An encrypted message this device has no key for, in the user's words.
///
/// The SDK's own sentence ("The sender has not sent us the session key.") was
/// shown here before, in English, as if the other person had written it. The
/// hint says what the user can do about it; when the key comes in — from the
/// backup once this device is verified, or from another of their devices — the
/// bubble turns into the message on its own.
class _UndecryptableContent extends StatelessWidget {
  const _UndecryptableContent({required this.own});

  final bool own;

  @override
  Widget build(BuildContext context) {
    final muted = context.palette.mutedOnBubble(own);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_clock_outlined, size: 16, color: muted),
            const SizedBox(width: WeftSpace.xs),
            Flexible(
              child: Text(
                context.l10n.chatMessageUndecryptable,
                style: context.text.bodyMedium?.copyWith(
                  fontStyle: FontStyle.italic,
                  color: muted,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          context.l10n.chatMessageUndecryptableHint,
          style: context.text.bodySmall?.copyWith(color: muted),
        ),
      ],
    );
  }
}
