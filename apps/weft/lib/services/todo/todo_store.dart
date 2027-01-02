import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:weft_store/weft_store.dart';

import 'todo_item.dart';
import 'todo_marks.dart';
import 'todo_stats.dart';

/// Where the to-do list sits in the settings table.
///
/// One row per entry and one per excluded chat, so device sync weighs each on
/// its own: a tick on the phone and an edit to another entry on the desktop
/// both survive, and a deleted entry stays deleted (sync keeps its removal).
abstract final class TodoStore {
  /// `todo.item.<id>` → [TodoItem.toJson].
  static const String itemPrefix = 'todo.item.';

  /// `todo.log.<id>` → [TodoCompletion.toJson]: what the statistics count,
  /// one row per finished entry, kept when the entry is cleared or deleted.
  static const String logPrefix = 'todo.log.';

  /// `todo.prio.<id>` → `{level, at}`: the priority set by hand; without a
  /// level, automatic again since then.
  static const String levelPrefix = 'todo.prio.';

  /// `todo.pin.<id>` → [TodoPin.toJson]: the place in the smart order.
  static const String pinPrefix = 'todo.pin.';

  /// `todo.place.<id>` → the place in "My order", as `{key}`.
  static const String placePrefix = 'todo.place.';

  /// `todo.signal.<id>` → [TodoSignals.toJson].
  static const String signalPrefix = 'todo.signal.';

  /// The rows beside a to-do's own; see [TodoMarks] for why they are.
  static const List<String> markPrefixes = [
    levelPrefix,
    pinPrefix,
    placePrefix,
    signalPrefix,
  ];

  /// The order of the list, a `TodoOrder`'s name.
  static const String order = 'todo.order';

  /// Set once the line that says the list is sorted now was closed.
  static const String orderNoteClosed = 'todo.order_note_closed';

  /// Whether levels are worked out for what the user set none for. Unset, on.
  static const String autoPriority = 'todo.auto_priority';

  /// When the statistics were last cleared, as an ISO time: nothing done
  /// before it counts again, from this device or from another one.
  static const String statsResetAt = 'todo.stats_reset';

  /// When the points last changed, as an ISO time: a tick, an untick, another
  /// difficulty, a reset. Of two devices with different points the one with
  /// the newer change has its score shared.
  static const String pointsChangedAt = 'todo.points_changed';

  /// `ai.todo_excluded.<chat id>` → `true`. Under `ai.`, with the other AI
  /// choices.
  static const String excludedPrefix = 'ai.todo_excluded.';

  /// The whole list as one blob, as builds before 1.0.35 kept it. Split into
  /// rows by [migrate] and then removed; never synced.
  static const String legacyItems = 'todo.items';

  /// The excluded chats as one blob, `{"chats": [...]}`, as 1.0.34 kept them.
  /// Still written beside the rows, so a device on that build keeps
  /// leaving the same chats out; read together with the rows.
  static const String legacyExcluded = 'ai.todo_excluded_chats';

  /// How long a removed assistant entry stays remembered as removed.
  ///
  /// Long enough to outlast the conversation that asked for it in every
  /// device's memory of the chat, so no assistant writes it back.
  static const Duration removedKept = Duration(days: 30);

  /// Every entry, newest first.
  static List<TodoItem> read(SettingsStore settings) {
    final items = <TodoItem>[];
    final all = settings.all();
    for (final MapEntry(:key, :value) in all.entries) {
      if (!key.startsWith(itemPrefix)) continue;
      final id = key.substring(itemPrefix.length);
      final item = decode(id, value);
      if (item == null) continue;
      items.add(item.copyWith(marks: _marksIn((key) => all[key], id)));
    }
    return items..sort(newestFirst);
  }

