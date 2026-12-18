/// The words a notification body is made of, supplied by the app.
///
/// Same rule as `weft_design`'s [WeftDesignStrings], and here for the same
/// reason: this package renders the text a lock screen shows, it has no ARB
/// files, and pointing it at the app's `AppL10n` would make a library depend on
/// the app. So the words come in as a parameter.
///
/// [WeftNotifyStrings.english] is a real fallback, not a placeholder — a caller
/// that passes nothing gets readable English, which is what the package's own
/// tests want and what a device in an undeclared locale would have got anyway.
///
/// See `docs/architecture/l10n-pipeline.md`, "Packages and their words".
library;

import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

/// Every word `weft_notify` puts in front of a reader.
@immutable
class WeftNotifyStrings {
  const WeftNotifyStrings({
    required this.hiddenPreview,
    required this.messageKind,
    this.reaction = _englishReaction,
    this.reactionHidden = 'Reacted to your message',
    this.reactedTo = _englishReactedTo,
    this.reactedHidden = _englishReactedHidden,
    this.spoiler = '[Spoiler]',
  });

  /// What a notification says instead of the message when previews are off.
  /// The sender and the chat are still shown; this replaces only the words.
  final String hiddenPreview;

  /// What a message *is*, for a body with nothing else to say — "Photo",
  /// "Voice message". No emoji: a notification body is read aloud, and
  /// "camera Photo IMG_4021.jpg" is not an improvement.
  final String Function(MessageKind kind) messageKind;

  /// The body of a notification about somebody reacting to the user's
  /// message: the emoji, then the message it was put on.
  final String Function(String emoji, String message) reaction;

  /// The same with previews off, which hides the emoji too.
  final String reactionHidden;

  /// The body of a reaction notification of its own: who reacted — the
  /// newest, and how many [others] besides — with what, to which of the
  /// user's messages. "Anna and 2 others reacted ❤️ to “See you at eight”".
  final String Function(String name, int others, String emoji, String message)
  reactedTo;

  /// The same with previews off: no emoji and no message, only who.
  final String Function(String name, int others) reactedHidden;

  /// What a notification says in place of a spoiler. A lock screen is the
  /// last place to give one away: the reader has not tapped anything yet.
  final String spoiler;

  static const WeftNotifyStrings english = WeftNotifyStrings(
    hiddenPreview: 'New message',
    messageKind: _englishKind,
  );
}

String _englishReaction(String emoji, String message) =>
    'Reacted $emoji to “$message”';

String _englishReactedTo(
  String name,
  int others,
  String emoji,
  String message,
) => switch (others) {
  0 => '$name reacted $emoji to “$message”',
  1 => '$name and 1 other reacted $emoji to “$message”',
  _ => '$name and $others others reacted $emoji to “$message”',
};

String _englishReactedHidden(String name, int others) => switch (others) {
  0 => '$name reacted to your message',
  1 => '$name and 1 other reacted to your message',
  _ => '$name and $others others reacted to your message',
};

String _englishKind(MessageKind kind) => switch (kind) {
  MessageKind.image => 'Photo',
  MessageKind.video => 'Video',
  MessageKind.voice => 'Voice message',
  MessageKind.audio => 'Audio',
  MessageKind.file => 'File',
  MessageKind.sticker => 'Sticker',
  MessageKind.location => 'Location',
  MessageKind.poll => 'Poll',
  MessageKind.event => 'Event',
  MessageKind.text => 'Message',
};
