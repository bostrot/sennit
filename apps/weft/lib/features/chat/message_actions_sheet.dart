import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../services/messenger_link/messenger_opener.dart';

import 'attachment_bubble.dart';
import 'emoji_picker_sheet.dart';
import 'missing_media.dart';

/// What a long-press on a bubble can lead to.
enum MessageAction {
  reply,

  /// A key was chosen from the quick row; see [MessageActionChoice.emoji].
  react,

  /// The picker, rather than one of the six quick keys.
  moreReactions,

  edit,
  copy,

  /// Copy *part* of the message: opens the text in a selectable view.
  selectText,

  /// Translate the message with the user's own AI model.
  translate,

  /// Put the message's matrix.to link on the clipboard; Matrix rooms only.
  copyLink,
  forward,

  /// Save the message to the saved list, or take it off when it is on it.
  toggleSaved,
  delete,

  /// Take the message out of this account's view only; see
  /// `hiddenMessagesProvider`.
  hideForMe,
  transcribe,
  retranscribe,

  /// Schedule a local notification pointing back at this message.
  remind,

  /// Flag the conversation unread again, counting from this message.
  markUnreadFrom,

  /// Re-attempt a send that failed.
  retrySend,

  /// Drop a failed local echo — it never reached the room.
  discardSend,

  /// Fire the message at the user's Home Assistant as a `weft_message` event.
  sendToHomeAssistant,

  /// Change the time of a calendar proposal already sent. Everyone else sees
  /// it as an edit.
  editInvite,

  /// The versions of a message that has been edited.
  ///
  /// Here rather than only on the "edited" marker under the bubble. That marker
  /// is a 10dp italic run inside a metadata line — TAP-15, the smallest target
  /// in the app by a distance — and a line of running text cannot be grown to
  /// 48dp without pushing the bubble apart. So the affordance moved to where
  /// every other operation on a message already lives, which also makes it the
  /// first one reachable from a keyboard.
  editHistory,

  /// A photo, video or PDF in a desktop window of its own, beside the chat.
  openInWindow,

  /// Open the message in the messenger it came from.
  openInMessenger,

  /// Put a received sticker into the user's own pack.
  saveSticker,

  /// The packs the sticker's chat shares, to add one.
  addStickerPack,
}

/// The sheet's answer: what to do, and for [MessageAction.react], with what.
@immutable
class MessageActionChoice {
  const MessageActionChoice(this.action, {this.emoji});

  final MessageAction action;

  /// The reaction key, set only for [MessageAction.react].
  final String? emoji;

  @override
  String toString() =>
      'MessageActionChoice($action${emoji == null ? '' : ', $emoji'})';
}

/// Whether the quick row can draw [key]. It draws keys as text, and a custom
/// emoji's key is a URI; `quickReactionsWith` already leaves those out, and
/// this keeps a caller that builds its own list from putting one back.
bool _drawable(String key) => !isImageReactionKey(key);

/// Whether [message] has words of its own to copy, select or translate.
///
/// Not the same as a non-empty body. A photo's or a file's body is usually its
/// filename, and "Copy text" on a photo that copied `IMG_4021.jpg` was a
/// control that did the wrong thing. A body that is nothing but an `mxc://`
/// URI is an address, not words. An attachment has words when it has a caption, the same rule the
/// bubble uses to decide whether to print one; a sticker's body is a
/// description for screen readers, never text the sender wrote.
@visibleForTesting
bool hasWords(WeftMessage message) {
  if (message.kind == MessageKind.sticker) return false;
  if (rendersAsAttachment(message)) return attachmentCaption(message) != null;
  final body = message.body.trim();
  return body.isNotEmpty && !body.startsWith('mxc://');
}