  /// The marks of the to-do [id]. A row this build cannot read counts as
  /// none, and [put] leaves it be.
  static TodoMarks _marksIn(String? Function(String key) row, String id) {
    Object? json(String prefix) {
      final value = row(prefix + id);
      if (value == null) return null;
      try {
        return jsonDecode(value);
      } on FormatException {
        return null;
      }
    }

    final level = json(levelPrefix);
    final place = json(placePrefix);
    return TodoMarks(
      level: level is Map ? TodoImportance.from(level['level']) : null,
      levelAt: level is Map && level['at'] is String
          ? DateTime.tryParse(level['at'] as String)?.toLocal()
          : null,
      pin: TodoPin.fromJson(json(pinPrefix)),
      place: switch (place) {
        {'key': final String key} when isTodoKey(key) => key,
        _ => null,
      },
      signals: TodoSignals.fromJson(json(signalPrefix)),
    );
  }

  static void _putMarks(SettingsStore settings, String id, TodoMarks marks) {
    final stored = _marksIn(settings.getString, id);
    void write(String prefix, Map<String, Object?>? json) => json == null
        ? settings.remove(prefix + id)
        : settings.setString(prefix + id, jsonEncode(json));
    if (marks.level != stored.level || marks.levelAt != stored.levelAt) {
      write(levelPrefix, {
        'level': ?marks.level?.name,
        'at': ?marks.levelAt?.toUtc().toIso8601String(),
      });
    }
    if (marks.pin != stored.pin) write(pinPrefix, marks.pin?.toJson());
    if (marks.place != stored.place) {
      write(placePrefix, marks.place == null ? null : {'key': marks.place});
    }
    if (marks.signals != stored.signals) {
      write(
        signalPrefix,
        marks.signals.isEmpty ? null : marks.signals.toJson(),
      );
    }
  }

  static void _removeMarks(SettingsStore settings, String id) {
    for (final prefix in markPrefixes) {
      settings.remove(prefix + id);
    }
  }

  /// The row [value] under [id], or null for one this build cannot read.
  static TodoItem? decode(String id, String value) {
    try {
      final json = jsonDecode(value);
      if (json is! Map) return null;
      return TodoItem.fromJson({...json, 'id': id});
    } on FormatException {
      return null;
    }
  }

  static int newestFirst(TodoItem a, TodoItem b) {
    final byCreated = b.createdAt.compareTo(a.createdAt);
    return byCreated != 0 ? byCreated : a.id.compareTo(b.id);
  }

  /// Writes [item], only the rows that say something else now: a row written
  /// again would win over another device's change to it.
  static void put(SettingsStore settings, TodoItem item) {
    final row = jsonEncode(item.toJson());
    if (settings.getString(itemPrefix + item.id) != row) {
      settings.setString(itemPrefix + item.id, row);
    }
    _putMarks(settings, item.id, item.marks);
  }

  static void remove(SettingsStore settings, String id) {
    settings.remove(itemPrefix + id);
    _removeMarks(settings, id);
  }

  /// Removes the entry [id] but keeps its row as a marker that it was
  /// removed, `{"removed": <time>}`.
  ///
  /// For entries the assistant wrote: their id comes from the chat and the
  /// title ([stableId]), and the conversation that asked for one is still in
  /// every device's memory of the chat for a while. Without the marker the
  /// next read of that chat would write the entry the user just deleted back
  /// onto the list. The marker has no title, so builds that do not know it
  /// skip it as a row they cannot read, and nothing of the entry's words is
  /// kept.
  static void markRemoved(SettingsStore settings, String id, {DateTime? now}) {
    settings.setString(
      itemPrefix + id,
      jsonEncode({
        'removed': (now ?? DateTime.now()).toUtc().toIso8601String(),
      }),
    );
    _removeMarks(settings, id);
  }

  /// Whether a row exists under [id]: an entry, open or done, or the marker
  /// of one that was removed.
  static bool known(SettingsStore settings, String id) =>
      settings.getString(itemPrefix + id) != null;

  /// When the row [value] marks a removed entry, the time it was removed.
  static DateTime? removedAt(String value) {
    try {
      final json = jsonDecode(value);
      if (json is! Map || json['removed'] is! String) return null;
      return DateTime.tryParse(json['removed'] as String);
    } on FormatException {
      return null;
    }
  }

