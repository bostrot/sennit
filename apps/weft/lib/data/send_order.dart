import 'package:weft_domain/weft_domain.dart';

/// Sends what another client began to send and could not finish.
///
/// A narrow interface rather than a method on `ChatRepository`, for the reason
/// `AttachmentPreparer` gives.
abstract interface class SendOrder {
  /// Sends [body] behind the message sent as [after].
  ///
  /// [id] is what [body] was begun under: should it have been written down
  /// after all, it is not sent a second time.
  Future<void> sendNext(
    String chatId,
    String body, {
    String? id,
    String? after,
    ChatNetwork? via,
  });
}
