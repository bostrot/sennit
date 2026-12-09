import 'package:weft_attachments/weft_attachments.dart';

/// Uploads that start while the user is still writing the caption.
///
/// The preview sheet sits between picking a photo and sending it, often for
/// as long as the upload takes. Starting the upload when the sheet opens
/// turns that wait into time the user spent typing: by the time they press
/// Send, the bytes are usually on the homeserver and only the event is left.
///
/// A narrow interface rather than a method on `ChatRepository`, for the reason
/// `AutoReplyTransport` gives: the fakes that implement that interface would
/// each have to grow a method that only a real upload can honour. The Matrix
/// repository implements it; anywhere else the sheet sends the usual way.
abstract interface class AttachmentPreparer {
  /// Starts uploading [sources] to the room [chatId] would send them to now.
  ///
  /// A later `sendAttachment` of the very same [AttachmentSource] object, to
  /// the same room, sends the event for the upload already done instead of
  /// uploading again. One that never comes — the user backed out, or removed
  /// the file — should be [discardPreparedAttachments]: the event is never
  /// sent, so nobody in the chat sees it, though the homeserver keeps the
  /// uploaded copy (encrypted, in an encrypted room).
  void prepareAttachments(String chatId, List<AttachmentSource> sources);

  /// Forgets what [prepareAttachments] started for [sources], cancelling
  /// uploads still running.
  void discardPreparedAttachments(Iterable<AttachmentSource> sources);
}
