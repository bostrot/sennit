import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// The sends that can carry a link preview on the wire.
///
/// A narrow interface for the reason `AutoReplyTransport` gives: only the
/// Matrix repository can put a preview on an event, and the fakes that
/// `implements ChatRepository` should not each have to grow a parameter they
/// would ignore. The composer asks `repository is LinkPreviewSender` and falls
/// back to the plain send when it is not — demo mode, Sennit Web.
///
/// Every method is the [ChatRepository] one of the same name with a
/// [OutgoingLinkPreview] beside it; null sends exactly what the plain method
/// sends. The preview rides the first message piece that carries its link,
/// and an SMS leg carries the words alone.
abstract interface class LinkPreviewSender {
  /// Whether a message sent into [chatId] on [via] lands in an end-to-end
  /// encrypted room — which decides whether the homeserver may be asked about
  /// a link in it at all, and how the preview image travels.
  bool sendsEncrypted(String chatId, {ChatNetwork? via});

  Future<void> send(
    String chatId,
    String body, {
    ChatNetwork? via,
    OutgoingLinkPreview? linkPreview,
  });

  Future<void> sendReply(
    String chatId,
    String body, {
    required String replyToEventId,
    ChatNetwork? via,
    OutgoingLinkPreview? linkPreview,
  });

  Future<void> sendThreadReply(
    String chatId,
    String body, {
    required String threadRootId,
    String? replyToEventId,
    String? threadLatestEventId,
    OutgoingLinkPreview? linkPreview,
  });

  Future<void> editMessage(
    String chatId,
    String eventId,
    String newBody, {
    OutgoingLinkPreview? linkPreview,
  });
}
