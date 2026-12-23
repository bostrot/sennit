import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

import '../../app/localisation.dart';
import '../../app/shortcuts.dart';
import 'composer_formatting.dart';
import 'chat_timeline.dart';
import 'emoji_autocomplete.dart';
import 'mention_autocomplete.dart';
import 'reply_chip.dart';
import 'send_network_chip.dart';
import 'sms_composer_bar.dart';

/// Whether the composer is writing a new message, answering one, or rewriting
/// one.
enum ComposerMode { reply, edit }

/// What the composer is pointed at.
///
/// One nullable value rather than two flags and a message, so "replying" and
/// "editing" cannot both be true — a composer in both states at once would have
/// to choose a send path at the moment the user pressed the button, which is
/// the worst possible time to be guessing.
@immutable
class ComposerContext {
  const ComposerContext.reply(this.message) : mode = ComposerMode.reply;
  const ComposerContext.edit(this.message) : mode = ComposerMode.edit;

  final ComposerMode mode;
  final WeftMessage message;
}

/// The composer, including the send-network chip.
///
/// In a merged chat the chip is the answer to "which app does this actually go
/// out on?" — always visible, never a hidden default.
class ChatComposer extends StatelessWidget {
  const ChatComposer({
    super.key,
    this.chat,
    required this.controller,
    required this.focusNode,
    required this.onSend,
    this.onAttach,
    required this.onPaste,
    this.onPickNetwork,
    this.label,
    required this.sendOnEnter,
    this.sendWithReturn = false,
    this.onOpenPicker,
    this.composing,
    this.onCancelContext,
    this.onRecordVoice,
    this.inThread = false,
    this.aiButton,
    this.onEditLast,
  });

  /// Rewrites the reader's newest message — ↑ in an empty field. Null when
  /// they have none to rewrite, which leaves ↑ to the field.
  final VoidCallback? onEditLast;

  /// The AI reply button, beside Send; null where it is switched off. On a
  /// phone it sits inside the field instead, where the emoji button was.
  final Widget? aiButton;

  /// Whether the message being written goes into an open thread rather than
  /// into the room. Only changes the field's words, and that is the whole of
  /// what it needs to change: everything else about sending a message into a
  /// thread is the same, and the one thing the user cannot see from the
  /// composer alone is *where it will land*.
  final bool inThread;

  /// Switches the row into voice recording. Null hides the microphone —
  /// editing a message into a voice note is not a thing.
  final VoidCallback? onRecordVoice;

  /// The conversation sent into, for its networks and mentions. Null for one
  /// that is no chat on a network, like the AI companion's.
  final Chat? chat;

  /// The field's words when nothing is being answered or rewritten, in place
  /// of the ones that name the network.
  final String? label;
  final TextEditingController controller;

  /// Owned by the chat, so `FocusComposerIntent` can reach it from the inbox.
  final FocusNode focusNode;

  /// The message being answered or rewritten, or null for an ordinary send.
  ///
  /// Named `composing` rather than `context`, which is what it is: a widget
  /// field called `context` shadows the `BuildContext` every design-token
  /// extension hangs off, and `context.palette` would stop compiling for a
  /// reason nobody reading the call site could see.
  final ComposerContext? composing;

  /// Dismisses [context]. Required whenever one is set: a mode the user cannot
  /// leave is a trap, and the back gesture belongs to the route.
  final VoidCallback? onCancelContext;

  final VoidCallback onSend;

  /// Opens the attach menu; handed the button's context to anchor it to.
  ///
  /// [emojiAndStickers] when the menu should offer the emoji and stickers
  /// panel too: on a phone the AI button takes that button's place.
  ///
  /// Null leaves the button out: nothing can be attached here.
  final void Function(BuildContext anchor, bool emojiAndStickers)? onAttach;

  /// Opens the emoji and stickers panel; handed the button's context too.
  final ValueChanged<BuildContext>? onOpenPicker;

  /// ⌘V / Ctrl+V, which may be an image rather than text.
  final VoidCallback onPaste;

