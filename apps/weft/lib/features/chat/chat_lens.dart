import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/chat_topic_providers.dart';
import '../../app/localisation.dart';
import '../../services/now/chat_topics.dart';

/// What of a chat is looked at.
@immutable
sealed class ChatLens {
  const ChatLens();

  /// Every message, which is what a chat opens with.
  static const ChatLens all = _All();

  /// Its photos.
  static const ChatLens photos = _Photos();

  const factory ChatLens.topic(ChatTopic topic) = ChatTopicLens;

  /// What it shows of [messages], in their order.
  List<WeftMessage> of(List<WeftMessage> messages);
}

class _All extends ChatLens {
  const _All();

  @override
  List<WeftMessage> of(List<WeftMessage> messages) => messages;
}

class _Photos extends ChatLens {
  const _Photos();

  static bool shows(WeftMessage message) =>
      message.kind == MessageKind.image && !message.redacted;

  @override
  List<WeftMessage> of(List<WeftMessage> messages) =>
      messages.where(shows).toList();
}

/// What is about one topic.
class ChatTopicLens extends ChatLens {
  const ChatTopicLens(this.topic);

  final ChatTopic topic;

  @override
  List<WeftMessage> of(List<WeftMessage> messages) => topic.of(messages);

  @override
  bool operator ==(Object other) =>
      other is ChatTopicLens && other.topic == topic;

  @override
  int get hashCode => topic.hashCode;
}

/// The lens on one open chat. Not stored: a chat opens with all of it.
///
/// With [ChatLens.all] the list it hands back is the one it was given, so the
/// chat runs as if there were no lens.
class ChatLensView {
  ChatLens _lens = ChatLens.all;
  ChatLens get lens => _lens;

  /// When the newest message was sent that was there as the lens was chosen.
  DateTime? _since;

  /// The messages that were there then, and when the oldest was sent. What is
  /// neither among them nor older is new, whenever it was written: a message
  /// can come late, with the time it was sent. What is older is history.
  Set<String> _known = const {};
  DateTime? _oldest;

  ({List<WeftMessage> from, List<WeftMessage> through})? _cache;
  int _news = 0;

  /// How many messages of others came since that the lens leaves out.
  int get news => _news;

  /// Whether there is a photo to choose.
  bool offersPhotos = false;

  /// How many messages there are in all.
  int count = 0;

  /// Follows the topics of the chat: one that was looked for again has other
  /// words, and one that is gone shows everything.
  void follow(List<ChatTopic> topics) {
    final lens = _lens;
    if (lens is! ChatTopicLens || topics.contains(lens.topic)) return;
    final again = topics.where((t) => t.name == lens.topic.name).firstOrNull;
    _lens = again == null ? ChatLens.all : ChatLens.topic(again);
    _cache = null;
    if (again == null) _news = 0;
  }

  /// Chooses [lens] with [messages], newest first, in the chat.
  void choose(ChatLens lens, List<WeftMessage> messages) {
    _lens = lens;
    _since = messages.firstOrNull?.timestamp;
    _known = {for (final message in messages) message.eventId};
    _oldest = messages.lastOrNull?.timestamp;
    _cache = null;
    _news = 0;
  }

  /// What the list draws of [messages], newest first.
  ///
  /// Goes back to all of it once the user has written something, which they
  /// want to see, or when nothing is left to show.
  List<WeftMessage> through(List<WeftMessage> messages) {
    if (_cache case final cache? when identical(cache.from, messages)) {
      return cache.through;
    }
    count = messages.length;
    offersPhotos = messages.any(_Photos.shows);
    var shown = messages;
    if (_lens != ChatLens.all) {
      final since = _since;
      final wrote = messages
          .takeWhile((m) => since == null || m.timestamp.isAfter(since))
          .any((m) => m.isOwn);
      final through = _lens.of(messages);
      if (through.isEmpty || wrote) {
        _lens = ChatLens.all;
        _news = 0;
      } else {
        final seen = {for (final message in through) message.eventId};
        final oldest = _oldest;
        _news = messages
            .where(
              (m) =>
                  !m.isOwn &&
                  !m.isMembershipChange &&
                  !_known.contains(m.eventId) &&
                  !seen.contains(m.eventId) &&
                  (oldest == null || m.timestamp.isAfter(oldest)),
            )
            .length;
        shown = through;
      }
    }
    _cache = (from: messages, through: shown);
    return shown;
  }
}

