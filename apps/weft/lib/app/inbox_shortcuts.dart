import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import 'stores.dart';

/// A door the inbox's header can show as an icon, beside the "More" menu.
///
/// The [id] is what is stored and synced, so it never changes once shipped;
/// the order here is the order the settings screen offers them in before the
/// user arranges anything.
enum InboxShortcut {
  todo('todo'),
  calendar('calendar'),
  search('search'),
  appearance('appearance'),
  settings('settings'),
  archived('archived'),
  companion('companion'),
  saved('saved'),
  scheduled('scheduled'),
  merge('merge'),
  bridges('bridges');

  const InboxShortcut(this.id);

  final String id;

  static InboxShortcut? byId(String id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    return null;
  }
}

/// What the header showed before it was configurable — the palette — then
/// the two doors people open most from the menu. In that order, so a phone
/// too narrow for all three keeps today's look and sends the calendar back to
/// "More", where it always was.
const List<InboxShortcut> kDefaultInboxShortcuts = [
  InboxShortcut.appearance,
  InboxShortcut.todo,
  InboxShortcut.calendar,
];

/// The shortcuts the user pinned, in their order. The default set until the
/// user changes it; an id from a newer build, or a duplicate, is skipped.
final inboxShortcutsProvider = Provider<List<InboxShortcut>>((ref) {
  ref.watch(settingsRevisionProvider);
  final json = storesOrNull(ref)?.settings.getJson(WeftSettings.inboxShortcuts);
  final ids = json?['ids'];
  if (ids is! List) return kDefaultInboxShortcuts;
  final seen = <InboxShortcut>{};
  for (final id in ids) {
    final shortcut = id is String ? InboxShortcut.byId(id) : null;
    if (shortcut != null) seen.add(shortcut);
  }
  return seen.toList(growable: false);
});

/// Stores [shortcuts] as the header's icons, in this order.
void writeInboxShortcuts(WidgetRef ref, List<InboxShortcut> shortcuts) {
  ref.read(storesProvider).settings.setJson(WeftSettings.inboxShortcuts, {
    'ids': [for (final s in shortcuts) s.id],
  });
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// What the inbox's header says.
enum InboxTitleMode {
  /// "Conversations", or the networks the rail is filtered to.
  standard('default'),

  /// The user's own words.
  custom('custom'),

  /// Nothing: only the icons.
  hidden('hidden');

  const InboxTitleMode(this.id);

  final String id;
}

/// The longest custom title the field takes. The header is one line, and a
/// title longer than this would only ever show as an ellipsis.
const int kInboxTitleMaxLength = 30;

typedef InboxTitle = ({InboxTitleMode mode, String text});

final inboxTitleProvider = Provider<InboxTitle>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  final id = settings?.getString(WeftSettings.inboxTitleMode);
  final text = (settings?.getString(WeftSettings.inboxTitleText) ?? '').trim();
  var mode = InboxTitleMode.values.firstWhere(
    (m) => m.id == id,
    orElse: () => InboxTitleMode.standard,
  );
  // A custom title with no words in it would be an empty header that still
  // takes the room of one; read it as the standard title instead.
  if (mode == InboxTitleMode.custom && text.isEmpty) {
    mode = InboxTitleMode.standard;
  }
  return (mode: mode, text: text);
});

void writeInboxTitle(WidgetRef ref, {InboxTitleMode? mode, String? text}) {
  final settings = ref.read(storesProvider).settings;
  if (mode != null) settings.setString(WeftSettings.inboxTitleMode, mode.id);
  if (text != null) {
    final trimmed = text.trim();
    settings.setString(
      WeftSettings.inboxTitleText,
      trimmed.length > kInboxTitleMaxLength
          ? trimmed.substring(0, kInboxTitleMaxLength)
          : trimmed,
    );
  }
  ref.read(settingsRevisionProvider.notifier).bump();
}
