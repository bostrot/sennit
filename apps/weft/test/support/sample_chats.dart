import 'package:weft/app/sample_chats.dart';
import 'package:weft/features/chat/target_chat_view.dart';
import 'package:weft/features/inbox/sample_chats.dart';
import 'package:weft/features/todo/sample_todo_page.dart';

/// The sample chats as `main.dart` puts them together.
SampleChats sampleChats(
  SampleChatsExits exits, {
  DateTime Function() clock = DateTime.now,
}) => SampleChats(
  exits: exits,
  clock: clock,
  chatView: (target) => TargetChatView(target: target),
  todoPage: (onOpenChat) => SampleTodoPage(onOpenChat: onOpenChat),
);
