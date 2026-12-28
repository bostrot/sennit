import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart'
    show ChatContent, chatsProvider, clockProvider;
import '../../app/todo_providers.dart' show todoListProvider;
import '../../services/todo/todo_groups.dart';
import 'todo_card.dart';

/// The to-do list of the sample chats: the real cards, to tick off and to
/// open the chat of, without what needs an account.
class SampleTodoPage extends ConsumerWidget {
  const SampleTodoPage({super.key, required this.onOpenChat});

  final ValueChanged<String> onOpenChat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(todoListProvider);
    final chats = ref.watch(chatsProvider).value;
    final now = ref.watch(clockProvider)();
    return Scaffold(
      appBar: WeftAppBar(title: Text(context.l10n.todoTitle)),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            for (final MapEntry(key: group, value: items) in groupTodos(
              items,
              now: now,
            ).entries) ...[
              TodoGroupHeading(group: group, count: items.length),
              for (final item in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: WeftSpace.sm),
                  child: TodoCard(
                    item: item,
                    now: now,
                    showEffort: false,
                    chat: ChatContent.find(chats, item.chatId ?? '')?.chat,
                    onChanged: (done) => ref
                        .read(todoListProvider.notifier)
                        .setDone(item.id, done: done),
                    onOpen: () => onOpenChat(item.chatId!),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
