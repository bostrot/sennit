import 'package:weft_domain/weft_domain.dart';

import '../../data/mention_content.dart' show markdownFormattedBody;
import '../../services/companion/companion.dart';

/// The companion's conversation as a chat target. Not a Matrix id, so nothing
/// that is handed one by mistake can take it for a room or a person.
const String kCompanionTargetId = 'device:companion';

/// The user's side of it.
const String kCompanionSelfId = 'device:self';

/// The companion's messages as the bubbles of a normal chat draw them.
///
/// Each is converted once and kept while it stays the same: the conversation
/// is handed over whole on every change, and reading the markdown of four
/// hundred messages again for one more dot is work nobody sees.
class CompanionMessageAdapter {
  Map<String, (CompanionMessage, WeftMessage)> _known = {};
  String? _name;
  String? _you;

  /// [conversation], oldest first, as messages newest first.
  List<WeftMessage> adapt(
    List<CompanionMessage> conversation, {
    required String name,
    required String you,
  }) {
    if (name != _name || you != _you) _known = {};
    _name = name;
    _you = you;
    final next = <String, (CompanionMessage, WeftMessage)>{};
    for (final message in conversation) {
      final known = _known[message.id];
      next[message.id] = known != null && known.$1 == message
          ? known
          : (message, _message(message, message.fromCompanion ? name : you));
    }
    _known = next;
    return [for (final (_, message) in next.values.toList().reversed) message];
  }

  static WeftMessage _message(CompanionMessage message, String sender) =>
      WeftMessage(
        eventId: message.id,
        roomId: kCompanionTargetId,
        network: ChatNetwork.unknown,
        senderId: message.fromCompanion ? kCompanionTargetId : kCompanionSelfId,
        senderName: sender,
        timestamp: message.at.toLocal(),
        kind: MessageKind.text,
        isOwn: !message.fromCompanion,
        body: message.text,
        formattedBody: markdownFormattedBody(message.text),
        replyToEventId: message.replyTo,
      );
}