/// The actions available on one message.
///
/// Composed from what the message *is* rather than from a fixed list: only the
/// sender can edit or delete, only a message with words can be copied, and the
/// voice actions are the ones this bubble already carried — `onTranscribe` and
/// `onRetranscribe` have been on the bubble since the transcription phase and
/// moving the rest of the actions into a sheet must not quietly lose them.
///
/// Edit and delete are offered only for [WeftMessage.isOwn]. The homeserver
/// will happily accept a replacement of someone else's event and every
/// well-behaved client will then ignore it, so an "edit" the reader could reach
/// on a peer's message would be a control that does nothing.
///
/// [only] names the actions a conversation has at all, for one that lives on
/// no network: nothing outside it is shown, and a delete in it applies to
/// both sides' messages, since every one of them is the user's own copy.
Future<MessageActionChoice?> showMessageActionsSheet(
  BuildContext context, {
  required WeftMessage message,
  bool canTranscribe = false,
  bool hasTranscript = false,
  bool homeAssistant = false,
  List<String> quickReactions = kQuickReactions,
  bool canTranslate = false,
  SendFailure? sendFailure,
  bool isSaved = false,
  bool canOpenInWindow = false,
  bool stickers = false,
  bool stickerPacksOffered = false,
  bool canReply = true,
  bool canCopyLink = false,
  MessengerRoute? messenger,
  Set<MessageAction>? only,
  bool useRootNavigator = true,
}) {
  final l10n = context.l10n;
  return showWeftMenu<MessageActionChoice>(
    context,
    sheet: true,
    useRootNavigator: useRootNavigator,
    // The sheet says which message it acts on. Every line in it — Reply, Edit,
    // Delete — is a verb with no object, and the bubble it came from is behind
    // a modal barrier the reader cannot navigate back to.
    semanticsLabel: semanticsSentence([
      message.isOwn
          ? l10n.messageActionsSemanticsOwn
          : l10n.messageActionsSemantics(message.senderName),
      message.redacted
          ? l10n.chatMessageDeleted
          : l10n.withSpoilerWord(replyPreviewText(message)),
    ]),
    header: !message.redacted && (only?.contains(MessageAction.react) ?? true)
        ? (context, choose) =>
              _QuickReactions(keys: quickReactions, onChoose: choose)
        : null,
    groups: _messageGroups(
      context,
      message: message,
      canTranscribe: canTranscribe,
      hasTranscript: hasTranscript,
      homeAssistant: homeAssistant,
      canTranslate: canTranslate,
      sendFailure: sendFailure,
      isSaved: isSaved,
      canOpenInWindow: canOpenInWindow,
      stickers: stickers,
      stickerPacksOffered: stickerPacksOffered,
      canReply: canReply,
      canCopyLink: canCopyLink,
      messenger: messenger,
      only: only,
    ),
  );
}

