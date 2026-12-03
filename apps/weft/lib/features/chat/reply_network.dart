import 'package:weft_domain/weft_domain.dart';

// Which leg the composer sends on while a reply is open in a merged chat.
//
// Outside a reply the chat's own [Chat.sendNetwork] decides: the user's pick,
// else the network the person last wrote on. A reply is different, because it
// answers one message and that message lives on one network. Answering an
// earlier WhatsApp message while the last thing they said came in on
// Mattermost has to go out on WhatsApp, and the chip has to say so before
// Send is pressed.

/// The network starting a reply to [target] switches the composer to, or null
/// when there is nothing to switch: a chat with a single leg, or a target on a
/// leg the chat no longer has.
ChatNetwork? replyNetworkFor(Chat chat, WeftMessage target) {
  if (!chat.isMerged) return null;
  final leg = chat.sources.where((s) => s.roomId == target.roomId).firstOrNull;
  return leg?.network;
}

/// [chat] as the composer sees it: on [hold], the leg the open reply sends on,
/// when there is one and the chat still has it.
///
/// A copy rather than a separate value so that everything reading
/// [Chat.sendNetwork] (the chip, the field's label, attachments picked while
/// replying) agrees, and nothing is persisted: cancelling the reply drops the
/// hold and the chat's own choice is back.
Chat composerChat(Chat chat, ChatNetwork? hold) {
  if (hold == null || chat.sourceFor(hold) == null) return chat;
  if (hold == chat.sendNetwork) return chat;
  return chat.copyWith(preferredSendNetwork: hold);
}
