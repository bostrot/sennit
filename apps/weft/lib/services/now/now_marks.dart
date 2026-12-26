import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

/// What the user said about someone waiting, on the start tab.
enum NowMarkKind {
  /// Ask again later: until [NowMark.until].
  later('later'),

  /// Needs no answer: until they write again.
  noAnswer('no_answer');

  const NowMarkKind(this.id);

  /// Stored, so it never changes once shipped.
  final String id;
}

/// One chat put off or put away on the start tab.
///
/// About one message, not the chat: the next thing they write is asked about
/// again. Nothing else changes for the chat, which stays where it is in the
/// list and keeps its notifications. That is what a snooze is for.
@immutable
class NowMark {
  const NowMark({
    required this.kind,
    required this.eventId,
    required this.sentAt,
    this.until,
  });

  final NowMarkKind kind;

  /// The message it is about, and when that was sent.
  final String eventId;
  final DateTime sentAt;

  /// When a [NowMarkKind.later] is over.
  final DateTime? until;

  /// Whether it still stands for [message] at [now]. By time as well as by
  /// id: when the message is deleted, the one before it is not news.
  bool holds(WeftMessage message, DateTime now) =>
      (message.eventId == eventId || !message.timestamp.isAfter(sentAt)) &&
      (kind == NowMarkKind.noAnswer || (until?.isAfter(now) ?? false));

  /// Whether it can say nothing any more, whatever is in the chat: its time
  /// is over, or the message is older than anything that is asked about.
  bool isSpent(DateTime now) => switch (kind) {
    NowMarkKind.later => !(until?.isAfter(now) ?? false),
    NowMarkKind.noAnswer => now.difference(sentAt) > kNowMarkKept,
  };

  /// Of two answers to one question, the one that counts, whichever device
  /// it is asked on: the one about the newer message; about the same message,
  /// "no answer needed" before "later", and the later "later".
  static NowMark stronger(NowMark a, NowMark b) {
    int compare(int Function(NowMark mark) of) => of(a).compareTo(of(b));
    for (final order in [
      compare((m) => m.sentAt.millisecondsSinceEpoch),
      compare((m) => m.kind.index),
      compare((m) => m.until?.millisecondsSinceEpoch ?? 0),
      a.eventId.compareTo(b.eventId),
    ]) {
      if (order != 0) return order > 0 ? a : b;
    }
    return a;
  }

  Map<String, Object?> toJson() => {
    'kind': kind.id,
    'event': eventId,
    'sent': sentAt.millisecondsSinceEpoch,
    if (until != null) 'until': until!.millisecondsSinceEpoch,
  };

  /// Null for anything that is not a mark.
  static NowMark? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = NowMarkKind.values
        .where((k) => k.id == json['kind'])
        .firstOrNull;
    final event = json['event'];
    final sent = json['sent'];
    final until = json['until'];
    if (kind == null || event is! String || sent is! int) return null;
    return NowMark(
      kind: kind,
      eventId: event,
      sentAt: DateTime.fromMillisecondsSinceEpoch(sent, isUtc: true),
      until: until is int
          ? DateTime.fromMillisecondsSinceEpoch(until, isUtc: true)
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NowMark &&
      other.kind == kind &&
      other.eventId == eventId &&
      other.sentAt.isAtSameMomentAs(sentAt) &&
      other.until?.millisecondsSinceEpoch == until?.millisecondsSinceEpoch;

  @override
  int get hashCode => Object.hash(
    kind,
    eventId,
    sentAt.millisecondsSinceEpoch,
    until?.millisecondsSinceEpoch,
  );
}

/// How long after a message was sent "no answer needed" is remembered: a
/// week longer than the oldest question that is asked about.
const Duration kNowMarkKept = Duration(days: 21);

/// The longest anything is put off for, by "Leave out" on the page "Nobody
/// forgotten".
const Duration kNowLongestLater = Duration(days: 60);

/// Where the marks sit in the settings table: one row per question, with ids
/// and times and never a word of what was said.
///
/// Device sync carries them (`SyncPolicy`), so what is put off or put away on
/// one device is so on the others. Hence the names of the rows: the room of
/// the message, since a chat merged from several has another id on every
/// device. A question in a text message is an exception. Its room is a number
/// this phone gave it, which means somebody else on another ([isShared]).
///
/// A backup leaves them out (`kSettingPrefixesExcludedFromBackup`): an old
/// one has nothing to say about today's questions.
abstract final class NowMarkStore {
  static const String prefix = 'now.mark.';

