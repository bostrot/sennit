import 'package:web/web.dart' as web;

/// "(3) Sennit" while three chats are unread, "Sennit" otherwise.
///
/// The tab title rather than system notifications: a page on the phone's
/// plain-HTTP address is not a secure context, and browsers refuse it the
/// Notification permission. The count is all the title carries — no names,
/// no message text, nothing for a screen share or a shoulder to read.
void showUnreadInTab(int unread) {
  // l10n-ignore: the app's own name, never translated.
  const name = 'Sennit';
  final title = unread > 0 ? '($unread) $name' : name;
  if (web.document.title != title) web.document.title = title;
}