/// What can be done to [message]: answer it, take its words, keep it, and
/// last what takes it away. One list for the sheet and the pointer's menu.
List<WeftMenuGroup<MessageActionChoice>> _messageGroups(
  BuildContext context, {
  required WeftMessage message,
  required bool canTranscribe,
  required bool hasTranscript,
  required bool homeAssistant,
  required bool canTranslate,
  required SendFailure? sendFailure,
  required bool isSaved,
  required bool canOpenInWindow,
  required bool stickers,
  required bool stickerPacksOffered,
  required bool canReply,
  required bool canCopyLink,
  required MessengerRoute? messenger,
  required Set<MessageAction>? only,
}) {
  final l10n = context.l10n;
  bool offers(MessageAction action) => only?.contains(action) ?? true;
  // A redacted message has nothing left to react to, quote, edit or copy, but
  // "delete" still has to be reachable for a local tidy-up.
  final live = !message.redacted;
  final own = message.isOwn;
  final sticker = stickers && message.kind == MessageKind.sticker;

  WeftMenuEntry<MessageActionChoice> item(
    MessageAction action,
    IconData icon,
    String label, {
    String? detail,
    bool destructive = false,
  }) => WeftMenuEntry(
    value: MessageActionChoice(action),
    icon: icon,
    label: label,
    detail: detail,
    destructive: destructive,
  );

  return [
    if (live) ...[
      if (own && message.deliveryState == DeliveryState.failed)
        [
          item(
            MessageAction.retrySend,
            Icons.refresh_rounded,
            l10n.messageActionRetrySend,
            detail: sendFailure == null
                ? null
                : l10n.sendFailureReason(sendFailure),
          ),
          item(
            MessageAction.discardSend,
            Icons.close_rounded,
            l10n.messageActionDiscardSend,
            destructive: true,
          ),
        ],
      [
        if (canReply && offers(MessageAction.reply))
          item(
            MessageAction.reply,
            Icons.reply_rounded,
            l10n.messageActionReply,
          ),
        if (own &&
            message.kind == MessageKind.text &&
            offers(MessageAction.edit))
          item(MessageAction.edit, Icons.edit_outlined, l10n.messageActionEdit),
        if (own && message.calendarInvite != null)
          item(
            MessageAction.editInvite,
            Icons.edit_calendar_rounded,
            l10n.messageActionEditInvite,
          ),
        if (offers(MessageAction.forward))
          item(
            MessageAction.forward,
            Icons.forward_rounded,
            l10n.messageActionForward,
          ),
      ],
      [
        if (hasWords(message)) ...[
          item(MessageAction.copy, Icons.copy_rounded, l10n.messageActionCopy),
          item(
            MessageAction.selectText,
            Icons.text_fields_rounded,
            l10n.messageActionSelectText,
          ),
          if (canTranslate)
            item(
              MessageAction.translate,
              Icons.g_translate_rounded,
              l10n.messageActionTranslate,
            ),
        ],
        if (canCopyLink)
          item(
            MessageAction.copyLink,
            Icons.link_rounded,
            l10n.messageActionCopyLink,
          ),
        if (messenger != null)
          item(
            MessageAction.openInMessenger,
            Icons.open_in_new_rounded,
            l10n.attachmentOpenIn(messenger.network.label),
            detail: messengerReachNote(l10n, messenger, message.timestamp),
          ),
        if (canOpenInWindow)
          item(
            MessageAction.openInWindow,
            Icons.open_in_new_rounded,
            l10n.mediaOpenInWindow,
          ),
        if (canTranscribe && !hasTranscript)
          item(
            MessageAction.transcribe,
            Icons.graphic_eq_rounded,
            l10n.attachmentTranscribe,
          ),
        if (canTranscribe && hasTranscript)
          item(
            MessageAction.retranscribe,
            Icons.translate_rounded,
            l10n.messageActionRetranscribe,
          ),
      ],
      [
        if (offers(MessageAction.toggleSaved))
          item(
            MessageAction.toggleSaved,
            isSaved
                ? Icons.bookmark_remove_outlined
                : Icons.bookmark_add_outlined,
            isSaved ? l10n.messageActionUnsave : l10n.messageActionSave,
          ),
        if (offers(MessageAction.remind))
          item(
            MessageAction.remind,
            Icons.alarm_add_rounded,
            l10n.messageActionRemind,
          ),
        if (!own && offers(MessageAction.markUnreadFrom))
          item(
            MessageAction.markUnreadFrom,
            Icons.mark_chat_unread_outlined,
            l10n.messageActionMarkUnreadFrom,
          ),
        if (homeAssistant)
          item(
            MessageAction.sendToHomeAssistant,
            Icons.home_outlined,
            l10n.messageActionSendToHomeAssistant,
          ),
        if (sticker) ...[
          item(
            MessageAction.saveSticker,
            Icons.sticky_note_2_outlined,
            l10n.messageActionSaveSticker,
          ),
          if (stickerPacksOffered)
            item(
              MessageAction.addStickerPack,
              Icons.library_add_outlined,
              l10n.messageActionAddStickerPack,
            ),
        ],
        if (message.editHistory.isNotEmpty)
          item(
            MessageAction.editHistory,
            Icons.history_rounded,
            l10n.editHistoryTitle,
          ),
      ],
    ],
    [
      if (offers(MessageAction.hideForMe))
        item(
          MessageAction.hideForMe,
          Icons.visibility_off_outlined,
          l10n.messageActionHideForMe,
        ),
      if (only?.contains(MessageAction.delete) ?? own)
        item(
          MessageAction.delete,
          Icons.delete_outline_rounded,
          l10n.commonDelete,
          destructive: true,
        ),
    ],
  ];
}

