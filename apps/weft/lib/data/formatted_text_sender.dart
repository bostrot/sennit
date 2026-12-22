import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

/// The send that carries a message's formatting as it is, for forwarding.
///
/// A narrow interface for the reason `LinkPreviewSender` gives: the fakes that
/// `implements ChatRepository` should not each have to grow a method they
/// would ignore. The share sheet asks `repository is FormattedTextSender` and
/// falls back to the plain send when it is not — demo mode.
abstract interface class FormattedTextSender {
  /// Sends [text] into [chatId] on [via] with its `formatted_body` and
  /// `m.mentions`, so bold, links, spoilers, pills and custom emoji survive
  /// and each bridge converts them for its network. An SMS leg, or a network
  /// whose length limit would split the message, gets the plain words.
  Future<void> sendFormatted(
    String chatId,
    FormattedText text, {
    ChatNetwork? via,
  });
}
