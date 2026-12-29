import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../chat_picker/chat_picker.dart';
import 'chat_list_page.dart';

/// The row for chats a feature was switched off for: how many, and a way into
/// [ExcludedChatsScreen], which lists them with a button to switch each on
/// again and a button that picks one more to switch off.
///
/// Reply reminders and the to-do assistant both keep such a list; they differ
/// in the wording, the icon and in what the button that takes a chat off the
/// list says. [excluded] is watched, so the page follows changes made while it
/// is open.
class ExcludedChatsRow extends ConsumerWidget {
  const ExcludedChatsRow({
    super.key,
    required this.title,
    required this.explanation,
    this.more,
    required this.excluded,
    required this.onChanged,
    required this.icon,
    required this.includeAgainTooltip,
    this.empty,
    this.pick,
  });

  final String title;
  final String explanation;
  final String? more;
  final ProviderListenable<Set<String>> excluded;

  /// Called with a chat and whether it is now excluded.
  final void Function(String chatId, {required bool excluded}) onChanged;
  final IconData icon;
  final String includeAgainTooltip;

  /// What the page says with no chat on it, and its button; the words for
  /// excluding when null.
  final String? empty;
  final String? pick;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ChatListRow(
    title: title,
    count: ref.watch(excluded).length,
    icon: icon,
    page: (_) => ExcludedChatsScreen(
      title: title,
      explanation: explanation,
      more: more,
      excluded: excluded,
      onChanged: onChanged,
      icon: icon,
      includeAgainTooltip: includeAgainTooltip,
      empty: empty,
      pick: pick,
    ),
  );
}

/// The chats a feature was switched off for, on a page of their own.
class ExcludedChatsScreen extends ConsumerWidget {
  const ExcludedChatsScreen({
    super.key,
    required this.title,
    required this.explanation,
    this.more,
    required this.excluded,
    required this.onChanged,
    required this.icon,
    required this.includeAgainTooltip,
    this.empty,
    this.pick,
  });

  final String title;
  final String explanation;
  final String? more;
  final ProviderListenable<Set<String>> excluded;
  final void Function(String chatId, {required bool excluded}) onChanged;
  final IconData icon;
  final String includeAgainTooltip;

  /// What the page says with no chat on it, and its button; the words for
  /// excluding when null.
  final String? empty;
  final String? pick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final excluded = ref.watch(this.excluded);
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final titles = {for (final chat in chats) chat.id: chat.title};
    final ids = excluded.toList()
      ..sort((a, b) => (titles[a] ?? a).compareTo(titles[b] ?? b));

    return ChatListPage(
      title: title,
      explanation: explanation,
      more: more,
      empty: empty ?? context.l10n.replyRemindersNoneExcluded,
      ids: ids,
      titles: titles,
      row: (context, id) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        // A chat the inbox has not resolved shows its id rather than
        // vanishing from the list of things switched off.
        title: Text(titles[id] ?? id),
        trailing: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: includeAgainTooltip,
          onPressed: () => onChanged(id, excluded: false),
        ),
      ),
      footer: Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton.icon(
          onPressed: () => _pickChats(context, chats, excluded),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(pick ?? context.l10n.replyRemindersExcludeChat),
        ),
      ),
    );
  }

  /// Every chat, searchable, the ones already left out ticked: ticking more
  /// leaves those out too, and unticking one lets it back in.
  Future<void> _pickChats(
    BuildContext context,
    List<Chat> chats,
    Set<String> excluded,
  ) async {
    final picked = await pushChatPicker(
      context,
      title: pick ?? context.l10n.replyRemindersExcludeChat,
      initial: excluded,
    );
    if (picked == null) return;
    final ids = {for (final chat in picked) chat.id};
    for (final id in ids.difference(excluded)) {
      onChanged(id, excluded: true);
    }
    // Only chats the picker listed can have been unticked; one the inbox no
    // longer knows stays left out until its own row lets it back in.
    final known = {for (final chat in chats) chat.id};
    final listed = excluded.where(known.contains).toSet();
    for (final id in listed.difference(ids)) {
      onChanged(id, excluded: false);
    }
  }
}
