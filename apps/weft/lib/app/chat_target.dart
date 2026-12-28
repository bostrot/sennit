import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

/// One button in a [ChatTarget]'s bar.
typedef ChatTargetAction = ({
  IconData icon,
  String tooltip,
  VoidCallback onPressed,
});

/// A conversation that is no chat on a network — the AI companion's — as the
/// conversation screen needs it.
///
/// Everything comes in through this value and leaves through its callbacks.
/// There is no room, no account and no repository in it, so what is said here
/// has no way to a server, to the search index, or into the AI features that
/// read the user's chats. The messages are [WeftMessage]s only because that
/// is what a bubble draws; their ids mean nothing outside the target.
@immutable
class ChatTarget {
  const ChatTarget({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.avatar,
    required this.openHint,
    required this.onOpen,
    this.actions = const [],
    required this.messages,
    this.typing,
    this.notice,
    this.rowBuilder,
    this.belowNewest,
    this.aboveComposer,
    this.insteadOfComposer,
    required this.composerLabel,
    required this.onSend,
    this.canDelete,
    this.onDelete,
    this.deleteBody,
    this.draft = '',
    this.saveDraft,
    this.showNetworks = false,
    this.isGroup = false,
    this.opensLinks = true,
    this.panelsInside = false,
  });

  /// Tells one target from another. Never a room or chat id.
  final String id;

  final String name;

  /// The line under the name. Always shown, also while [typing].
  final String subtitle;

  /// The face at a size.
  final Widget Function(double size) avatar;

  /// What pressing the title does, and doing it; null where it does nothing.
  final String openHint;
  final VoidCallback? onOpen;

  /// Buttons after search, in reading order.
  final List<ChatTargetAction> actions;

  /// What was said, newest first.
  final List<WeftMessage> messages;

  /// What a screen reader hears for the dots; null while nobody writes.
  final String? typing;

  /// Above the oldest message.
  final Widget? notice;

  /// Draws a message as something other than a bubble, across the full width
  /// and with no menu, reply or swipe. Null for a message that is a bubble.
  final Widget? Function(BuildContext context, String messageId)? rowBuilder;

  /// Below the newest message and the dots.
  final Widget? belowNewest;

  /// Between the messages and the composer.
  final Widget? aboveComposer;

  /// In the composer's place, when nothing can be sent. Replies are off too.
  final Widget? insteadOfComposer;

  /// The composer's words while it is empty.
  final String composerLabel;

  final void Function(String text, {String? replyTo}) onSend;

  /// Which messages can be deleted; none when null.
  final bool Function(String messageId)? canDelete;
  final void Function(String messageId)? onDelete;

  /// What deleting does, for the question before it.
  final String? deleteBody;

  /// What was typed and not sent.
  final String draft;
  final ValueChanged<String>? saveDraft;

  /// Whether each message says which network it is from.
  final bool showNetworks;

  /// Whether several people write here: each has their name and face.
  final bool isGroup;

  /// Whether a tap on a link opens it.
  final bool opensLinks;

  /// Whether what opens from here, a menu or the emoji, stays in the navigator
  /// around this page instead of covering the whole window. For a page with a
  /// container of its own, which the window's navigator is outside of.
  final bool panelsInside;
}

/// Draws a [ChatTarget] with the conversation screen's own parts.
typedef ChatTargetViewBuilder = Widget Function(ChatTarget target);

/// How a feature outside the chat feature shows its conversation as a chat.
///
/// A port like `chatOpenerProvider`: the app puts `TargetChatView` behind it
/// (`main.dart`), so the feature does not import the chat feature.
final chatTargetViewProvider = Provider<ChatTargetViewBuilder>(
  (ref) => throw StateError('chatTargetViewProvider has no view'),
);