/// The chips over the messages. [news] is the count on "All" while a lens
/// leaves new messages out.
class ChatLensRow extends StatelessWidget {
  const ChatLensRow({
    super.key,
    required this.lens,
    required this.news,
    required this.onChoose,
    this.photos = true,
    this.topics = const ChatTopics(),
    this.onFind,
    this.onStop,
  });

  final ChatLens lens;
  final int news;
  final ValueChanged<ChatLens> onChoose;

  /// Whether the chat has a photo.
  final bool photos;
  final ChatTopics topics;

  /// Asks the model for the topics; null where it may not be asked.
  final VoidCallback? onFind;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    Widget chip(ChatLens of, String label, {int count = 0}) {
      final chosen = lens == of;
      // They stand over the messages, so nothing may show through.
      final fill = chosen
          ? palette.ownBubble
          : context.colors.surfaceContainerHigh;
      final ink = chosen
          ? palette.ownBubbleText
          : WeftContrast.ensure(context.colors.onSurface, fill);
      return Builder(
        builder: (context) => ChoiceChip(
          selected: chosen,
          showCheckmark: false,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          shape: StadiumBorder(
            side: MediaQuery.highContrastOf(context)
                ? BorderSide(color: context.colors.onSurface)
                : BorderSide.none,
          ),
          color: WidgetStatePropertyAll(fill),
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                semanticsLabel: count > 0
                    ? semanticsSentence([
                        label,
                        l10n.chatNewMessagesBelow(count),
                      ])
                    : null,
                style: context.text.labelLarge?.copyWith(color: ink),
              ),
              if (count > 0)
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: WeftSpace.sm,
                  ),
                  child: ExcludeSemantics(
                    child: WeftUnreadBadge(
                      count: count,
                      color: palette.unreadDot,
                      ink: palette.onUnreadDot,
                    ),
                  ),
                ),
            ],
          ),
          onSelected: (_) {
            onChoose(of);
            // One at the edge comes in whole.
            Scrollable.ensureVisible(
              context,
              alignment: 0.5,
              duration: context.motion.fast,
            );
          },
        ),
      );
    }

    return SizedBox(
      width: double.infinity,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
        child: Row(
          spacing: WeftSpace.sm,
          children: [
            chip(ChatLens.all, l10n.chatLensAll, count: news),
            if (photos) chip(ChatLens.photos, l10n.chatLensPhotos),
            // Before what it finds, so that nothing under a finger moves.
            if (onFind != null) _find(context),
            for (final topic in topics.topics)
              chip(ChatLens.topic(topic), topic.name),
          ],
        ),
      ),
    );
  }

  /// The chip that asks for topics: with words until there are some, then
  /// only its sign.
  Widget _find(BuildContext context) {
    final l10n = context.l10n;
    final looking = topics.search == ChatTopicSearch.looking;
    final fill = context.colors.surfaceContainerHigh;
    final ink = WeftContrast.ensure(context.colors.onSurface, fill);
    final small = topics.topics.isNotEmpty;
    final what = switch (topics.search) {
      ChatTopicSearch.looking => l10n.chatTopicsLooking,
      ChatTopicSearch.none => l10n.chatTopicsNone,
      ChatTopicSearch.idle => l10n.chatTopicsFind,
    };
    final does = looking
        ? l10n.chatTopicsStop
        : small || topics.search == ChatTopicSearch.none
        ? l10n.chatTopicsAgain
        : l10n.chatTopicsFind;
    final icon = Icon(
      looking ? Icons.close_rounded : Icons.auto_awesome_rounded,
      size: 18,
      color: ink,
    );
    return Semantics(
      liveRegion: true,
      child: ActionChip(
        tooltip: does,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        shape: StadiumBorder(
          side: BorderSide(
            color: MediaQuery.highContrastOf(context)
                ? context.colors.onSurface
                : context.colors.outlineVariant,
          ),
        ),
        color: WidgetStatePropertyAll(fill),
        avatar: small ? null : icon,
        label: small
            ? icon
            : Text(what, style: context.text.labelLarge?.copyWith(color: ink)),
        onPressed: looking ? onStop : onFind,
      ),
    );
  }
}
