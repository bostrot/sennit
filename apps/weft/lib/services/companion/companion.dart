import 'package:flutter/foundation.dart';

import 'companion_tools.dart' show CompanionSendCard;

/// The AI companion: a chat with an AI that has a personality of its own,
/// for people who would like some company, and that writes first now and
/// then when the user wants it to.
///
/// This file is the part without Flutter or a model in it: what the user
/// chose, what was said, what is remembered, and when the companion may
/// write next. Everything is kept under [kCompanionPrefix], which
/// `SyncPolicy` does not list: it stays on this device and in the user's
/// encrypted backups.

/// The settings prefix of everything the companion keeps. Not a synced
/// prefix, and not sent to Sennit Web: the conversation and the memory stay on
/// this device and in the user's encrypted backups.
const String kCompanionPrefix = 'companion.';

/// Where the switch is stored. Off until the user turns it on — unlike the
/// other AI features, which start on once an AI is connected.
const String kCompanionEnabledKey = 'companion.enabled';

/// Where [CompanionSettings] are stored.
const String kCompanionSettingsKey = 'companion.settings';

/// Where the conversation is stored.
const String kCompanionConversationKey = 'companion.conversation';

/// Where the remembered notes are stored.
const String kCompanionMemoryKey = 'companion.memory';

/// Where what the user typed and did not send is stored. Here and not with
/// the chats' drafts, which device sync carries.
const String kCompanionDraftKey = 'companion.draft';

/// When the user last deleted a message, so that deleting the newest one does
/// not make the next reach-out due at once.
const String kCompanionDeletedKey = 'companion.deleted_at';

/// When the user last looked at the conversation, for the inbox row.
const String kCompanionReadKey = 'companion.read_at';

/// How many messages are kept. Older ones go first; what matters from them
/// is in the memory.
const int kCompanionMaxMessages = 400;

/// How many notes are kept.
const int kCompanionMaxNotes = 60;

/// The longest a single note may be.
const int kCompanionMaxNoteChars = 200;

/// The longest a custom personality may be.
const int kCompanionMaxPersonalityChars = 500;

/// The longest name.
const int kCompanionMaxNameChars = 40;

/// A personality to pick, or [custom] for the user's own description.
enum CompanionPersonality {
  warm('warm'),
  cheerful('cheerful'),
  calm('calm'),
  curious('curious'),
  custom('custom');

  const CompanionPersonality(this.id);

  final String id;

  static CompanionPersonality fromId(Object? id) {
    for (final p in values) {
      if (p.id == id) return p;
    }
    return warm;
  }

  /// What the prompt says about it, in English like the rest of the prompt.
  String get promptDescription => switch (this) {
    warm =>
      'warm, kind and caring, like a good friend who really listens and '
          'remembers',
    cheerful =>
      'cheerful and light-hearted, with gentle humour, good at lifting the '
          'mood without brushing feelings aside',
    calm =>
      'calm, patient and reassuring, unhurried, someone it is easy to open '
          'up to',
    curious =>
      'curious and thoughtful, interested in stories, ideas, memories and '
          'the small things of the day',
    custom => '',
  };
}

/// How often the companion writes first.
enum CompanionFrequency {
  /// Only when the user writes.
  never('never', Duration.zero, Duration.zero),

  /// About once a week.
  rarely('rarely', Duration(days: 6), Duration(days: 2)),

  /// Every two or three days.
  fewTimesAWeek('few', Duration(days: 2), Duration(hours: 20)),

  /// About once a day.
  daily('daily', Duration(hours: 20), Duration(hours: 6));

  const CompanionFrequency(this.id, this.gap, this.spread);

  final String id;

  /// The least time after the last message before the companion writes.
  final Duration gap;

  /// How much later than [gap] it may be, so it does not write at the same
  /// minute every time.
  final Duration spread;

  static CompanionFrequency fromId(Object? id) {
    for (final f in values) {
      if (f.id == id) return f;
    }
    return fewTimesAWeek;
  }
}

/// What the user chose for the companion. The switch itself is
/// [kCompanionEnabledKey], an AI feature switch like the others.
@immutable
class CompanionSettings {
  const CompanionSettings({
    this.name = '',
    this.personality = CompanionPersonality.warm,
    this.customPersonality = '',
    this.frequency = CompanionFrequency.fewTimesAWeek,
    this.quietStart = 21 * 60,
    this.quietEnd = 9 * 60,
  });

