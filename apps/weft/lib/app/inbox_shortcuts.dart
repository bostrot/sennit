import 'package:flutter/foundation.dart';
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

/// The shortcuts the user pinned, in their order, for a design without a
/// [HomeBar]. The default set until the
/// user changes it; an id from a newer build, or a duplicate, is skipped.
final inboxShortcutsProvider = Provider<List<InboxShortcut>>((ref) {
  ref.watch(settingsRevisionProvider);
  final json = storesOrNull(ref)?.settings.getJson(WeftSettings.inboxShortcuts);
  final ids = json?['ids'];
  if (ids is! List) return kDefaultInboxShortcuts;
  return _shortcuts(ids)!;
});

/// Stores [shortcuts] as the header's icons, in this order.
void writeInboxShortcuts(WidgetRef ref, List<InboxShortcut> shortcuts) {
  ref.read(storesProvider).settings.setJson(WeftSettings.inboxShortcuts, {
    'ids': [for (final s in shortcuts) s.id],
  });
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// The id of the chats among a [HomeBar]'s places.
const String kChatsTab = 'chats';

/// A design's floating bar: what is in it until the user arranges it.
///
/// Stored per design, because the designs start from different places: Now has
/// one of its own, Bold the AI chat. One list for all of them would put a
/// place into a bar that has no such place, or lose it from the one that has.
@immutable
class HomeBar {
  const HomeBar({
    required this.id,
    required this.places,
    this.features = const [],
  });

  /// What the arrangement is stored and synced under, so it never changes.
  final String id;

  /// The ids of the places, in order: [kChatsTab], those of [InboxShortcut]s
  /// and [features].
  final List<String> places;

  /// The places features have that only this design's bar can hold.
  final List<String> features;

  /// The most a bar holds, the chats included and the button for a new chat
  /// not: six targets of 48 points are what a 360-point phone has room for.
  static const int limit = 5;

  /// Every place this bar can hold, as the settings offer them.
  List<String> get offered => [
    ...features,
    for (final s in InboxShortcut.values) s.id,
  ];

  /// What the header has beside "More" until the user arranges it.
  static const List<InboxShortcut> header = [InboxShortcut.search];

  @override
  bool operator ==(Object other) =>
      other is HomeBar &&
      other.id == id &&
      listEquals(other.places, places) &&
      listEquals(other.features, features);

  @override
  int get hashCode => Object.hash(id, Object.hashAll(places));
}

/// The places in the bar and the icons in the header over it.
typedef HomeBarChoice = ({List<String> bottom, List<InboxShortcut> top});

Map<String, Object?>? _storedBar(SettingsStore? settings, HomeBar bar) =>
    settings?.getJson(WeftSettings.inboxBar(bar.id));

/// The known shortcuts in [ids], each once. Null when [ids] is no list.
List<InboxShortcut>? _shortcuts(Object? ids) => ids is! List
    ? null
    : {
        for (final id in ids)
          if (id is String) ?InboxShortcut.byId(id),
      }.toList(growable: false);

/// How the user arranged a design's bar, and its header.
///
/// The header is what was chosen for this design. Before that it is the one
/// chosen when there was one header for all designs, less what is in the bar,
/// so an update takes nobody's icons away; and with neither, search.
final homeBarProvider = Provider.family<HomeBarChoice, HomeBar>((ref, bar) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  final stored = _storedBar(settings, bar);
  final offered = bar.offered.toSet();
  final ids = switch (stored?['bottom']) {
    // An id from a newer build is skipped.
    final List<Object?> list => {
      for (final id in list)
        if (id is String && (id == kChatsTab || offered.contains(id))) id,
    }.toList(),
    _ => [...bar.places],
  };
  if (!ids.contains(kChatsTab)) ids.insert(0, kChatsTab);
  while (ids.length > HomeBar.limit) {
    ids.removeAt(ids.lastIndexWhere((id) => id != kChatsTab));
  }

  List<InboxShortcut> less(Iterable<InboxShortcut> shortcuts) => [
    for (final s in shortcuts)
      if (!ids.contains(s.id)) s,
  ];
  final old = _shortcuts(
    settings?.getJson(WeftSettings.inboxShortcuts)?['ids'],
  );
  final top =
      _shortcuts(stored?['top']) ??
      (old == null || listEquals(old, kDefaultInboxShortcuts)
          ? less(HomeBar.header)
          // The header had search beside the icons whatever was chosen.
          : less({...old, InboxShortcut.search}));
  return (bottom: List.unmodifiable(ids), top: List.unmodifiable(top));
});

/// Stores what is in [bar], or with null its default again.
///
/// What comes into the bar leaves the header, so nothing is in both unless
/// the user then adds it there as well.
void writeHomeBar(WidgetRef ref, HomeBar bar, List<String>? bottom) {
  final settings = ref.read(storesProvider).settings;
  final before = ref.read(homeBarProvider(bar)).bottom;
  final stored = _storedBar(settings, bar);
  final next = bottom ?? bar.places;
  settings.setJson(
    WeftSettings.inboxBar(bar.id),
    {
      ...?stored,
      'bottom': bottom,
      'top': _shortcuts(stored?['top'])
          ?.where((s) => !next.contains(s.id) || before.contains(s.id))
          .map((s) => s.id)
          .toList(),
    }..removeWhere((_, value) => value == null),
  );
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// Stores the icons in the header over [bar].
void writeHomeBarHeader(WidgetRef ref, HomeBar bar, List<InboxShortcut> top) {
  final settings = ref.read(storesProvider).settings;
  settings.setJson(WeftSettings.inboxBar(bar.id), {
    ...?_storedBar(settings, bar),
    'top': [for (final s in top) s.id],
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