  /// The id an entry from [chatId] titled [title] gets on every device.
  ///
  /// Each device's assistant reads the same incoming message and may propose
  /// the same entry; with the same id, the two adds land on one row instead
  /// of two. Also what an entry from before rows gets, so two devices that
  /// had both kept the same entry upload it once.
  static String stableId(String? chatId, String title) {
    final normalised = title.replaceAll(RegExp(r'\s+'), ' ').trim();
    final digest = sha256.convert(
      utf8.encode('${chatId ?? ''}\n${normalised.toLowerCase()}'),
    );
    return 's${digest.toString().substring(0, 20)}';
  }

  /// Every completion the statistics count.
  static List<TodoCompletion> readLog(SettingsStore settings) {
    final reset = _resetAt(settings);
    final log = <TodoCompletion>[];
    for (final MapEntry(:key, :value) in settings.all().entries) {
      if (!key.startsWith(logPrefix)) continue;
      try {
        final entry = TodoCompletion.fromJson(
          key.substring(logPrefix.length),
          jsonDecode(value),
        );
        if (entry == null) continue;
        if (reset != null && entry.at.isBefore(reset)) continue;
        log.add(entry);
      } on FormatException {
        // A row this build cannot read.
      }
    }
    return log;
  }

  /// Counts [item] as done, or no longer done when it is open again.
  static void logCompletion(
    SettingsStore settings,
    TodoItem item, {
    DateTime? now,
  }) {
    if (_writeLog(settings, item)) {
      _stamp(settings, pointsChangedAt, now ?? DateTime.now());
    }
  }

  /// Returns whether the log says something else now.
  static bool _writeLog(SettingsStore settings, TodoItem item) {
    final key = logPrefix + item.id;
    final before = settings.getString(key);
    final entry = TodoCompletion.of(item);
    final after = entry == null ? null : jsonEncode(entry.toJson());
    if (before == after) return false;
    after == null ? settings.remove(key) : settings.setString(key, after);
    return true;
  }

  static void _stamp(SettingsStore settings, String key, DateTime at) =>
      settings.setString(key, at.toUtc().toIso8601String());

  /// When the points last changed: as noted, or for points from before that
  /// was noted, when the newest to-do in [log] was done.
  static DateTime? pointsChanged(
    SettingsStore settings,
    Iterable<TodoCompletion> log,
  ) {
    var newest = DateTime.tryParse(settings.getString(pointsChangedAt) ?? '');
    for (final entry in log) {
      if (newest == null || entry.at.isAfter(newest)) newest = entry.at;
    }
    return newest;
  }

  /// Forgets every completion: the statistics start again from nothing.
  static void clearLog(SettingsStore settings, {DateTime? now}) {
    final at = now ?? DateTime.now();
    _stamp(settings, statsResetAt, at);
    _stamp(settings, pointsChangedAt, at);
    final keys = [
      for (final key in settings.all().keys)
        if (key.startsWith(logPrefix)) key,
    ];
    keys.forEach(settings.remove);
  }

  /// Counts the entries done before the statistics existed. Returns whether
  /// anything was written.
  static bool _backfillLog(SettingsStore settings) {
    final reset = _resetAt(settings);
    var changed = false;
    for (final item in read(settings)) {
      if (!item.done) continue;
      final at = item.doneAt ?? item.createdAt;
      if (reset != null && at.isBefore(reset)) continue;
      if (settings.getString(logPrefix + item.id) != null) continue;
      _writeLog(settings, item);
      changed = true;
    }
    return changed;
  }

  static DateTime? _resetAt(SettingsStore settings) {
    final value = settings.getString(statsResetAt);
    return value == null ? null : DateTime.tryParse(value);
  }

