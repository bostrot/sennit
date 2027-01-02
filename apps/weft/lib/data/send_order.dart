import 'package:weft_domain/weft_domain.dart';

/// Told that a message is written down: it goes out from there, also from the
/// next client. [rest] is what still has to be, under [restId]; empty at the
/// end.
typedef SendTaken = void Function({required String rest, String? restId});

/// Sends what another client began to send and could not finish.
///
/// A narrow interface rather than a method on `ChatRepository`, for the reason
/// `AttachmentPreparer` gives.
abstract interface class SendOrder {
  /// Sends [body] behind the message sent as [after].
  ///
  /// [id] is what [body] was begun under: should it have been written down
  /// after all, it is not sent a second time. [onTaken] only comes with one.
  Future<void> sendNext(
    String chatId,
    String body, {
    String? id,
    String? after,
    SendTaken? onTaken,
    ChatNetwork? via,
  });

  /// Whether the message begun as [id] in [chatId] was written down, wherever
  /// it is by now. Null when that chat is not here to be asked.
  Future<bool?> knowsSend(String chatId, String id);
}
