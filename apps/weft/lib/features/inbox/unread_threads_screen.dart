import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/thread_attention.dart';
import '../chat/chat_view.dart';
import '../chat/thread_indicator.dart' show replyPreviewOf;

/// The row that leads into the unread threads screen, or nothing when every
/// thread has been read.
///
/// A row in the inbox list, beside the requests row, for the same reason that
/// one is: a reply in a thread is a message the room's own timeline does not
/// show, and in a busy group it is exactly the one nobody scrolls back for. It
/// sits above the conversations and is gone the moment the last thread is
/// read.
class UnreadThreadsEntry extends ConsumerWidget {
  const UnreadThreadsEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final threads = ref.watch(unreadThreadsProvider);
    if (threads.isEmpty) return const SizedBox.shrink();

    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.xs,
      ),
      child: WeftFocusable(
        button: true,
        label: semanticsSentence([
          l10n.unreadThreadsTitle,
          l10n.unreadThreadsWaiting(threads.length),
        ]),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const UnreadThreadsScreen()),
        ),
        borderRadius: WeftRadius.allMd,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.md,
            vertical: WeftSpace.sm,
          ),
          decoration: BoxDecoration(
            color: context.colors.surfaceContainerHigh,
            borderRadius: WeftRadius.allMd,
          ),
          child: Row(
            children: [
              Icon(
                Icons.forum_outlined,
                size: 20,
                color: context.colors.primary,
              ),
              const SizedBox(width: WeftSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.unreadThreadsTitle,
                      style: context.text.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      l10n.unreadThreadsWaiting(threads.length),
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: context.colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Every thread with replies the user has not read, across every
/// conversation, newest activity first.
///
/// A tap opens the thread itself rather than the conversation around it —
/// the reply is what the user came for — and reading it there takes the row
/// away. The list follows sync as it goes: a reply arriving moves its thread
/// to the top, and a thread read on another device leaves.
class UnreadThreadsScreen extends ConsumerWidget {
  const UnreadThreadsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final threads = ref.watch(unreadThreadsProvider);
    final chats = {
      for (final chat in ref.watch(chatsProvider).value ?? const <Chat>[])
        chat.id: chat,
    };
    return Scaffold(
      appBar: AppBar(title: Text(l10n.unreadThreadsTitle)),
      body: threads.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(WeftSpace.xl),
                child: Text(
                  l10n.unreadThreadsEmpty,
                  textAlign: TextAlign.center,
                  style: context.text.bodyLarge?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: WeftSpace.xs),
              itemCount: threads.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final thread = threads[index];
                return UnreadThreadTile(
                  key: ValueKey('${thread.roomId}|${thread.rootEventId}'),
                  thread: thread,
                  chat: chats[thread.chatId],
                  onOpen: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ChatView(
                        chatId: thread.chatId,
                        threadRootId: thread.rootEventId,
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

/// One unread thread: the conversation, what the thread is about, who said
/// what last, and how many replies are new.
class UnreadThreadTile extends ConsumerWidget {
  const UnreadThreadTile({
    super.key,
    required this.thread,
    required this.onOpen,
    this.chat,
  });

  final UnreadThread thread;

  /// The conversation, for its picture. The row still reads without it.
  final Chat? chat;

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    // The bridge's name for a topic, else the root's own words, else the
    // plain word for a thread — never a blank line.
    final title =
        thread.summary.title ??
        switch (thread.root) {
          final root? => threadTitleFromRoot(root),
          null => null,
        } ??
        l10n.threadTitle;
    final latest = thread.latestReply;
    final preview = latest == null
        ? null
        : l10n.threadLatestReply(latest.senderName, replyPreviewOf(latest));
    final muted = context.colors.onSurfaceVariant;

    return WeftFocusable(
      button: true,
      onTap: onOpen,
      label: semanticsSentence([
        thread.chatTitle,
        title,
        l10n.threadUnreadCount(thread.unreadCount),
        preview,
      ]),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.lg,
          vertical: WeftSpace.sm,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            WeftAvatar(
              label: thread.chatTitle,
              imageUrl: chat?.avatarUrl,
              imageHeaders: ref.watch(mediaHeadersProvider),
              networks: chat?.networks ?? const [],
              bridge: chat?.soleBridge,
              size: 40,
              semanticsLabel: '',
            ),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    thread.chatTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.bodySmall?.copyWith(color: muted),
                  ),
                  Row(
                    children: [
                      Icon(
                        Icons.forum_outlined,
                        size: 14,
                        color: context.colors.primary,
                      ),
                      const SizedBox(width: WeftSpace.xs),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.text.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (preview != null)
                    Text(
                      preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodySmall?.copyWith(color: muted),
                    ),
                ],
              ),
            ),
            const SizedBox(width: WeftSpace.sm),
            WeftUnreadBadge(
              count: thread.unreadCount,
              color: context.colors.primary,
              ink: context.colors.onPrimary,
            ),
          ],
        ),
      ),
    );
  }
}