  static Map<String, NowMark> read(SettingsStore settings) => {
    for (final MapEntry(:key, :value) in settings.all().entries)
      if (key.startsWith(prefix)) key.substring(prefix.length): ?decode(value),
  };

  static void put(SettingsStore settings, String id, NowMark mark) =>
      settings.setString('$prefix$id', jsonEncode(mark.toJson()));

  static void remove(SettingsStore settings, String id) =>
      settings.remove('$prefix$id');

  /// What a mark about [chat] is kept under: [about] and a room of it, that
  /// of the message where it is about one, else one every device picks.
  static String idFor(Chat chat, {String about = '', bool message = true}) {
    final last = message ? chat.lastMessage?.roomId : null;
    if (last != null && chat.roomIds.contains(last)) return '$about$last';
    final rooms = [...chat.roomIds.where(_isRoom)]..sort();
    return '$about${rooms.firstOrNull ?? chat.id}';
  }

  /// The mark about [chat] in [marks], under whichever of its rooms: another
  /// device may have merged it differently.
  static NowMark? find(
    Map<String, NowMark> marks,
    Chat chat, {
    String about = '',
  }) {
    if (marks.isEmpty) return null;
    NowMark? found;
    for (final id in {chat.id, ...chat.roomIds}) {
      final mark = marks['$about$id'];
      if (mark == null) continue;
      found = found == null ? mark : NowMark.stronger(found, mark);
    }
    return found;
  }

  /// Whether the row [key] means the same on every device.
  static bool isShared(String key) {
    final id = key.substring(prefix.length);
    final slash = id.indexOf('/');
    return id.startsWith('todo/') || _isRoom(id.substring(slash + 1));
  }

  static bool _isRoom(String id) => id.startsWith('!');

  /// Whether the stored [value], or with null its removal [removedAt], is
  /// over for good. A removal is kept as long as a device that was off could
  /// still have what was removed.
  static bool isOver(String? value, DateTime now, {DateTime? removedAt}) =>
      value == null
      ? removedAt != null &&
            now.difference(removedAt) >
                kNowLongestLater + const Duration(days: 1)
      : decode(value)?.isSpent(now) ?? false;

  /// Two devices' rows for one question, answered on both since they last
  /// heard of each other: an answer beats an undo, and [NowMark.stronger]
  /// decides between two.
  static String? merge({String? base, String? mine, String? theirs}) {
    final a = mine == null ? null : decode(mine);
    final b = theirs == null ? null : decode(theirs);
    if (a == null) return b == null ? mine ?? theirs : theirs;
    if (b == null) return mine;
    return identical(NowMark.stronger(a, b), a) ? mine : theirs;
  }

  /// Drops the marks that are over, and moves those under the id a merged
  /// chat has on this device alone, as builds before the marks were synced
  /// kept them, to one every device knows. Returns whether anything changed.
  static bool tidy(SettingsStore settings, Iterable<Chat> chats, DateTime now) {
    var changed = false;
    Map<String, Chat>? merged;
    for (final MapEntry(key: id, value: mark) in read(settings).entries) {
      if (mark.isSpent(now)) {
        remove(settings, id);
        changed = true;
        continue;
      }
      final at = id.lastIndexOf('/') + 1;
      if (!id.startsWith('merged:', at)) continue;
      merged ??= {for (final chat in chats) chat.id: chat};
      final chat = merged[id.substring(at)];
      if (chat == null) continue;
      final to = idFor(
        chat,
        about: id.substring(0, at),
        message: chat.lastMessage?.eventId == mark.eventId,
      );
      if (to == id) continue;
      final there = decode(settings.getString('$prefix$to') ?? '');
      put(settings, to, there == null ? mark : NowMark.stronger(mark, there));
      remove(settings, id);
      changed = true;
    }
    return changed;
  }

  static NowMark? decode(String raw) {
    try {
      return NowMark.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }
}
