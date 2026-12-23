import '../../../app/inbox_shortcuts.dart';
import 'clean_layout.dart';

/// Clean's list, one tap from a start tab that asks who needs the user. The
/// to-dos make room for it in the bar and are among the header's shortcuts.
class NowInboxLayout extends CleanInboxLayout {
  const NowInboxLayout();

  @override
  List<String> get leading => const ['now'];

  @override
  List<InboxShortcut> get places => const [InboxShortcut.calendar];
}
