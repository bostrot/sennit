import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../../app/localisation.dart';
import '../../../app/providers.dart';
import '../../../app/thread_attention.dart';
import '../inbox_shell.dart';
import 'bold_layout.dart';

/// What a card may be shown for: the chats with something unread and
/// notifications on, by id, without the replies in threads turned off.
class _Cards extends Notifier<Map<String, Chat>> {
  @override
  Map<String, Chat> build() {
    final notifies = watchChatNotifies(ref, clock.now());
    return {
      for (final chat in watchAttentionChats(ref) ?? const <Chat>[])
        if (chat.unreadCount > 0 && notifies(chat)) chat.id: chat,
    };
  }

  @override
  bool updateShouldNotify(Map<String, Chat> previous, Map<String, Chat> next) =>
      !Chat.sameContentList([...previous.values], [...next.values]);
}

final _cardsProvider = NotifierProvider.autoDispose<_Cards, Map<String, Chat>>(
  _Cards.new,
);

/// The unread chats as large cards to swipe through, the newest first.
///
/// The list below keeps every one of them, in its place and with all a row
/// can do: the cards are the short way in, and a chat that has been swiped
/// past, muted or is one of thirty must not depend on them. They stand over
/// the whole inbox only; under a filter the list is what was asked for.
class BoldUnreadCards extends ConsumerWidget {
  const BoldUnreadCards({
    super.key,
    required this.chats,
    required this.open,
    required this.peek,
  });

  /// The conversations as filtered.
  final List<Chat> chats;
  final ValueChanged<Chat> open;
  final ValueChanged<Chat> peek;

  static const double _padding = 14;
  static const double _avatar = 32;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isInboxUnfiltered(ref)) return const SizedBox.shrink();
    final cards = ref.watch(_cardsProvider);
    final unread = [for (final chat in chats) ?cards[chat.id]]
      ..sort(Chat.byActivity);
    if (unread.isEmpty) return const SizedBox.shrink();

    final scaler = MediaQuery.textScalerOf(context);
    final message = _messageStyle(context);
    final small = _footStyle(context);
    double line(TextStyle? style) =>
        scaler.scale(style?.fontSize ?? 14) * (style?.height ?? 1.4);
    // Larger text gets a wider card and more lines, so that it still says a
    // sentence.
    final large = scaler.scale(10) > 13;
    final lines = large ? 4 : 3;
    final height =
        _padding * 2 +
        math.max(_avatar, line(small) + WeftSpace.sm) +
        WeftSpace.md +
        line(message) * lines +
        WeftSpace.sm +
        math.max(18, line(small)) +
        // The edge under high contrast, and what rounding adds.
        6;

    return Padding(
      padding: const EdgeInsets.only(top: WeftSpace.md, bottom: WeftSpace.sm),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = math.min(
            212 * scaler.scale(10) / 10,
            constraints.maxWidth - WeftSpace.lg * 2,
          );
          return SizedBox(
            height: height,
            child: ScrollConfiguration(
              // A mouse can take hold of the row too: nothing else says that
              // it goes on.
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
                itemCount: unread.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (_, i) => SizedBox(
                  key: ValueKey(unread[i].id),
                  width: width,
                  child: _UnreadCard(
                    chat: unread[i],
                    index: i,
                    lines: lines,
                    onTap: () => open(unread[i]),
                    onPeek: () => peek(unread[i]),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  static TextStyle? _messageStyle(BuildContext context) =>
      context.text.titleLarge?.copyWith(
        fontSize: 19,
        height: 1.15,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
      );

  static TextStyle? _footStyle(BuildContext context) =>
      context.text.labelMedium?.copyWith(fontSize: 12, height: 1.35);
}

class _UnreadCard extends ConsumerWidget {
  const _UnreadCard({
    required this.chat,
    required this.index,
    required this.lines,
    required this.onTap,
    required this.onPeek,
  });

  final Chat chat;

  /// Its place in the row, which picks the colour: two neighbours always
  /// differ.
  final int index;
  final int lines;
  final VoidCallback onTap;
  final VoidCallback onPeek;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rewrites the time when the device's 12/24-hour setting changes.
    MediaQuery.alwaysUse24HourFormatOf(context);
    final tone = loudTone(context, index);
    final l10n = context.l10n;
    final words = WeftDesignStringsScope.of(context);
    final now = ref.watch(clockProvider);
    final justNow = l10n.inboxTimeNow;
    // Asked again with every sync, as the rows' are.
    final time = ref.watch(
      chatsProvider.select(
        (_) =>
            formatInboxTime(chat.lastActivityAt, now: now(), justNow: justNow),
      ),
    );
    final last = chat.lastActivity;
    final preview = ChatTile.previewOf(words, last);
    final network = last?.network ?? chat.networks.firstOrNull;
    final message = BoldUnreadCards._messageStyle(
      context,
    )?.copyWith(color: tone.ink);
    final foot = BoldUnreadCards._footStyle(
      context,
    )?.copyWith(color: tone.ink, fontWeight: FontWeight.w500);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      onSecondaryTapUp: context.hasPointer
          ? (details) => unawaited(
              showChatContextMenu(context, ref, chat, details.globalPosition),
            )
          : null,
      child: WeftFocusable(
        label: semanticsSentence([
          chat.title,
          network?.label,
          preview,
          time,
          words.unreadCount(chat.unreadCount),
          if (chat.unreadMention) words.mentioned,
        ]),
        onTap: onTap,
        // Hold to look, as on its row.
        onLongPress: onPeek,
        onLongPressHint: words.selectHint,
        borderRadius: WeftRadius.allXl,
        child: Container(
          padding: const EdgeInsets.all(BoldUnreadCards._padding),
          decoration: BoxDecoration(
            color: tone.card,
            borderRadius: WeftRadius.allXl,
            border: tone.outline.a == 0
                ? null
                : Border.all(color: tone.outline, width: 2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  WeftAvatar(
                    label: chat.title,
                    imageUrl: chat.avatarUrl,
                    imageHeaders: ref.watch(mediaHeadersProvider),
                    size: BoldUnreadCards._avatar,
                    fill: tone.strong,
                    ink: tone.onStrong,
                  ),
                  const SizedBox(width: WeftSpace.sm),
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: WeftSpace.dense,
                          vertical: WeftSpace.xxs,
                        ),
                        decoration: BoxDecoration(
                          color: tone.strong,
                          borderRadius: WeftRadius.pill,
                        ),
                        child: Text(
                          chat.unreadMention
                              // l10n-ignore: the sign of a mention, before translated words.
                              ? '@ ${l10n.inboxHeaderNew(chat.unreadCount)}'
                              : l10n.inboxHeaderNew(chat.unreadCount),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: foot?.copyWith(
                            color: tone.onStrong,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: WeftSpace.md),
              Expanded(
                child: Text(
                  preview,
                  maxLines: lines,
                  overflow: TextOverflow.ellipsis,
                  textDirection: textDirectionOf(preview),
                  style: message,
                ),
              ),
              const SizedBox(height: WeftSpace.sm),
              Row(
                children: [
                  if (network != null) ...[
                    NetworkGlyph(network: network, size: 18),
                    const SizedBox(width: WeftSpace.dense),
                  ],
                  Expanded(
                    child: Text(
                      [chat.title, ?time].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: foot,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
