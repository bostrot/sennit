import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../../app/chat_pins.dart';
import '../../../app/localisation.dart';
import '../../../app/providers.dart';
import '../../../app/snooze.dart';
import '../../../app/thread_attention.dart';
import '../../../services/status/status_feed.dart';
import '../inbox_layout.dart';

/// The pinned chats, whatever the list below is filtered to. Compared by what
/// they say, so a sync that changes none of them does not redraw the row.
class _Pinned extends Notifier<List<Chat>> {
  @override
  List<Chat> build() {
    final snoozes = ref.watch(snoozeViewProvider);
    final service = ref.watch(chatRepositoryProvider).serviceChatIds;
    return [
      // A ring is not for replies in a thread that is turned off.
      for (final chat in pinnedInOrder(watchAttentionChats(ref) ?? const []))
        if (!chat.archived &&
            !chat.isPendingRequest &&
            !service.contains(chat.id) &&
            !snoozes.isSnoozed(chat.id))
          chat,
    ];
  }

  @override
  bool updateShouldNotify(List<Chat> previous, List<Chat> next) =>
      !Chat.sameContentList(previous, next);
}

final _pinnedProvider = NotifierProvider<_Pinned, List<Chat>>(_Pinned.new);

/// One row under the greeting: the pinned chats, then whoever has a status.
///
/// The shape says where a tap goes. A square is a chat, with a ring while
/// something in it is unread; a circle is a status. Someone with both is once
/// in the row: the square with the status' ring, and the status under a hold.
/// Nothing at all while there is neither.
class CleanFavourites extends ConsumerWidget {
  const CleanFavourites({super.key, required this.parts});

  final InboxParts parts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pins = ref.watch(_pinnedProvider);
    final headers = ref.watch(mediaHeadersProvider);
    final statuses = {
      for (final entry in ref.watch(statusFeedProvider).value ?? const [])
        if (entry.chatId case final String id) id: entry,
    };
    return Padding(
      padding: const EdgeInsets.only(top: WeftSpace.md),
      child: parts.statusAfter(
        [
          for (final chat in pins)
            _Favourite(
              key: ValueKey(chat.id),
              chat: chat,
              headers: headers,
              status: statuses[chat.id],
              onTap: () => parts.open(chat),
              onHold: (at) => switch (statuses[chat.id]) {
                final status? => parts.statusMenu(at, chat, status),
                null => parts.peek(chat),
              },
            ),
        ],
        except: {for (final chat in pins) chat.id},
      ),
    );
  }
}

class _Favourite extends StatelessWidget {
  const _Favourite({
    super.key,
    required this.chat,
    required this.headers,
    required this.status,
    required this.onTap,
    required this.onHold,
  });

  final Chat chat;
  final Map<String, String>? headers;
  final VoidCallback onTap;

  /// What they have posted, if anything.
  final StatusEntry? status;

  /// Given the picture's own context, for a menu to open under.
  final ValueChanged<BuildContext> onHold;

  static const double _avatar = 52;
  static const double _gap = 2.5;
  static const double _ring = 2.5;

  /// A new status in the colours of its networks, as the round rings have it;
  /// then what is unread; then a status already seen.
  Gradient? _edge(BuildContext context, bool unread) {
    LinearGradient plain(Color color) => LinearGradient(colors: [color, color]);
    final posted = status;
    if (posted != null && !posted.allSeen) {
      return SweepGradient(
        colors: [
          for (final network in posted.networks)
            context.palette.networkColor(network),
          context.colors.primary,
          context.palette.networkColor(posted.networks.first),
        ],
      );
    }
    if (unread) {
      return plain(context.todoColors.heroEdgeOn(context.colors.surface));
    }
    return posted == null ? null : plain(context.colors.outline);
  }

  @override
  Widget build(BuildContext context) {
    final unread = chat.unreadCount > 0;
    final words = WeftDesignStringsScope.of(context);
    final corner = Radius.circular(
      _avatar * kWeftSquircleRadius + _gap + _ring,
    );
    return WeftFocusable(
      label: semanticsSentence([
        chat.title,
        if (unread) words.unreadCount(chat.unreadCount),
        if (status case final status?)
          status.allSeen
              ? context.l10n.storyRingSeen
              : context.l10n.statusUpdateCount(status.messages.length),
      ]),
      onTap: onTap,
      // As holding its row does.
      onLongPress: () => onHold(context),
      onLongPressHint: status == null
          ? context.l10n.inboxMenuPeek
          : context.l10n.statusView,
      borderRadius: WeftRadius.allMd,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.xs),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(_ring),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.all(corner),
                gradient: _edge(context, unread),
              ),
              child: Container(
                padding: const EdgeInsets.all(_gap),
                decoration: BoxDecoration(
                  color: context.colors.surface,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(_avatar * kWeftSquircleRadius + _gap),
                  ),
                ),
                child: WeftAvatar(
                  label: chat.title,
                  imageUrl: chat.avatarUrl,
                  imageHeaders: headers,
                  size: _avatar,
                  showNetworkBadge: false,
                ),
              ),
            ),
            const SizedBox(height: WeftSpace.xs),
            SizedBox(
              width: _avatar + 2 * (_gap + _ring),
              child: Text(
                // A person by first name, as their status is; a group whole.
                chat.isGroup ? chat.title : chat.title.split(' ').first,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: context.text.labelSmall?.copyWith(
                  color: unread
                      ? context.colors.onSurface
                      : context.colors.onSurfaceVariant,
                  fontWeight: unread ? FontWeight.w700 : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
