import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';

/// The content key that marks a message as a command for the room's bridge
/// rather than words for the person on the other side.
///
/// Sennit sends one to carry a mute to the network: the bridge reads the
/// command, the contact never sees it. The key tells every Sennit device to
/// leave it out of the conversation, the inbox preview and the activity order.
const String kBridgeCommandKey = 'com.bostrot.sennit.bridge_command';

/// Networks whose bridge can mute and unmute a chat on the network itself
/// through its `mute` command.
///
/// Only bridges whose network client implements muting are listed. Sending the
/// command to one that does not makes its bot answer in the chat that it
/// cannot, which is noise in the user's conversation.
const Set<ChatNetwork> kMuteRelayNetworks = {
  ChatNetwork.telegram,
  ChatNetwork.whatsapp,
  ChatNetwork.gmessages,
  ChatNetwork.twitter,
  ChatNetwork.linkedin,
};

/// The message that asks a bridge to mute or unmute its chat on the network.
///
/// [prefix] is the bridge's own command prefix, read from its provisioning
/// API. It is never guessed: a wrong prefix would turn the command into an
/// ordinary message and send it to the contact.
Map<String, Object?> bridgeMuteCommand(String prefix, {required bool muted}) =>
    {
      'msgtype': sdk.MessageTypes.Notice,
      'body': '$prefix ${muted ? 'mute' : 'unmute'}',
      kBridgeCommandKey: true,
    };

/// Whether [content] is a command Sennit sent to a bridge.
bool isBridgeCommand(Map<String, Object?> content) =>
    content[kBridgeCommandKey] == true;

/// Whether a push rule's [actions] silence its room: nothing left once
/// "dont_notify" and "coalesce" are set aside.
bool pushActionsSilence(Iterable<Object?> actions) =>
    actions.every((a) => a == 'dont_notify' || a == 'coalesce');

/// Mutes or unmutes [room] in the account's push rules.
///
/// A mute is written the way every client writes it, as an override rule.
/// Unmuting lifts the room rule too: a bridge mirrors a mute made on the
/// network as a room rule, and lifting only the override left a chat muted on
/// Telegram still muted after "Unmute".
Future<void> setRoomPushMuted(sdk.Room room, {required bool muted}) async {
  if (muted) {
    await room.setPushRuleState(sdk.PushRuleState.dontNotify);
    return;
  }
  final client = room.client;
  final rules = client.globalPushRules;
  bool silences(List<sdk.PushRule>? list) =>
      list?.any(
        (rule) => rule.ruleId == room.id && pushActionsSilence(rule.actions),
      ) ??
      false;
  if (silences(rules?.override)) {
    await client.deletePushRule(sdk.PushRuleKind.override, room.id);
  }
  if (silences(rules?.room)) {
    await client.deletePushRule(sdk.PushRuleKind.room, room.id);
  }
}