/// The reactions a tap away, over the sheet's entries.
class _QuickReactions extends StatelessWidget {
  const _QuickReactions({required this.keys, required this.onChoose});

  final List<String> keys;
  final ValueChanged<MessageActionChoice> onChoose;

  @override
  Widget build(BuildContext context) {
    // Six emoji scale with the text and are too wide for a phone at 2.0×, so
    // they wrap: a `Row` clipped its last child, the way to all the others.
    // Full width, as `spaceBetween` has nothing to spread in a wrap that
    // shrinks to its children.
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: WeftSpace.xs,
        children: [
          // A bare emoji is a character to a screen reader, with no hint that
          // tapping it sends a reaction.
          for (final key in keys.where(_drawable))
            Semantics(
              button: true,
              label: context.l10n.messageActionReactWith(key),
              excludeSemantics: true,
              onTap: () => onChoose(
                MessageActionChoice(MessageAction.react, emoji: key),
              ),
              child: WeftTapTarget(
                child: InkWell(
                  onTap: () => onChoose(
                    MessageActionChoice(MessageAction.react, emoji: key),
                  ),
                  borderRadius: WeftRadius.pill,
                  child: Padding(
                    padding: const EdgeInsets.all(WeftSpace.sm),
                    child: Text(key, style: const TextStyle(fontSize: 24)),
                  ),
                ),
              ),
            ),
          IconButton(
            tooltip: context.l10n.messageActionMoreReactions,
            icon: const Icon(Icons.add_reaction_outlined),
            onPressed: () => onChoose(
              const MessageActionChoice(MessageAction.moreReactions),
            ),
          ),
        ],
      ),
    );
  }
}

/// The same decisions as the sheet, shaped for a pointer: a context menu at
/// the cursor. Desktop's right-click and the hover cluster's "more" both
/// land here; the sheet stays for touch and for keyboard activation, where
/// there is no cursor position worth anchoring to.
Future<MessageActionChoice?> showDesktopMessageMenu(
  BuildContext context, {
  required Offset position,
  required WeftMessage message,
  bool canTranscribe = false,
  bool hasTranscript = false,
  bool homeAssistant = false,
  List<String> quickReactions = kQuickReactions,
  bool canTranslate = false,
  bool isSaved = false,
  bool canOpenInWindow = false,
  bool stickers = false,
  bool stickerPacksOffered = false,
  bool canReply = true,
  bool canCopyLink = false,
  MessengerRoute? messenger,
  Set<MessageAction>? only,
}) {
  final reacts =
      !message.redacted && (only?.contains(MessageAction.react) ?? true);
  return showWeftMenu<MessageActionChoice>(
    context,
    at: position,
    header: reacts
        ? (context, choose) => Wrap(
            children: [
              for (final key in quickReactions.where(_drawable))
                InkWell(
                  borderRadius: WeftRadius.pill,
                  onTap: () => choose(
                    MessageActionChoice(MessageAction.react, emoji: key),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(WeftSpace.xs),
                    child: Text(key, style: const TextStyle(fontSize: 20)),
                  ),
                ),
            ],
          )
        : null,
    groups: _messageGroups(
      context,
      message: message,
      canTranscribe: canTranscribe,
      hasTranscript: hasTranscript,
      homeAssistant: homeAssistant,
      canTranslate: canTranslate,
      sendFailure: null,
      isSaved: isSaved,
      canOpenInWindow: canOpenInWindow,
      stickers: stickers,
      stickerPacksOffered: stickerPacksOffered,
      canReply: canReply,
      canCopyLink: canCopyLink,
      messenger: messenger,
      only: only,
    ),
  );
}

/// Confirms a redaction.
///
/// A dialog rather than an undo toast: a redaction is sent to the homeserver
/// and reaches every other client in the room, so there is nothing to undo once
/// it has gone.
///
/// [body] says what the delete does where that is not "for everyone".
Future<bool> confirmRedaction(BuildContext context, {String? body}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.messageActionDeleteTitle),
      content: Text(body ?? context.l10n.messageActionDeleteBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.l10n.commonCancel),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.error,
          ),
          child: Text(context.l10n.commonDelete),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}
