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

/// Where the marks sit in the settings table: one row per chat, with ids and
/// times and never a word of what was said.
///
/// What the user put off here stays on this device: `now.` is not one of the
/// prefixes device sync carries, and a backup and Sennit Web leave it out
/// (`kSettingPrefixesExcludedFromBackup`).
abstract final class NowMarkStore {
  static const String prefix = 'now.mark.';

  static Map<String, NowMark> read(SettingsStore settings) => {
    for (final MapEntry(:key, :value) in settings.all().entries)
      if (key.startsWith(prefix)) key.substring(prefix.length): ?_decode(value),
  };

  static void put(SettingsStore settings, String chatId, NowMark mark) =>
      settings.setString('$prefix$chatId', jsonEncode(mark.toJson()));

  static void remove(SettingsStore settings, String chatId) =>
      settings.remove('$prefix$chatId');

  /// Drops the marks that no longer say anything: over, or about a message
  /// that has been followed by another. A chat that is not in [chats] keeps
  /// its own, since the list may not have loaded all of them yet, unless its
  /// time is over.
  static void prune(
    SettingsStore settings,
    Iterable<Chat> chats,
    DateTime now,
  ) {
    final last = {for (final chat in chats) chat.id: chat.lastMessage};
    for (final MapEntry(key: id, value: mark) in read(settings).entries) {
      final over = switch (last[id]) {
        final message? => !mark.holds(message, now),
        _ => !(mark.until?.isAfter(now) ?? true),
      };
      if (over) remove(settings, id);
    }
  }

  static NowMark? _decode(String raw) {
    try {
      return NowMark.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }
}
