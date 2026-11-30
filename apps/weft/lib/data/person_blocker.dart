import 'package:weft_domain/weft_domain.dart';

/// Blocking people, and the list of who is blocked.
///
/// A narrow interface rather than more methods on `ChatRepository`, for the
/// reason `AutoReplyTransport` gives: only an account with an ignore list can
/// block anyone, and every fake of the wider interface would otherwise have to
/// pretend to. `MatrixChatRepository` implements it, Sennit Web forwards it to
/// the phone, and the demo keeps a list in memory; where nothing implements
/// it, the Block actions are not offered.
abstract interface class PersonBlocker {
  /// Who blocking [chatId] would block — every account of the person behind
  /// it — or null when it is not a conversation with one person: a group, an
  /// SMS thread, a bridge's own bot.
  Future<BlockTarget?> blockTarget(String chatId);

  /// Blocks everyone in [target], then does what [options] asked: blocks on
  /// the networks that can, reports, leaves.
  ///
  /// The block itself — the ignore list — is the one step that must happen;
  /// it throws when that fails. The rest is reported in the outcome, so a
  /// bridge that refuses does not undo a block that worked.
  Future<BlockOutcome> block(BlockTarget target, BlockOptions options);

  /// Takes [userId] off the block list, and undoes a block on the network
  /// when one was made. Returns false when the network block could not be
  /// undone from here — the conversation was left — so the screen can say to
  /// unblock them there.
  Future<bool> unblock(String userId);

  /// The block list, now and as it changes.
  Stream<List<BlockedPerson>> watchBlocked();

  /// The block list as last known, for the chat view to fold a blocked
  /// sender's messages without waiting on a stream.
  List<BlockedPerson> get blocked;
}
