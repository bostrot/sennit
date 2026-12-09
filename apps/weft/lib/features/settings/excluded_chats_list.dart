import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart';

/// Chats a feature was switched off for, each with a button to switch it on
/// again, and a button that picks one more to switch off.
///
/// Reply reminders and the to-do assistant both keep such a list; they differ
/// in the icon and in what the button that takes a chat off the list says.
class ExcludedChatsList extends ConsumerWidget {
  const ExcludedChatsList({
    super.key,
    required this.excluded,
    required this.onChanged,
    required this.icon,
    required this.includeAgainTooltip,
  });

  final Set<String> excluded;

  /// Called with a chat and whether it is now excluded.
  final void Function(String chatId, {required bool excluded}) onChanged;
  final IconData icon;
  final String includeAgainTooltip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final titles = {for (final chat in chats) chat.id: chat.title};
    final ids = excluded.toList()
      ..sort((a, b) => (titles[a] ?? a).compareTo(titles[b] ?? b));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (ids.isEmpty)
          Text(
            context.l10n.replyRemindersNoneExcluded,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        for (final id in ids)
          ListTile(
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
        const SizedBox(height: WeftSpace.sm),
        OutlinedButton.icon(
          onPressed: () async {
            final chatId = await _pickChat(context, chats);
            if (chatId == null) return;
            onChanged(chatId, excluded: true);
          },
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(context.l10n.replyRemindersExcludeChat),
        ),
      ],
    );
  }

  Future<String?> _pickChat(BuildContext context, List<Chat> chats) {
    final candidates =
        chats.where((c) => !c.archived && !excluded.contains(c.id)).toList()
          ..sort((a, b) => a.title.compareTo(b.title));
    return showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(context.l10n.replyRemindersExcludeChat),
        children: [
          if (candidates.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: WeftSpace.lg,
                vertical: WeftSpace.sm,
              ),
              child: Text(context.l10n.replyRemindersNoChatsToExclude),
            ),
          for (final chat in candidates)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(chat.id),
              child: Text(chat.title),
            ),
        ],
      ),
    );
  }
}
