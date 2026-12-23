import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/chat_opener.dart';
import '../../app/providers.dart';
import '../../app/shortcuts.dart';

/// Opens a chat from the start tab or a page of it: at the message [eventId],
/// ready to write in with [answer], and with [text] in the message field,
/// unsent.
void openFromNow(
  BuildContext context,
  WidgetRef ref,
  String chatId, {
  bool answer = false,
  String? text,
  String? eventId,
}) {
  // Beside the list the chat opens in its pane, not over the window. A
  // message in it is only found by the page of its own.
  if (eventId == null &&
      (context.isMac ||
          MediaQuery.sizeOf(context).width >= kTwoPaneBreakpoint)) {
    Navigator.of(context).popUntil((route) => route.isFirst);
    ref.read(selectedChatProvider.notifier).select(chatId);
  } else {
    ref.read(chatOpenerProvider)(context, chatId, eventId: eventId);
  }
  final prefill = ref.read(composerPrefillProvider);
  if (text != null) prefill.offer(chatId, text);
  if (answer) prefill.answer(chatId);
}
