import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../data/chat_repository.dart';
import '../../data/people_directory.dart';
import '../chat/chat_view.dart';
import 'contact_profile.dart';

/// A group's members, fetched when its info opens and kept while it is open.
final chatMembersProvider = FutureProvider.autoDispose
    .family<List<ChatMember>, String>((ref, chatId) {
      final repository = ref.watch(chatRepositoryProvider);
      // Asked again when a merge or a new name changes who is in the list.
      ref.watch(chatsProvider.select((_) => repository.peopleRevisionOrZero));
      return repository.membersOf(chatId);
    });

/// How many members the info screen shows before "See all".
const int _inlineMembers = 5;

/// The "Members (n)" part of a group's info: the first few people, and the
/// way to everyone else.
///
/// Nothing at all for a group whose members cannot be listed — an SMS group,
/// or a phone on an older Sennit behind Sennit Web — rather than a heading
/// over an empty list.
class GroupMembersSection extends ConsumerWidget {
  const GroupMembersSection({super.key, required this.chat});

  final Chat chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final members = ref.watch(chatMembersProvider(chat.id));
    final known = chat.participantCount;
    return members.when(
      loading: () => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (known != null) _Header(l10n.groupMembersTitle(known + 1)),
          ListTile(
            leading: const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            title: Text(l10n.groupMembersLoading),
          ),
        ],
      ),
      error: (_, _) => ListTile(
        leading: const Icon(Icons.group_outlined),
        title: Text(l10n.groupMembersFailed),
        trailing: TextButton(
          onPressed: () => ref.invalidate(chatMembersProvider(chat.id)),
          child: Text(l10n.commonRetry),
        ),
      ),
      data: (members) {
        if (members.isEmpty) return const SizedBox.shrink();
        return Column(
          key: const ValueKey('group-members'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(l10n.groupMembersTitle(ChatMember.countOf(members))),
            for (final member in members.take(_inlineMembers))
              GroupMemberTile(chat: chat, member: member),
            if (members.length > _inlineMembers)
              ListTile(
                key: const ValueKey('group-members-all'),
                leading: const Icon(Icons.group_outlined),
                title: Text(
                  l10n.groupMembersSeeAll(ChatMember.countOf(members)),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => GroupMembersScreen(chatId: chat.id),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Everyone in a group, searchable by name.
///
/// Built lazily, row by row, so a bridged community of a few thousand scrolls
/// as easily as a family group. Pulling down asks the server again.
class GroupMembersScreen extends ConsumerStatefulWidget {
  const GroupMembersScreen({super.key, required this.chatId});

  final String chatId;

  @override
  ConsumerState<GroupMembersScreen> createState() => _GroupMembersScreenState();
}

class _GroupMembersScreenState extends ConsumerState<GroupMembersScreen> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    await ref
        .read(chatRepositoryProvider)
        .membersOf(widget.chatId, refresh: true);
    ref.invalidate(chatMembersProvider(widget.chatId));
    await ref.read(chatMembersProvider(widget.chatId).future);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final chat = (ref.watch(chatsProvider).value ?? const <Chat>[])
        .where((c) => c.id == widget.chatId)
        .firstOrNull;
    final members = ref.watch(chatMembersProvider(widget.chatId));
    final all = members.value ?? const <ChatMember>[];
    final query = _search.text;
    final shown = [
      for (final member in all)
        if (member.matches(query)) member,
    ];
    return Scaffold(
      appBar: WeftAppBar(
        title: Text(
          members.hasValue
              ? l10n.groupMembersTitle(ChatMember.countOf(all))
              : l10n.groupMembersHeading,
        ),
      ),
      body: WeftReadingPane(
        maxWidth: 640,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.sm,
                WeftSpace.lg,
                WeftSpace.sm,
              ),
              child: TextField(
                key: const ValueKey('group-members-search'),
                controller: _search,
                inputFormatters: const [TabMovesFocusFormatter()],
                onChanged: (_) => setState(() {}),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: l10n.groupMembersSearchHint,
                ),
              ),
            ),
            Expanded(
              child: members.isLoading && !members.hasValue
                  ? const Center(child: CircularProgressIndicator())
                  : members.hasError && !members.hasValue
                  ? Center(
                      child: TextButton(
                        onPressed: () =>
                            ref.invalidate(chatMembersProvider(widget.chatId)),
                        child: Text(l10n.groupMembersFailed),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _refresh,
                      child: shown.isEmpty
                          ? ListView(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(WeftSpace.xl),
                                  child: Text(
                                    l10n.groupMembersNoMatch(query.trim()),
                                    textAlign: TextAlign.center,
                                    style: context.text.bodyMedium?.copyWith(
                                      color: context.colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : ListView.builder(
                              itemCount: shown.length,
                              itemBuilder: (context, i) =>
                                  GroupMemberTile(chat: chat, member: shown[i]),
                            ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One member: face, name, and whether they run the group.
class GroupMemberTile extends ConsumerWidget {
  const GroupMemberTile({super.key, required this.chat, required this.member});

  /// The group, for whether to say which network a member is on: only a
  /// merged group has more than one.
  final Chat? chat;
  final ChatMember member;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final merged = (chat?.networks.length ?? 1) > 1;
    final subtitle = [
      if (merged) member.network.label,
      if (member.invited) l10n.groupMemberInvited,
      // Why the list is shorter than the number above it.
      if (member.memberCount > 1) l10n.groupMemberAccounts(member.memberCount),
    ].join(' · ');
    return ListTile(
      key: ValueKey('group-member-${member.roomId}-${member.userId}'),
      leading: WeftAvatar(
        label: member.displayName,
        imageUrl: member.avatarUrl,
        imageHeaders: ref.watch(mediaHeadersProvider),
        size: 40,
        semanticsLabel: '',
      ),
      title: Text(
        member.isSelf
            ? l10n.groupMemberYou(member.displayName)
            : member.displayName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      trailing: member.isAdmin
          ? _AdminBadge(label: l10n.groupMemberAdmin)
          : null,
      onTap: member.isSelf ? null : () => unawaited(_open(context, ref)),
    );
  }

  /// A merged contact opens as the contact they are. Of anybody else there is
  /// only what can be done about them.
  Future<void> _open(BuildContext context, WidgetRef ref) {
    final contact = mergedContactChat(
      ref.read(chatRepositoryProvider).identityGraph,
      ref.read(chatsProvider).value,
      member.userId,
    );
    if (contact == null) return showGroupMemberSheet(context, ref, member);
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ContactProfileScreen(chatId: contact.id),
      ),
    );
  }
}

/// What can be done about one member: their profile, a direct chat, a merge.
Future<void> showGroupMemberSheet(
  BuildContext context,
  WidgetRef ref,
  ChatMember member,
) {
  return showWeftPanel<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => _MemberSheet(member: member, host: context),
  );
}

class _MemberSheet extends ConsumerWidget {
  const _MemberSheet({required this.member, required this.host});

  final ChatMember member;

  /// The screen the sheet was opened over, which outlives the sheet and so
  /// is where a chat is pushed and a result reported.
  final BuildContext host;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final repository = ref.watch(chatRepositoryProvider);
    final graph = repository.identityGraph;
    final handle = graph.handleFor(member.userId);
    final contactId = graph.contactIdForUser(member.userId);
    // The one-to-one conversation with this person, when there is one: what
    // their profile and a merge hang off.
    final direct = contactId == null
        ? null
        : (ref.watch(chatsProvider).value ?? const <Chat>[])
              .where((c) => !c.isGroup && c.contactId == contactId)
              .firstOrNull;
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: WeftAvatar(
              label: member.displayName,
              imageUrl: member.avatarUrl,
              imageHeaders: ref.watch(mediaHeadersProvider),
              networks: [member.network],
              size: 64,
            ),
          ),
          const SizedBox(height: WeftSpace.sm),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
            child: Text(
              member.displayName,
              style: context.text.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          Text(
            member.network.label,
            style: context.text.labelMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          if (member.isAdmin) ...[
            const SizedBox(height: WeftSpace.xs),
            Center(child: _AdminBadge(label: l10n.groupMemberAdmin)),
          ],
          const SizedBox(height: WeftSpace.sm),
          if (direct != null)
            ListTile(
              key: const ValueKey('group-member-profile'),
              leading: const Icon(Icons.person_outline_rounded),
              title: Text(l10n.groupMemberProfile),
              onTap: () {
                Navigator.of(context).pop();
                unawaited(
                  Navigator.of(host).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ContactProfileScreen(chatId: direct.id),
                    ),
                  ),
                );
              },
            ),
          ListTile(
            key: const ValueKey('group-member-message'),
            leading: const Icon(Icons.chat_bubble_outline_rounded),
            title: Text(l10n.groupMemberMessage(member.displayName)),
            onTap: () {
              Navigator.of(context).pop();
              unawaited(_message(repository, direct?.id));
            },
          ),
          if (handle != null)
            ListTile(
              key: const ValueKey('group-member-merge'),
              leading: const Icon(Icons.merge_rounded),
              title: Text(l10n.groupMemberMerge),
              onTap: () {
                Navigator.of(context).pop();
                unawaited(_merge(ref, handle));
              },
            ),
          const SizedBox(height: WeftSpace.sm),
        ],
      ),
    );
  }

  /// Opens the direct chat, starting one where there is none. A ghost is
  /// invited like any Matrix user, and its bridge turns that room into a
  /// chat on the network.
  Future<void> _message(ChatRepository repository, String? existing) async {
    final navigator = Navigator.of(host);
    String? chatId = existing;
    try {
      chatId ??= await repository.createDirectChat(member.userId);
    } on Object catch (error) {
      debugPrint('weft: direct chat with a member failed: $error');
    }
    if (!host.mounted) return;
    if (chatId == null) {
      showWeftMessage(
        host,
        host.l10n.groupMemberMessageFailed(member.displayName),
      );
      return;
    }
    await pushChat(navigator, chatId);
  }

  /// Merges this member's own conversation with another of the user's
  /// contacts, picked from a list.
  Future<void> _merge(WidgetRef ref, NetworkHandle handle) async {
    final repository = ref.read(chatRepositoryProvider);
    final graph = repository.identityGraph;
    final own = graph.contactIdOf(handle.id);
    final others =
        [
          for (final other in graph.handles)
            if (graph.contactIdOf(other.id) != own) other,
        ]..sort(
          (a, b) => (a.displayName ?? a.remoteId).toLowerCase().compareTo(
            (b.displayName ?? b.remoteId).toLowerCase(),
          ),
        );
    if (others.isEmpty) {
      showWeftMessage(host, host.l10n.mergeNothingToMerge);
      return;
    }
    final other = await showWeftPanel<NetworkHandle>(
      context: host,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                0,
                WeftSpace.lg,
                WeftSpace.sm,
              ),
              child: Text(
                context.l10n.groupMemberMergeWith(member.displayName),
                style: context.text.titleMedium,
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: others.length,
                itemBuilder: (context, i) {
                  final h = others[i];
                  return ListTile(
                    leading: Icon(
                      Icons.circle,
                      size: 14,
                      color: context.palette.networkColor(h.network),
                    ),
                    title: Text(h.displayName ?? h.remoteId),
                    subtitle: Text(h.network.label),
                    onTap: () => Navigator.of(context).pop(h),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (other == null || !host.mounted) return;
    try {
      await repository.mergeHandles(handle.id, other.id);
    } on Object catch (error) {
      if (host.mounted) {
        showWeftMessage(host, host.l10n.mergeFailed('$error'));
      }
      return;
    }
    if (!host.mounted) return;
    showWeftMessage(
      host,
      host.l10n.groupMemberMerged(
        member.displayName,
        other.displayName ?? other.remoteId,
      ),
    );
  }
}

/// "Admin", small and tinted, at the end of a member's row.
class _AdminBadge extends StatelessWidget {
  const _AdminBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.sm,
        vertical: WeftSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: context.colors.secondaryContainer,
        borderRadius: WeftRadius.allSm,
      ),
      child: Text(
        label,
        style: context.text.labelSmall?.copyWith(
          color: context.colors.onSecondaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.lg,
        WeftSpace.lg,
        WeftSpace.xs,
      ),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: context.text.labelLarge?.copyWith(
            color: context.colors.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
