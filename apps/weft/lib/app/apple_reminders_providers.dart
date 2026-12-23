import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/todo/reminders/apple_reminders.dart';
import '../services/todo/reminders/reminder_sync.dart';
import 'providers.dart' show clockProvider;
import 'stores.dart';
import 'todo_providers.dart';

/// Apple's Reminders, or a stand-in that has none off Apple's platforms.
/// Overridden with a fake in tests.
final appleRemindersProvider = Provider<AppleReminders>(
  (ref) => appleRemindersPlatform
      ? ChannelAppleReminders()
      : const UnsupportedAppleReminders(),
);

/// The connection between the to-do list and Reminders, or null where there
/// is none to make. `main` starts it once the session is ready.
final reminderSyncProvider = Provider<ReminderSync?>((ref) {
  final api = ref.watch(appleRemindersProvider);
  final settings = storesOrNull(ref)?.settings;
  if (!api.supported || settings == null) return null;
  final sync = ReminderSync(
    api: api,
    settings: settings,
    now: ref.watch(clockProvider),
    applyTodos: ({changed = const [], removed = const []}) => ref
        .read(todoListProvider.notifier)
        .applyFromReminders(changed: changed, removed: removed),
    onChanged: () {
      ref.read(_reminderRevisionProvider.notifier).bump();
      // For device sync: switching off may have left a word for the user's
      // other devices, see [ReminderKeys.cleared].
      ref.read(settingsRevisionProvider.notifier).bump();
    },
  );
  // Every change to the list, made here or brought by device sync, passes
  // through the settings.
  ref.listen(settingsRevisionProvider, (_, _) {
    if (sync.enabled) sync.soon();
  });
  ref.onDispose(sync.dispose);
  return sync;
});

class _ReminderRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final _reminderRevisionProvider = NotifierProvider<_ReminderRevision, int>(
  _ReminderRevision.new,
);

/// What the to-do settings show about Apple Reminders.
@immutable
class ReminderStatus {
  const ReminderStatus({this.enabled = false, this.list, this.problem});

  final bool enabled;
  final RemindersList? list;
  final ReminderProblem? problem;
}

/// Null where there are no Reminders, and nothing is shown.
final reminderStatusProvider = Provider<ReminderStatus?>((ref) {
  final sync = ref.watch(reminderSyncProvider);
  ref.watch(_reminderRevisionProvider);
  if (sync == null) return null;
  return ReminderStatus(
    enabled: sync.enabled,
    list: sync.list,
    problem: sync.problem,
  );
});