  /// The chats the assistant never reads: the rows, plus the 1.0.34 blob for
  /// what a device on that build added.
  static Set<String> readExcluded(SettingsStore settings) {
    final out = <String>{};
    for (final key in settings.all().keys) {
      if (key.startsWith(excludedPrefix)) {
        out.add(key.substring(excludedPrefix.length));
      }
    }
    final chats = settings.getJson(legacyExcluded)?['chats'];
    if (chats is List) out.addAll(chats.whereType<String>());
    return Set.unmodifiable(out);
  }

  static void setExcluded(
    SettingsStore settings,
    String chatId, {
    required bool excluded,
  }) {
    // A chat a 1.0.34 device added to the old list gets its row first, so
    // rewriting that list below does not drop it.
    _migrateExcluded(settings);
    if (excluded) {
      settings.setString(excludedPrefix + chatId, 'true');
    } else {
      settings.remove(excludedPrefix + chatId);
    }
    final rows = [
      for (final key in settings.all().keys)
        if (key.startsWith(excludedPrefix))
          key.substring(excludedPrefix.length),
    ]..sort();
    settings.setJson(legacyExcluded, {'chats': rows});
  }

  /// Splits the blobs from before rows into rows. Returns whether anything
  /// was written. Safe to call any number of times, and called before every
  /// sync round, so a device never shares its list in the old shape.
  ///
  /// Also forgets removal markers older than [removedKept], and counts the
  /// entries finished before the statistics kept a log of them.
  ///
  /// An entry whose row already exists — synced in from another device that
  /// had the same entry — keeps that row. Two entries on this device with the
  /// same chat and title become one, the open one first, else the newest.
  static bool migrate(SettingsStore settings, {DateTime? now}) {
    var changed = false;
    final legacy = settings.getJson(legacyItems);
    if (legacy != null) {
      final byId = <String, TodoItem>{};
      for (final item in TodoItem.listFromJson(legacy['items'])) {
        final id = stableId(item.chatId, item.title);
        final kept = byId[id];
        if (kept == null || _prefer(item, over: kept)) {
          byId[id] = item.withId(id);
        }
      }
      for (final item in byId.values) {
        if (settings.getString(itemPrefix + item.id) == null) {
          put(settings, item);
        }
      }
      settings.remove(legacyItems);
      changed = true;
    }
    changed = _forgetOldRemovals(settings, now: now) || changed;
    changed = _forgetLooseMarks(settings) || changed;
    changed = _backfillLog(settings) || changed;
    return _migrateExcluded(settings) || changed;
  }

  /// Drops the removal markers older than [removedKept].
  static bool _forgetOldRemovals(SettingsStore settings, {DateTime? now}) {
    final cutoff = (now ?? DateTime.now()).subtract(removedKept);
    final old = [
      for (final MapEntry(:key, :value) in settings.all().entries)
        if (key.startsWith(itemPrefix))
          if (removedAt(value) case final at? when at.isBefore(cutoff)) key,
    ];
    old.forEach(settings.remove);
    return old.isNotEmpty;
  }

  /// Drops the marks of to-dos that are gone: a build that does not know the
  /// marks deletes a to-do without them.
  static bool _forgetLooseMarks(SettingsStore settings) {
    final all = settings.all();
    final loose = [
      for (final key in all.keys)
        for (final prefix in markPrefixes)
          if (key.startsWith(prefix))
            if (all[itemPrefix + key.substring(prefix.length)] case final row
                when row == null || removedAt(row) != null)
              key,
    ];
    loose.forEach(settings.remove);
    return loose.isNotEmpty;
  }

  static bool _migrateExcluded(SettingsStore settings) {
    var changed = false;
    final chats = settings.getJson(legacyExcluded)?['chats'];
    if (chats is List) {
      for (final chat in chats.whereType<String>()) {
        if (settings.getString(excludedPrefix + chat) == null) {
          settings.setString(excludedPrefix + chat, 'true');
          changed = true;
        }
      }
    }
    return changed;
  }

  static bool _prefer(TodoItem item, {required TodoItem over}) {
    if (item.done != over.done) return !item.done;
    return item.createdAt.isAfter(over.createdAt);
  }
}