  factory CompanionSettings.fromJson(Map<String, Object?>? json) {
    if (json == null) return const CompanionSettings();
    int minute(Object? value, int fallback) =>
        value is int && value >= 0 && value < 24 * 60 ? value : fallback;
    return CompanionSettings(
      name: (json['name'] as String? ?? '').trim(),
      personality: CompanionPersonality.fromId(json['personality']),
      customPersonality: (json['custom'] as String? ?? '').trim(),
      frequency: CompanionFrequency.fromId(json['frequency']),
      quietStart: minute(json['quiet_start'], 21 * 60),
      quietEnd: minute(json['quiet_end'], 9 * 60),
    );
  }

  /// What the user named it; empty for the catalogue's default name.
  final String name;

  final CompanionPersonality personality;

  /// The user's own description, for [CompanionPersonality.custom].
  final String customPersonality;

  final CompanionFrequency frequency;

  /// When the quiet hours start and end, as minutes of the local day. The
  /// same minute twice means no quiet hours; a start after the end runs past
  /// midnight.
  final int quietStart;
  final int quietEnd;

  /// [name], or [fallback] when the user gave none.
  String nameOr(String fallback) => name.isEmpty ? fallback : name;

  /// The personality as the prompt describes it.
  String get personalityDescription {
    if (personality == CompanionPersonality.custom &&
        customPersonality.isNotEmpty) {
      return customPersonality;
    }
    final preset = personality == CompanionPersonality.custom
        ? CompanionPersonality.warm
        : personality;
    return preset.promptDescription;
  }

  CompanionSettings copyWith({
    String? name,
    CompanionPersonality? personality,
    String? customPersonality,
    CompanionFrequency? frequency,
    int? quietStart,
    int? quietEnd,
  }) => CompanionSettings(
    name: name ?? this.name,
    personality: personality ?? this.personality,
    customPersonality: customPersonality ?? this.customPersonality,
    frequency: frequency ?? this.frequency,
    quietStart: quietStart ?? this.quietStart,
    quietEnd: quietEnd ?? this.quietEnd,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'personality': personality.id,
    'custom': customPersonality,
    'frequency': frequency.id,
    'quiet_start': quietStart,
    'quiet_end': quietEnd,
  };

  @override
  bool operator ==(Object other) =>
      other is CompanionSettings &&
      other.name == name &&
      other.personality == personality &&
      other.customPersonality == customPersonality &&
      other.frequency == frequency &&
      other.quietStart == quietStart &&
      other.quietEnd == quietEnd;

  @override
  int get hashCode => Object.hash(
    name,
    personality,
    customPersonality,
    frequency,
    quietStart,
    quietEnd,
  );
}

/// What a line of the conversation is.
enum CompanionMessageKind {
  /// Words, from either side.
  text,

  /// The first message: the companion saying it is an AI.
  intro,

  /// The crisis lines for the user's country, shown whenever a message reads
  /// like a crisis — whether or not the model noticed.
  crisisResources,

  /// A message to somebody else: [CompanionMessage.card].
  sendCard,

  /// A setting of Sennit's that was changed, waits for the user's yes, or is
  /// only theirs to change: [CompanionMessage.setting].
  settingCard;

  /// Whether it is something the app put there, and nobody said.
  bool get isCard => switch (this) {
    crisisResources || sendCard || settingCard => true,
    text || intro => false,
  };
}

/// What a message looks like that holds more than its writer's own words:
/// several lines, code, a quote of more than a name, "Anna: ...", or more
/// than one writes by hand.
final RegExp _pasted = RegExp(
  r'\S\s*[\n\r\v\f\u0085\u2028\u2029]\s*\S|^\s*>|```|'
  '["“”„‟«»「」『』‹›]'
  r'(?:(?:[^\s"“”„‟«»「」『』‹›]+\s+){2}[^\s"“”„‟«»「」『』‹›]|'
  r'[^\s"“”„‟«»「」『』‹›][^"“”„‟«»「」『』‹›]{20})|'
  r'[:：]\s+\p{L}|：',
  unicode: true,
);

/// Whether [text], which the user sent, may have words of others in it. A
/// yes too many costs a tap.
bool mayHoldPasted(String text) => text.length > 240 || _pasted.hasMatch(text);