  /// Whether Return sends. Off, it breaks the line and ⌘/Ctrl+Return sends.
  final bool sendOnEnter;

  /// Whether the on-screen keyboard's Return sends. Off, it breaks the line
  /// and the Send button sends. See [composerSoftReturn].
  final bool sendWithReturn;

  final ValueChanged<ChatNetwork>? onPickNetwork;

  /// What the next send will do, in one phrase.
  ///
  /// The accessible name, so the mode survives the first keystroke. It names
  /// the network too; the visible hint does not (see [_fieldHint]).
  String _fieldLabel(AppL10n l10n, ChatNetwork? sendNetwork) =>
      switch (composing?.mode) {
        ComposerMode.edit => l10n.chatComposerEdit,
        ComposerMode.reply => l10n.messageActionReply,
        // The thread wins over the network. Inside a thread the network is not
        // in question — a thread lives in exactly one room — and *which
        // conversation this lands in* is.
        null when inThread => l10n.threadComposerMessage,
        null when label != null => label!,
        null =>
          sendNetwork == null
              ? l10n.chatComposerMessage
              : l10n.chatComposerMessageVia(sendNetwork.label),
      };

  bool get _merged => chat?.isMerged ?? false;

  /// The quoted message's network, when the open reply goes out on another
  /// leg and so without its quote; null when the quote rides along.
  ChatNetwork? _quoteStaysOn(ChatNetwork? sendNetwork) {
    final context = composing;
    if (context == null || context.mode != ComposerMode.reply) return null;
    if (inThread || !_merged || sendNetwork == null) return null;
    final quoted = context.message.network;
    return quoted == sendNetwork ? null : quoted;
  }

  /// [_fieldLabel] without the network: the chip beside the field already
  /// shows it, and "Message via …" wrapped to two lines on a narrow phone.
  String _fieldHint(AppL10n l10n) => _fieldLabel(l10n, null);

