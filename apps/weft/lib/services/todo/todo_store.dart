import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:weft_store/weft_store.dart';

import 'todo_item.dart';

/// Where the to-do list sits in the settings table.
///
/// One row per entry and one per excluded chat, so device sync weighs each on
/// its own: a tick on the phone and an edit to another entry on the desktop
/// both survive, and a deleted entry stays deleted (sync keeps its removal).
abstract final class TodoStore {
  /// `todo.item.<id>` → [TodoItem.toJson].
  static const String itemPrefix = 'todo.item.';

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

  /// Every entry, newest first.
  static List<TodoItem> read(SettingsStore settings) {
    final items = <TodoItem>[];
    for (final MapEntry(:key, :value) in settings.all().entries) {
      if (!key.startsWith(itemPrefix)) continue;
      final item = decode(key.substring(itemPrefix.length), value);
      if (item != null) items.add(item);
    }
    return items..sort(newestFirst);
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

  static void put(SettingsStore settings, TodoItem item) =>
      settings.setString(itemPrefix + item.id, jsonEncode(item.toJson()));

  static void remove(SettingsStore settings, String id) =>
      settings.remove(itemPrefix + id);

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
  /// An entry whose row already exists — synced in from another device that
  /// had the same entry — keeps that row. Two entries on this device with the
  /// same chat and title become one, the open one first, else the newest.
  static bool migrate(SettingsStore settings) {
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
    return _migrateExcluded(settings) || changed;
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