/// One line of the conversation.
@immutable
class CompanionMessage {
  const CompanionMessage({
    required this.id,
    required this.fromCompanion,
    required this.text,
    required this.at,
    this.kind = CompanionMessageKind.text,
    this.reachOut = false,
    this.fromSennit = false,
    this.fromOthers = false,
    this.replyTo,
    this.card,
    this.setting,
  });

  static CompanionMessage? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final at = json['at'];
    if (id is! String || at is! int) return null;
    var kind = CompanionMessageKind.text;
    for (final k in CompanionMessageKind.values) {
      if (k.name == json['kind']) kind = k;
    }
    final card = CompanionSendCard.fromJson(json['card']);
    if (kind == CompanionMessageKind.sendCard && card == null) return null;
    final setting = switch (json['setting']) {
      final String id => id,
      _ => null,
    };
    if (kind == CompanionMessageKind.settingCard && setting == null) {
      return null;
    }
    return CompanionMessage(
      id: id,
      fromCompanion: json['ai'] == true,
      text: json['text'] as String? ?? '',
      at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      kind: kind,
      reachOut: json['reach_out'] == true,
      // Anything but a plain no is a yes: then it asks once too often.
      fromSennit: (json['from_sennit'] ?? false) != false,
      // An answer without the mark is from before there was one.
      fromOthers:
          (json['from_others'] ??
              (json['ai'] == true && kind == CompanionMessageKind.text)) !=
          false,
      replyTo: switch (json['reply_to']) {
        final String id => id,
        _ => null,
      },
      card: card,
      setting: setting,
    );
  }

  final String id;

  /// Written by the companion rather than the user.
  final bool fromCompanion;
  final String text;

  /// When it was written — for a prepared reach-out, when it is delivered,
  /// which may still be ahead.
  final DateTime at;
  final CompanionMessageKind kind;

  /// Written by the companion on its own, not in answer to the user.
  final bool reachOut;

  /// Written by a model that had something of the user's from Sennit in
  /// front of it: what a tool read, or an earlier message of this kind.
  final bool fromSennit;

  /// Written by a model that had something in front of it that neither the
  /// user nor the app wrote: what another server told, a text the user
  /// pasted, or an earlier message of this kind. [fromSennit] says it of
  /// what is in Sennit.
  final bool fromOthers;

  /// Whether a model given this line is given words of others with it.
  bool get holdsOthersText =>
      fromOthers || holdsSennitData || !fromCompanion && mayHoldPasted(text);

  /// Whether a model given this line is given something from Sennit. A card
  /// names a chat, and its words may come from another one.
  bool get holdsSennitData => fromSennit || card != null;

  /// The id of the message this one answers, when the user picked one.
  final String? replyTo;

  /// Who [text] is for and where it stands, on a
  /// [CompanionMessageKind.sendCard].
  final CompanionSendCard? card;

  /// The id of the change this line shows, on a
  /// [CompanionMessageKind.settingCard]. What it is about is kept with the
  /// changes, on this device only.
  final String? setting;

  Map<String, Object?> toJson() => {
    'id': id,
    'ai': fromCompanion,
    'text': text,
    'at': at.toUtc().millisecondsSinceEpoch,
    if (kind != CompanionMessageKind.text) 'kind': kind.name,
    if (reachOut) 'reach_out': true,
    if (fromSennit) 'from_sennit': true,
    if (fromOthers || fromCompanion && kind == CompanionMessageKind.text)
      'from_others': fromOthers,
    'reply_to': ?replyTo,
    'card': ?card?.toJson(),
    'setting': ?setting,
  };

  @override
  bool operator ==(Object other) =>
      other is CompanionMessage &&
      other.id == id &&
      other.fromCompanion == fromCompanion &&
      other.text == text &&
      other.at == at &&
      other.kind == kind &&
      other.reachOut == reachOut &&
      other.fromSennit == fromSennit &&
      other.fromOthers == fromOthers &&
      other.replyTo == replyTo &&
      other.card == card &&
      other.setting == setting;

  @override
  int get hashCode => Object.hash(
    id,
    fromCompanion,
    text,
    at,
    kind,
    reachOut,
    fromSennit,
    fromOthers,
    replyTo,
    card,
    setting,
  );
}

/// One thing the companion remembers about the user.
@immutable
class CompanionNote {
  const CompanionNote({
    required this.id,
    required this.text,
    required this.at,
    this.fromSennit = false,
    this.fromOthers = false,
  });