  @override
  Widget build(BuildContext context) {
    final chat = this.chat;
    final sendNetwork = chat?.sendNetwork;
    final editing = composing?.mode == ComposerMode.edit;
    final mac = context.isMac;
    final softReturn = composerSoftReturn(sendWithReturn: sendWithReturn);

    return Container(
      padding: mac
          ? const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.sm,
              WeftSpace.sm,
              WeftSpace.md,
              WeftSpace.sm,
            )
          : const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.md,
              WeftSpace.sm,
              WeftSpace.md,
              WeftSpace.md,
            ),
      decoration: BoxDecoration(
        color: context.colors.surface,
        // `border`, not `divider`: this bounds the composer rather than
        // separating two blocks of text, and a low-vision user relies on it to
        // find where the message goes.
        // A hairline, not a rule: this separates two regions of one screen,
        // and the heavier border token drew a hard line across the bottom of
        // every conversation.
        border: Border(top: BorderSide(color: context.palette.divider)),
      ),
      child: SafeArea(
        top: false,
        child: ChatReadingColumn(
          // Lined up with the thread rather than spanning the pane: a composer
          // that starts where the bubbles stop looks like a bar bolted on.
          enabled: mac,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (composing != null)
                _ComposerContextBar(
                  composing: composing!,
                  onCancel: onCancelContext,
                  quoteStaysOn: _quoteStaysOn(sendNetwork),
                ),
              // Rebuilt per keystroke rather than with the whole view: the
              // segment count is a live number, and the encryption warning has to
              // be on screen before the first character is typed, not after.
              if (sendNetwork == ChatNetwork.sms)
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (context, value, _) =>
                      SmsComposerBar(body: value.text),
                ),
              LayoutBuilder(
                builder: (context, constraints) {
                  // A phone gives the field its width back. Five 48dp
                  // controls beside it left a 360dp screen 120dp of field,
                  // and the hint wrapped letter by letter. There the network
                  // shrinks to its glyph inside the field, the AI button takes
                  // the emoji button's place in it, and emoji and stickers
                  // move into the attach menu.
                  final compact =
                      !mac && constraints.maxWidth < _compactComposerWidth;
                  final aiInField = compact && aiButton != null;
                  return Row(
                    // At the field's foot, on every surface: the field grows to
                    // five lines, and the buttons belong where the caret is when
                    // the message is done. On a Mac each control sits in a lane as
                    // tall as the field's first line (see [_macLane]), so a
                    // one-line field still has them all on one line.
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (!compact &&
                          chat != null &&
                          chat.isMerged &&
                          sendNetwork != null) ...[
                        _macLane(
                          mac,
                          SendNetworkChip(
                            chat: chat,
                            current: sendNetwork,
                            onPick: (network) => onPickNetwork?.call(network),
                          ),
                        ),
                        const SizedBox(width: WeftSpace.sm),
                      ],
                      // In a `Builder` for its context: on a Mac the attach menu
                      // is a popover, and it points at this button rather than
                      // dropping from the top of the window, a screen's height
                      // away from where the pointer is.
                      if (onAttach case final attach?)
                        _macLane(
                          mac,
                          Builder(
                            builder: (button) => IconButton(
                              icon: const Icon(Icons.add_rounded),
                              iconSize: mac ? 17 : null,
                              visualDensity: mac ? VisualDensity.compact : null,
                              // Wider than the round send button on purpose. Squeezed to
                              // 24 with no padding it stopped reading as a control at all
                              // — a stray plus sign between the network chip and the
                              // field, with nothing to hover.
                              constraints: mac
                                  ? const BoxConstraints.tightFor(
                                      width: 28,
                                      height: 28,
                                    )
                                  : null,
                              padding: mac ? EdgeInsets.zero : null,
                              tooltip: context.l10n.attachSheetTitle,
                              // An edit replaces one event's text. There is no such thing
                              // as editing a message into a photo, so the picker is closed
                              // rather than left to fail somewhere further down.
                              onPressed: editing
                                  ? null
                                  : () => attach(button, aiInField),
                            ),
                          ),
                        ),
                      Expanded(
                        // The hint is the *only* place the composer's mode is stated
                        // in words, and a hint disappears the moment a character is
                        // typed — so a reader who started replying and then typed had
                        // no way left to find out that the next send is a reply. The
                        // label says it whether the field is empty or not.
                        child: WeftLabelledField(
                          label: _fieldLabel(context.l10n, sendNetwork),
                          // Around the field, so the key is resolved from the focused
                          // node outward and marked handled before the platform's
                          // text input ever sees it. That is what makes Shift+Enter
                          // able to mean something other than Enter: with
                          // `TextInputAction.send` alone the embedder called
                          // `performAction` for both, so a five-line composer had no
                          // reachable line two.
                          child: SoftKeyboardShownBuilder(
                            builder: (context, softKeyboardShown) {
                              final returnSends = composerReturnSends(
                                sendOnEnter: sendOnEnter,
                                sendWithReturn: sendWithReturn,
                                softKeyboardShown: softKeyboardShown,
                              );
                              return Shortcuts(
                                shortcuts: {
                                  ...kIsWeb
                                      ? browserComposerShortcutsFor(
                                          sendOnEnter: returnSends,
                                        )
                                      : composerShortcutsFor(
                                          sendOnEnter: returnSends,
                                        ),
                                  ...composerFormatShortcuts(),
                                },
                                child: Actions(
                                  actions: <Type, Action<Intent>>{
                                    // Disabled — so ↑ moves the caret as ever —
                                    // unless the field is empty and the composer is
                                    // not already replying or editing.
                                    EditLastMessageIntent:
                                        WeftGuardedAction<
                                          EditLastMessageIntent
                                        >(
                                          onInvoke: () => onEditLast?.call(),
                                          enabled: () =>
                                              onEditLast != null &&
                                              composing == null &&
                                              controller.text.isEmpty,
                                        ),
                                    SendComposerIntent:
                                        CallbackAction<SendComposerIntent>(
                                          onInvoke: (_) {
                                            onSend();
                                            return null;
                                          },
                                        ),
                                    InsertComposerNewlineIntent:
                                        CallbackAction<
                                          InsertComposerNewlineIntent
                                        >(
                                          onInvoke: (_) {
                                            insertComposerNewline(controller);
                                            return null;
                                          },
                                        ),
                                    PasteIntoComposerIntent:
                                        CallbackAction<PasteIntoComposerIntent>(
                                          onInvoke: (_) {
                                            onPaste();
                                            return null;
                                          },
                                        ),
                                    FormatComposerIntent:
                                        CallbackAction<FormatComposerIntent>(
                                          onInvoke: (intent) {
                                            controller.value =
                                                applyComposerFormat(
                                                  controller.value,
                                                  intent.format,
                                                );
                                            return null;
                                          },
                                        ),
                                  },
                                  // Rebuilt per keystroke for one reason: the field's
                                  // base direction follows what is being typed, the same
                                  // way a sent message's follows what was typed. Someone
                                  // answering a Hebrew message in an English UI gets a
                                  // caret that starts on the right and punctuation that
                                  // lands where they meant it, without having to change
                                  // the app's language to write one sentence. The SMS bar
                                  // above listens to the same controller for the same
                                  // reason.
                                  child: EmojiShortcodeAutocomplete(
                                    controller: controller,
                                    focusNode: focusNode,
                                    // A hardware keyboard's feature: on a phone the
                                    // soft keyboard has emoji of its own, and the list
                                    // would sit on top of it.
                                    enabled: context.hasPointer,
                                    child: MentionAutocomplete(
                                      controller: controller,
                                      focusNode: focusNode,
                                      // An `@room` only pings anyone where the
                                      // room's power levels let the user send one.
                                      enabled:
                                          chat != null &&
                                          chat.isGroup &&
                                          chat.canMentionEveryone,
                                      child: ValueListenableBuilder<TextEditingValue>(
                                        valueListenable: controller,
                                        builder: (context, value, _) => _RtlCaretKeys(
                                          text: value.text,
                                          child: TextField(
                                            controller: controller,
                                            focusNode: focusNode,
                                            inputFormatters: const [
                                              TabMovesFocusFormatter(),
                                            ],
                                            minLines: 1,
                                            maxLines: 5,
                                            textDirection: textDirectionOf(
                                              value.text,
                                            ),
                                            // Centred in the taller Mac line rather than
                                            // stuck to its top, where a multi-line field
                                            // puts the caret by default.
                                            textAlignVertical: mac
                                                ? TextAlignVertical.center
                                                : null,
                                            // For a soft keyboard, which sends no key
                                            // events at all: on a phone this is what
                                            // puts a send glyph on the return key and
                                            // fires `onSend` — or, with "Send with
                                            // Return" off, a plain Return that breaks
                                            // the line.
                                            textInputAction: softReturn,
                                            onSubmitted: (_) => onSend(),
                                            // The selection toolbar on a phone
                                            // and the right-click menu on a
                                            // desktop, with the formats added.
                                            // A tear-off, never a lambda: this
                                            // field is rebuilt per selection
                                            // change, and a new builder makes
                                            // EditableText drop its handles.
                                            contextMenuBuilder:
                                                composerContextMenu,
                                            decoration: InputDecoration(
                                              hintText: _fieldHint(
                                                context.l10n,
                                              ),
                                              // One line, whatever the text size: a
                                              // hint that wraps pushes the field up.
                                              hintMaxLines: 1,
                                              isDense: true,
                                              prefixIcon:
                                                  compact &&
                                                      chat != null &&
                                                      chat.isMerged &&
                                                      sendNetwork != null
                                                  ? SendNetworkChip(
                                                      chat: chat,
                                                      current: sendNetwork,
                                                      onPick: (network) =>
                                                          onPickNetwork?.call(
                                                            network,
                                                          ),
                                                      compact: true,
                                                    )
                                                  : null,
                                              // Inside the field, where every messenger
                                              // keeps it: the row beside it is full.
                                              suffixIcon: aiInField
                                                  ? aiButton
                                                  : onOpenPicker == null
                                                  ? null
                                                  : Builder(
                                                      builder: (button) => IconButton(
                                                        icon: const Icon(
                                                          Icons
                                                              .emoji_emotions_outlined,
                                                        ),
                                                        iconSize: mac
                                                            ? 17
                                                            : null,
                                                        visualDensity: mac
                                                            ? VisualDensity
                                                                  .compact
                                                            : null,
                                                        // As small as the attach button
                                                        // on a Mac, so the field stays
                                                        // one line tall.
                                                        constraints: mac
                                                            ? const BoxConstraints.tightFor(
                                                                width: 28,
                                                                height: 28,
                                                              )
                                                            : null,
                                                        padding: mac
                                                            ? EdgeInsets.zero
                                                            : null,
                                                        tooltip: context
                                                            .l10n
                                                            .composerPickerTooltip,
                                                        onPressed: () =>
                                                            onOpenPicker!(
                                                              button,
                                                            ),
                                                      ),
                                                    ),
                                              suffixIconConstraints: mac
                                                  ? const BoxConstraints.tightFor(
                                                      width: 32,
                                                      height: 28,
                                                    )
                                                  : null,
                                              // The Mac theme's 6-point padding is a form
                                              // field's, and left the one place a message
                                              // is written 23 points tall — a search box,
                                              // not a composer. One line is
                                              // [_macComposerLine] tall, like Messages.
                                              contentPadding: mac
                                                  ? const EdgeInsets.symmetric(
                                                      horizontal: WeftSpace.md,
                                                      vertical: WeftSpace.sm,
                                                    )
                                                  : null,
                                              constraints: mac
                                                  ? const BoxConstraints(
                                                      minHeight:
                                                          _macComposerLine,
                                                    )
                                                  : null,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      if (aiButton != null && !aiInField)
                        _macLane(mac, aiButton!),
                      const SizedBox(width: WeftSpace.sm),
                      // WhatsApp's swap: an empty field sends nothing, so its button
                      // is the microphone; the first typed character turns it into
                      // send. Listening to the controller keeps the swap in step
                      // with typing without rebuilding the whole composer.
                      _macLane(
                        mac,
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: controller,
                          builder: (context, value, _) {
                            final showMic =
                                !editing &&
                                onRecordVoice != null &&
                                value.text.trim().isEmpty;
                            if (showMic) {
                              return IconButton.filled(
                                onPressed: onRecordVoice,
                                iconSize: mac ? 13 : 18,
                                visualDensity: mac
                                    ? VisualDensity.compact
                                    : null,
                                constraints: mac ? _macButton : null,
                                padding: mac ? EdgeInsets.zero : null,
                                icon: const Icon(Icons.mic_rounded),
                                tooltip: context.l10n.chatRecordVoice,
                              );
                            }
                            // A press on Send sends, however long it is held.
                            // Holding it used to open the scheduler's date picker,
                            // and half a second is not a deliberate act: a slow
                            // press, a thumb that lingered, a click on a busy
                            // machine all landed in a calendar with the message
                            // unsent. Scheduling is "Send later" in the attach
                            // menu, where it has a name.
                            return Tooltip(
                              message: editing
                                  ? context.l10n.chatSaveEdit
                                  : context.l10n.commonSend,
                              // Hover shows it; a hold does not. A `Tooltip` claims
                              // long presses by default and would win the press
                              // from the button under it — the label would appear
                              // and nothing would be sent.
                              triggerMode: TooltipTriggerMode.manual,
                              child: IconButton.filled(
                                onPressed: onSend,
                                iconSize: mac ? 13 : 18,
                                visualDensity: mac
                                    ? VisualDensity.compact
                                    : null,
                                constraints: mac ? _macButton : null,
                                padding: mac ? EdgeInsets.zero : null,
                                icon: Icon(
                                  editing
                                      ? Icons.check_rounded
                                      : Icons.send_rounded,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The bar above the input saying what the next send will do.
///
/// It states the mode in words as well as with an icon. "Replying to Anna" and
/// "Editing your message" produce very different events, and a composer that
/// only differed by a small glyph would let a reply be sent as a replacement of
/// something the user last touched ten minutes ago.
class _ComposerContextBar extends StatelessWidget {
  const _ComposerContextBar({
    required this.composing,
    this.onCancel,
    this.quoteStaysOn,
  });

  final ComposerContext composing;
  final VoidCallback? onCancel;

  /// Set when the reply goes out on another network than the message it
  /// answers. The quote cannot cross networks, so it is left behind, and the
  /// bar says so before Send rather than the other person finding out.
  final ChatNetwork? quoteStaysOn;

  @override
  Widget build(BuildContext context) {
    final editing = composing.mode == ComposerMode.edit;
    final message = composing.message;
    final preview = ReplyPreview(
      eventId: message.eventId,
      roomId: message.roomId,
      senderId: message.senderId,
      senderName: editing
          ? context.l10n.chatEditingYourMessage
          : message.senderName,
      kind: message.kind,
      network: message.network,
      body: replyPreviewText(message),
      redacted: message.redacted,
      isOwn: !editing && message.isOwn,
    );

    // A live region, because this bar *appearing* is the whole event: it is put
    // there by a long-press three bubbles up the thread, and a reader who was
    // reading the timeline gets no other sign that the composer has changed
    // what it does.
    final staysOn = editing ? null : quoteStaysOn;
    final row = Row(
      children: [
        ExcludeSemantics(
          child: Icon(
            editing ? Icons.edit_outlined : Icons.reply_rounded,
            size: 16,
            color: context.colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: WeftSpace.sm),
        Expanded(child: ReplyChip(preview: preview, own: false, compact: true)),
        IconButton(
          tooltip: editing
              ? context.l10n.chatCancelEdit
              : context.l10n.chatCancelReply,
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: onCancel,
        ),
      ],
    );

    return Semantics(
      liveRegion: true,
      container: true,
      label: editing
          ? context.l10n.chatEditingYourMessage
          : message.isOwn
          ? context.l10n.replyChipToYou
          : context.l10n.chatReplyingTo(message.senderName),
      child: Padding(
        padding: const EdgeInsets.only(bottom: WeftSpace.xs),
        child: staysOn == null
            ? row
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  row,
                  Text(
                    context.l10n.chatReplyQuoteStaysOn(staysOn.label),
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// The composer's round buttons at the system's size.
///
/// `IconButton` sizes itself from a 48dp tap target, which is a thumb. Nothing
/// on this surface is pressed with a thumb, and a 34pt circle beside a 24pt
/// field is the composer's loudest remaining phone tell.
/// Below this a composer is a phone's, and keeps only the attach and send
/// buttons beside its field.
const double _compactComposerWidth = 600;

/// How tall the Mac composer's field is on one line, and so the lane each
/// control beside it is centred in.
const double _macComposerLine = 36;

/// [child] centred in a lane as tall as the composer's first line, on a Mac.
///
/// The row is aligned to its foot, which is right once the field has grown
/// and wrong for a 24-point button next to a 36-point field: it sat on the
/// field's bottom edge. Centred in the lane it lines up with the text, and
/// still stays at the foot as the field grows.
Widget _macLane(bool mac, Widget child) => mac
    ? SizedBox(
        height: _macComposerLine,
        child: Center(child: child),
      )
    : child;

const BoxConstraints _macButton = BoxConstraints.tightFor(
  width: 24,
  height: 24,
);

/// Mirrors Left and Right while [text] runs right to left — see
/// [rtlCaretShortcuts]. Nothing is bound for left-to-right text, so the
/// framework's own keys apply unchanged.
class _RtlCaretKeys extends StatelessWidget {
  const _RtlCaretKeys({required this.text, required this.child});

  final String text;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final direction = textDirectionOf(text) ?? Directionality.of(context);
    // The same [Shortcuts] either way, only its map changes: returning the
    // bare child for left-to-right text changed the tree's shape at the first
    // right-to-left letter, and the field below was built anew — its
    // selection, handles and input connection with it.
    return Shortcuts(
      shortcuts: direction == TextDirection.rtl
          ? rtlCaretShortcuts(Theme.of(context).platform)
          : const <ShortcutActivator, Intent>{},
      child: child,
    );
  }
}
