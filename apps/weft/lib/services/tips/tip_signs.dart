import 'dart:math' as math;

import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart' show isAwaitingReply;
import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

import '../status/status_feed.dart' show isStatusBroadcastChat;

/// What speaks for a tip: a few counts of what the user does, on this device
/// only. Days, times and numbers — no names, no words, and the chats archived
/// or marked unread only by their ids.
class TipSigns {
  const TipSigns(this._settings, this._clock);

  final SettingsStore _settings;
  final DateTime Function() _clock;

  /// How far back nights and voice messages count.
  static const Duration window = Duration(days: 14);
  static const int nightsNeeded = 3;
  static const int voicesNeeded = 5;

  static const int unansweredNeeded = 3;

  /// Unanswered for a day, but not so long that nobody waits any more.
  static const Duration unansweredAfter = Duration(days: 1);
  static const Duration unansweredUntil = Duration(days: 14);

  /// The first time and twice again.
  static const int archivedNeeded = 3;
  static const int unreadNeeded = 3;
  static const int searchesNeeded = 3;
  static const int widgetDays = 7;
  static const int lockDays = 10;

  List<int> _ints(String key) {
    final list = _settings.getJson(key)?['at'];
    return list is List ? list.whereType<int>().toList() : const [];
  }

  /// Adds [found] to the times under [key]; writes only when that changes it.
  void _addTimes(String key, Set<int> found) {
    if (found.isEmpty) return;
    final before = _ints(key);
    if (found.every(before.contains)) return;
    final since = _clock().subtract(window).millisecondsSinceEpoch;
    final all = {...before, ...found}.where((ms) => ms >= since).toList()
      ..sort();
    _settings.setJson(key, {'at': all.sublist(math.max(0, all.length - 30))});
  }

  int _recent(String key) {
    final since = _clock().subtract(window).millisecondsSinceEpoch;
    return _ints(key).where((ms) => ms >= since).length;
  }

  /// Reads the last message of every chat. Cheap on a tick that brings
  /// nothing new, which is almost every one.
  void onChats(List<Chat> chats) {
    final since = _clock().subtract(window);
    final nights = <int>{};
    final voices = <int>{};
    for (final chat in chats) {
      final last = chat.lastMessage;
      if (last == null ||
          last.isOwn ||
          last.isBridgeNotice ||
          last.isNetworkNotice ||
          chat.archived ||
          isStatusBroadcastChat(chat) ||
          !last.timestamp.isAfter(since)) {
        continue;
      }
      if (last.kind == MessageKind.voice) {
        voices.add(last.timestamp.millisecondsSinceEpoch);
      }
      if (chat.muted || last.kind == MessageKind.event) continue;
      final at = last.timestamp.toLocal();
      if (at.hour >= 23 || at.hour < 6) {
        // The evening it belongs to.
        final evening = at.subtract(const Duration(hours: 6));
        nights.add(
          DateTime(
            evening.year,
            evening.month,
            evening.day,
            12,
          ).millisecondsSinceEpoch,
        );
      }
    }
    _addTimes(WeftSettings.tipSignNights, nights);
    _addTimes(WeftSettings.tipSignVoices, voices);
  }

  bool get wokenAtNight => _recent(WeftSettings.tipSignNights) >= nightsNeeded;
  bool get manyVoiceMessages =>
      _recent(WeftSettings.tipSignVoices) >= voicesNeeded;

  /// Direct chats read and left without an answer for a day.
  bool leftUnanswered(List<Chat> chats) {
    final now = _clock();
    return chats.where((chat) {
          if (chat.isGroup || chat.archived || !isAwaitingReply(chat)) {
            return false;
          }
          final age = now.difference(chat.lastMessage!.timestamp);
          return age >= unansweredAfter && age < unansweredUntil;
        }).length >=
        unansweredNeeded;
  }

  Map<String, int> get _archived => {
    for (final MapEntry(:key, :value)
        in (_settings.getJson(WeftSettings.tipSignArchived) ?? const {})
            .entries)
      if (value is int) key: value,
  };

  /// The user put [chatId] into the archive.
  void archived(String chatId) {
    final counts = _archived;
    if ((counts[chatId] ?? 0) >= archivedNeeded) return;
    counts[chatId] = (counts[chatId] ?? 0) + 1;
    // Whoever tidies up hundreds of chats is not somebody whose chats come
    // back: only the last ones can still become one.
    while (counts.length > 100) {
      counts.remove(counts.keys.first);
    }
    _settings.setJson(WeftSettings.tipSignArchived, counts);
  }

  bool get archivedAgain => _archived.values.any((n) => n >= archivedNeeded);

  /// The user marked [chatId] unread by hand, to come back to it.
  void markedUnread(String chatId) {
    final ids = _unread;
    if (ids.length >= unreadNeeded || !ids.add(chatId)) return;
    _settings.setJson(WeftSettings.tipSignUnread, {'chats': ids.toList()});
  }

  Set<String> get _unread {
    final list = _settings.getJson(WeftSettings.tipSignUnread)?['chats'];
    return list is List ? list.whereType<String>().toSet() : <String>{};
  }

  bool get marksUnread => _unread.length >= unreadNeeded;

  /// A search found nothing at all.
  void searchedInVain() {
    final before = _settings.getInt(WeftSettings.tipSignSearches) ?? 0;
    if (before >= searchesNeeded) return;
    _settings.setInt(WeftSettings.tipSignSearches, before + 1);
  }

  bool get searchesInVain =>
      (_settings.getInt(WeftSettings.tipSignSearches) ?? 0) >= searchesNeeded;
}