  static CompanionNote? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final text = json['text'];
    final at = json['at'];
    if (id is! String || text is! String || at is! int) return null;
    return CompanionNote(
      id: id,
      text: text,
      at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      fromSennit: (json['from_sennit'] ?? false) != false,
      fromOthers: (json['from_others'] ?? false) != false,
    );
  }

  final String id;
  final String text;
  final DateTime at;

  /// See [CompanionMessage.fromSennit].
  final bool fromSennit;

  /// See [CompanionMessage.fromOthers].
  final bool fromOthers;

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'at': at.toUtc().millisecondsSinceEpoch,
    if (fromSennit) 'from_sennit': true,
    if (fromOthers) 'from_others': true,
  };

  @override
  bool operator ==(Object other) =>
      other is CompanionNote &&
      other.id == id &&
      other.text == text &&
      other.at == at &&
      other.fromSennit == fromSennit &&
      other.fromOthers == fromOthers;

  @override
  int get hashCode => Object.hash(id, text, at, fromSennit, fromOthers);
}

/// The offset from UTC of the user's clock at an instant.
typedef UtcOffsetAt = Duration Function(DateTime instant);

/// The device's own time zone.
Duration systemUtcOffsetAt(DateTime instant) =>
    instant.toLocal().timeZoneOffset;

/// The minute of the local day [instant] falls on in a zone with [offsetAt].
int localMinuteOfDay(DateTime instant, UtcOffsetAt offsetAt) {
  final wall = instant.toUtc().add(offsetAt(instant));
  return wall.hour * 60 + wall.minute;
}

/// Whether [minute] of the day is inside the quiet hours from [start] to
/// [end]. The same minute twice means there are none; a start after the end
/// runs past midnight.
bool inQuietHours(int minute, int start, int end) {
  if (start == end) return false;
  if (start < end) return minute >= start && minute < end;
  return minute >= start || minute < end;
}

/// How many of the companion's own reach-outs are waiting for an answer: the
/// run of them at the end, after the user last wrote.
int unansweredReachOuts(List<CompanionMessage> conversation) {
  var count = 0;
  for (final message in conversation.reversed) {
    if (!message.fromCompanion) break;
    if (message.reachOut) count++;
  }
  return count;
}

/// After this many reach-outs without an answer the companion stops writing
/// first until the user writes again. It never chases.
const int kCompanionMaxUnanswered = 2;

/// When the companion may write first next, or null when it may not at all:
/// switched off, set to only answer, or [kCompanionMaxUnanswered] messages
/// already waiting for an answer.
///
/// Counted from the newest message either side wrote, [settings]'
/// [CompanionFrequency.gap] plus part of its spread, chosen from that
/// message's time so the plan is the same on every run. Each unanswered
/// reach-out doubles the wait. A time inside the quiet hours — in the user's
/// time zone, [offsetAt] — moves to their end.
DateTime? nextReachOut({
  required bool enabled,
  required CompanionSettings settings,
  required List<CompanionMessage> conversation,
  required DateTime since,
  UtcOffsetAt offsetAt = systemUtcOffsetAt,
}) {
  if (!enabled) return null;
  final frequency = settings.frequency;
  if (frequency == CompanionFrequency.never) return null;
  final unanswered = unansweredReachOuts(conversation);
  if (unanswered >= kCompanionMaxUnanswered) return null;
  var base = since.toUtc();
  for (final message in conversation) {
    if (message.at.isAfter(base)) base = message.at.toUtc();
  }
  final seed = base.millisecondsSinceEpoch ~/ 1000;
  final spreadMinutes = frequency.spread.inMinutes;
  final jitter = spreadMinutes == 0
      ? 0
      : (seed * 2654435761 % 0x100000000) % spreadMinutes;
  final at = base
      .add(frequency.gap * (1 << unanswered))
      .add(Duration(minutes: jitter));
  return outOfQuietHours(at, settings, offsetAt);
}

