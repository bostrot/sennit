import '../../../app/inbox_shortcuts.dart';
import 'clean_layout.dart';

/// Clean's list, one tap from a start tab that asks who needs the user.
class NowInboxLayout extends CleanInboxLayout {
  const NowInboxLayout();

  @override
  HomeBar get bar => const HomeBar(
    id: 'now',
    places: ['now', kChatsTab, 'calendar', 'todo'],
    features: ['now'],
  );
}
