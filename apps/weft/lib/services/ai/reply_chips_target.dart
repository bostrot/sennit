import 'package:weft_domain/weft_domain.dart';

/// The message the composer's reply chips answer, or null when there is none.
///
/// [newestFirst] is the conversation, newest message first. The chips answer
/// the newest thing someone else said, and only while the user has not
/// answered it: any message of the user's after it — a voice note, a sticker,
/// a photo, a file, words or not — is their answer, and the chips go.
/// [answerable] says whether a message has something for the model to read
/// (words, or a picture it can see); one from the other side without any is
/// stepped over to the one they sent before it.
///
/// Not messages, and stepped over: a bridge narrating its connection, the
/// network narrating the chat, a membership line, a deleted message.
/// [answered] is the inbox's word on the chat as a whole — whose message came
/// last there, the user's own bridge handles counted as the user — so a
/// timeline that cannot tell yet does not offer chips the inbox already
/// knows are answered.
String? replyChipsTarget(
  Iterable<WeftMessage> newestFirst, {
  required bool Function(WeftMessage message) answerable,
  bool answered = false,
}) {
  if (answered) return null;
  for (final m in newestFirst) {
    if (m.isBridgeNotice ||
        m.isNetworkNotice ||
        m.kind == MessageKind.event ||
        m.redacted) {
      continue;
    }
    if (m.isOwn) return null;
    if (answerable(m)) return m.eventId;
  }
  return null;
}