/// [at], or the end of the quiet hours it falls into: that minute of the
/// local day, on the user's clock in the zone [offsetAt] describes — which
/// may have changed overnight.
DateTime outOfQuietHours(
  DateTime at,
  CompanionSettings settings,
  UtcOffsetAt offsetAt,
) {
  final instant = at.toUtc();
  final minute = localMinuteOfDay(instant, offsetAt);
  if (!inQuietHours(minute, settings.quietStart, settings.quietEnd)) {
    return instant;
  }
  // The wall clock, as a UTC value: its fields are the local time.
  final wall = instant.add(offsetAt(instant));
  var end = DateTime.utc(
    wall.year,
    wall.month,
    wall.day,
  ).add(Duration(minutes: settings.quietEnd));
  if (!end.isAfter(wall)) {
    end = DateTime.utc(
      wall.year,
      wall.month,
      wall.day + 1,
    ).add(Duration(minutes: settings.quietEnd));
  }
  // The instant the wall clock shows [end]: the offset there, found from a
  // first guess with the offset now.
  var result = end.subtract(offsetAt(instant));
  result = end.subtract(offsetAt(result));
  return result;
}

/// Whether the companion may write first at [now]: [nextReachOut] has come,
/// and [now] is not inside the quiet hours.
bool reachOutDue({
  required bool enabled,
  required CompanionSettings settings,
  required List<CompanionMessage> conversation,
  required DateTime since,
  required DateTime now,
  UtcOffsetAt offsetAt = systemUtcOffsetAt,
}) {
  final next = nextReachOut(
    enabled: enabled,
    settings: settings,
    conversation: conversation,
    since: since,
    offsetAt: offsetAt,
  );
  if (next == null || now.isBefore(next)) return false;
  return !inQuietHours(
    localMinuteOfDay(now, offsetAt),
    settings.quietStart,
    settings.quietEnd,
  );
}

/// The least time the companion shows as typing before an answer of [text]
/// appears, counted from when the user sent their message: a second for a
/// word or two, three at most. A model that took longer adds nothing.
Duration companionTypingTime(String text) =>
    Duration(milliseconds: (1000 + 12 * text.length).clamp(1000, 3000));

/// A model's answer, with the parts the app reads taken out.
///
/// `fromSennit` and `fromOthers` are [CompanionMessage.fromSennit] and
/// [CompanionMessage.fromOthers]; whoever asked the model sets them.
typedef CompanionAnswer = ({
  String text,
  List<String> remember,
  bool crisis,
  bool fromSennit,
  bool fromOthers,
});

final RegExp _rememberTag = RegExp(
  r'<remember>\s*([\s\S]*?)\s*(?:</remember>|$)',
  caseSensitive: false,
);
final RegExp _crisisTag = RegExp(r'<\s*crisis\s*/?\s*>', caseSensitive: false);
final RegExp _thinking = RegExp(
  r'<think>[\s\S]*?</think>',
  caseSensitive: false,
);

/// Reads the model's [raw] answer: the words for the user, the facts it
/// asked to remember (`<remember>…</remember>`) and whether it marked the
/// message as a crisis (`<crisis/>`).
CompanionAnswer parseCompanionAnswer(
  String raw, {
  bool fromSennit = false,
  bool fromOthers = false,
}) {
  var text = raw.replaceAll(_thinking, '');
  final remember = <String>[
    for (final m in _rememberTag.allMatches(text))
      if (m[1]!.trim().isNotEmpty)
        m[1]!.trim().length > kCompanionMaxNoteChars
            ? m[1]!.trim().substring(0, kCompanionMaxNoteChars)
            : m[1]!.trim(),
  ];
  final crisis = _crisisTag.hasMatch(text);
  text = text
      .replaceAll(_rememberTag, '')
      .replaceAll(_crisisTag, '')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
  return (
    text: text,
    remember: remember,
    crisis: crisis,
    fromSennit: fromSennit,
    fromOthers: fromOthers,
  );
}

/// [notes] with [added] after them, without repeats, the oldest dropped
/// beyond [kCompanionMaxNotes].
List<CompanionNote> rememberNotes(
  List<CompanionNote> notes,
  List<String> added, {
  required DateTime now,
  required String Function() newId,
  bool fromSennit = false,
  bool fromOthers = false,
}) {
  final known = {for (final n in notes) n.text.toLowerCase()};
  final next = [...notes];
  for (final text in added) {
    if (!known.add(text.toLowerCase())) continue;
    next.add(
      CompanionNote(
        id: newId(),
        text: text,
        at: now,
        fromSennit: fromSennit,
        fromOthers: fromOthers,
      ),
    );
  }
  return next.length > kCompanionMaxNotes
      ? next.sublist(next.length - kCompanionMaxNotes)
      : next;
}
