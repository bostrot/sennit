import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import '../services/todo/home_assistant/home_assistant_list.dart';
import '../services/todo/home_assistant/home_assistant_todo_sync.dart';
import 'home_assistant_providers.dart';
import 'providers.dart' show clockProvider;
import 'session_providers.dart' show kRemoteClient;
import 'stores.dart';
import 'sync_providers.dart' show deviceSyncEnabledProvider;
import 'todo_providers.dart';

/// The to-do lists of the Home Assistant the user connected, or null without
/// one. Overridden with a fake in tests.
///
/// Not in Sennit Web: that is a window on the phone, which does this itself.
final homeAssistantListsProvider = Provider<HomeAssistantLists?>((ref) {
  if (kRemoteClient) return null;
  final client = ref.watch(homeAssistantProvider);
  return client == null ? null : RemoteHomeAssistantLists(client: client);
});

/// Keeps the to-do list and one list in Home Assistant the same. `main`
/// starts it once the session is ready, and again for another address or
/// token.
final homeAssistantTodoSyncProvider = Provider<HomeAssistantTodoSync?>((ref) {
  final api = ref.watch(homeAssistantListsProvider);
  final settings = storesOrNull(ref)?.settings;
  if (api == null || settings == null) return null;
  final sync = HomeAssistantTodoSync(
    api: api,
    settings: settings,
    now: ref.watch(clockProvider),
    madeHere: (id) => ref.read(todosMadeHereProvider).contains(id),
    otherDevices: () => ref.read(deviceSyncEnabledProvider),
    deviceSeed: settings.getString(WeftSettings.syncDeviceId) ?? '',
    applyTodos: ({changed = const [], removed = const []}) => ref
        .read(todoListProvider.notifier)
        .applyFromList(changed: changed, removed: removed),
    onChanged: () {
      ref.read(_revisionProvider.notifier).bump();
      // For device sync: the choice of list and the links are shared.
      ref.read(settingsRevisionProvider.notifier).bump();
    },
  );
  // Every change to the list, made here or brought by device sync, passes
  // through the settings.
  ref.listen(settingsRevisionProvider, (_, _) => sync.todosChanged());
  ref.onDispose(sync.dispose);
  return sync;
});

class _Revision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final _revisionProvider = NotifierProvider<_Revision, int>(_Revision.new);

/// What the to-do settings show about the Home Assistant list.
@immutable
class HomeAssistantTodoStatus {
  const HomeAssistantTodoStatus({
    this.list,
    this.problem,
    this.features,
    this.goneCount = 0,
    this.oneWay = false,
  });

  /// The list in use; null while the sync is off.
  final ConnectedList? list;
  final HomeAssistantTodoProblem? problem;
  final ListFeatures? features;
  final int goneCount;

  /// Whether new to-dos are still only added to a list, as set up before
  /// there was a sync.
  final bool oneWay;
}

/// Null without a Home Assistant to sync with.
final homeAssistantTodoStatusProvider = Provider<HomeAssistantTodoStatus?>((
  ref,
) {
  final sync = ref.watch(homeAssistantTodoSyncProvider);
  ref
    ..watch(_revisionProvider)
    ..watch(settingsRevisionProvider);
  if (sync == null) return null;
  return HomeAssistantTodoStatus(
    list: sync.list,
    problem: sync.problem,
    features: sync.features,
    goneCount: sync.goneCount,
    oneWay: ref.watch(todoPreferencesProvider).mirrorEntity != null,
  );
});
