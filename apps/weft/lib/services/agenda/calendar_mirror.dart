import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'ics_calendar.dart' show SharedCalendar;
import 'native_calendar.dart';

/// The name of Sennit's own calendar in the phone's calendar store — and, on
/// Android, of the local account that holds it. A product name, the same in
/// every language.
const kMirrorCalendarName = 'Sennit';

/// Its colour: Sennit's accent.
const kMirrorCalendarColor = '#6750A4';

/// One event the "Sennit" calendar should hold.
@immutable
class MirrorEntry {
  const MirrorEntry({
    required this.key,
    required this.title,
    required this.start,
    required this.end,
    this.allDay = false,
    this.location,
    this.tentative = false,
    this.reminders = const [],
  });

  /// Stable across runs: `invite:<uid>` or `ics:<uid>@<start>`. Written into
  /// the event's URL, see [mirrorLinkUrl].
  final String key;
  final String title;
  final DateTime start;

  /// Exclusive.
  final DateTime end;
  final bool allDay;
  final String? location;

  /// Not answered yet.
  final bool tentative;
  final List<Duration> reminders;

  DeviceEventDraft get draft => DeviceEventDraft(
    title: title,
    start: start,
    end: end,
    allDay: allDay,
    location: location,
    mirrorKey: key,
    tentative: tentative,
    reminders: reminders,
  );

  /// Everything written, as one string: what the calendar was last given for
  /// this entry. Reminders and the tentative mark cannot be read back the
  /// same way on every platform, so they are compared through this.
  String get signature => [
    title,
    start.toUtc().toIso8601String(),
    end.toUtc().toIso8601String(),
    allDay,
    location ?? '',
    tentative,
    for (final reminder in reminders) reminder.inMinutes,
  ].join('|');

  /// Whether [event] shows what this entry says, as far as it can be read.
  bool shownBy(DeviceEvent event) =>
      event.title == title &&
      event.allDay == allDay &&
      (allDay
          ? _sameDay(event.start, start) && _sameDay(event.end, end)
          : event.start.isAtSameMomentAs(start) &&
                event.end.isAtSameMomentAs(end)) &&
      (event.location ?? '') == (location ?? '');

  /// All-day rows come back at midnight in whichever zone the platform
  /// keeps them; only the date is theirs.
  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

/// What it takes to bring the "Sennit" calendar in line.
@immutable
class MirrorPlan {
  const MirrorPlan({
    this.creates = const [],
    this.updates = const [],
    this.deletes = const [],
  });

  final List<MirrorEntry> creates;
  final List<({String id, MirrorEntry entry})> updates;

  /// Event ids.
  final List<String> deletes;

  bool get isEmpty => creates.isEmpty && updates.isEmpty && deletes.isEmpty;
}

/// Compares what the "Sennit" calendar should hold, [desired], with what it
/// holds, [existing], and says what to write.
///
/// Rows are matched by the key in their URL. A key held twice — a sync cut
/// short between write and bookkeeping — keeps one row and loses the rest. A
/// row is rewritten when it no longer shows its entry, or when the entry
/// changed since [signatures] recorded it. Rows without a key were not made
/// by Sennit and are left alone; rows whose key [keep] holds stay even when
/// not desired, for a source that could not be read this time.
MirrorPlan planMirror({
  required Iterable<MirrorEntry> desired,
  required Iterable<DeviceEvent> existing,
  Map<String, String> signatures = const {},
  bool Function(String key)? keep,
}) {
  final wanted = <String, MirrorEntry>{};
  for (final entry in desired) {
    wanted.putIfAbsent(entry.key, () => entry);
  }

  final held = <String, DeviceEvent>{};
  final deletes = <String>[];
  for (final event in existing) {
    final key = event.mirrorKey;
    if (key == null) continue;
    if (held.containsKey(key)) {
      deletes.add(event.id);
    } else {
      held[key] = event;
    }
  }

  final creates = <MirrorEntry>[];
  final updates = <({String id, MirrorEntry entry})>[];
  for (final entry in wanted.values) {
    final event = held[entry.key];
    if (event == null) {
      creates.add(entry);
    } else if (!entry.shownBy(event) ||
        signatures[entry.key] != entry.signature) {
      updates.add((id: event.id, entry: entry));
    }
  }
  for (final MapEntry(:key, value: event) in held.entries) {
    if (wanted.containsKey(key) || (keep?.call(key) ?? false)) continue;
    deletes.add(event.id);
  }
  return MirrorPlan(creates: creates, updates: updates, deletes: deletes);
}

/// How turning the mirror on went.
enum MirrorOutcome {
  /// The calendar is there and filled.
  ready,

  /// No full calendar access: nothing was made.
  noAccess,

  /// No calendar store on this platform.
  unsupported,
}

/// Sennit's calendar in the phone's calendar store, for other apps to show:
/// launchers, widgets, the system calendar.
///
/// It carries the invitations Sennit has seen — tentative until answered —
/// and, when asked, the shared ICS calendars' events. One way only: Sennit
/// writes, and an edit made in another app is overwritten when its entry
/// changes. An invitation the user accepted lives in their own calendar
/// ([InviteCalendar]) and leaves this one, so it never shows twice; one they
/// declined, or the sender called off, goes too.
///
/// What it has seen is kept in [WeftSettings.calendarMirrorState], so a
/// [sync] after a restart, or from the background job, rebuilds the same
/// calendar without the chat history. The rest of Sennit reads the phone's
/// calendars without this one — see [WithoutOwnCalendar] — so nothing comes
/// back in.
class CalendarMirror {
  CalendarMirror({
    required NativeCalendar calendar,
    required SettingsStore settings,
    this.subscribed,
    this.subscribedLost,
    this.untitled = '—',
    DateTime Function()? now,
  }) : _calendar = calendar,
       _settings = settings,
       _now = now ?? DateTime.now;

  final NativeCalendar _calendar;
  final SettingsStore _settings;
  final DateTime Function() _now;

  /// The shared ICS calendars, when the user has any.
  final SharedCalendar? Function()? subscribed;

  /// Whether this device lost the shared calendars' links. None of them then
  /// is not "the user has none", and their events stay.
  final bool Function()? subscribedLost;

  /// The title of a shared event that has none; the calendar needs one.
  final String untitled;

  /// How many invitations are remembered; the oldest go first.
  static const maxInvites = 200;

  /// How far back the calendar is kept in step. Older rows are history and
  /// stay as they are.
  static const pastWindow = Duration(days: 30);

  /// How far ahead shared calendars are copied: their recurring events would
  /// otherwise fill years.
  static const subscribedHorizon = Duration(days: 90);

  /// How far ahead invitations are kept in step.
  static const inviteHorizon = Duration(days: 730);

  /// The alert before an invitation: what the system editor offers first.
  static const inviteReminder = Duration(minutes: 15);

  bool get enabled => _settings.getBool(WeftSettings.calendarMirror);

  bool get includesSubscribed =>
      _settings.getBool(WeftSettings.calendarMirrorSubscribed);

  /// The "Sennit" calendar's id, once made.
  String? get calendarId => _state['calendarId'] as String?;

  Map<String, Object?> get _state =>
      _settings.getJson(WeftSettings.calendarMirrorState) ?? const {};

  void _saveState(Map<String, Object?> state) =>
      _settings.setJson(WeftSettings.calendarMirrorState, state);

  Map<String, Map<String, Object?>> get _invites => {
    for (final MapEntry(:key, :value)
        in ((_state['invites'] as Map?) ?? const {}).entries)
      if (key is String && value is Map) key: Map<String, Object?>.from(value),
  };

  Map<String, String> get _signatures => {
    for (final MapEntry(:key, :value)
        in ((_state['sigs'] as Map?) ?? const {}).entries)
      if (key is String && value is String) key: value,
  };

  /// Calls made one after another: two syncs at once would both create the
  /// same rows.
  Future<void> _queue = Future.value();

  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _queue.then((_) => work());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Remembers [invite] — new, moved or called off — and syncs when on.
  /// Kept while off too, so turning it on shows what arrived before.
  Future<void> noteInvite(CalendarInvite invite) =>
      _note(invite.uid, _fieldsOf(invite));

  /// The user declined [invite]: it leaves the calendar and stays out when
  /// the sender moves it.
  Future<void> noteDeclined(CalendarInvite invite) =>
      _note(invite.uid, {..._fieldsOf(invite), 'd': true});

  static Map<String, Object?> _fieldsOf(CalendarInvite invite) => {
    't': invite.title,
    's': invite.start.toUtc().toIso8601String(),
    'e': ?invite.end?.toUtc().toIso8601String(),
    if (invite.cancelled) 'c': true,
  };

  Future<void> _note(String uid, Map<String, Object?> fields) {
    final invites = _invites;
    final merged = {...?invites.remove(uid), ...fields};
    if (merged['t'] == null) return Future.value(); // Never seen: no entry.
    invites[uid] = merged;
    final kept = invites.entries.toList();
    if (kept.length > maxInvites) kept.removeRange(0, kept.length - maxInvites);
    _saveState({..._state, 'invites': Map.fromEntries(kept)});
    return enabled ? sync() : Future.value();
  }

  /// Turns the mirror on: makes the "Sennit" calendar and fills it. Ask for
  /// access first; this does not.
  Future<MirrorOutcome> enable() => _serial(() async {
    if (!_calendar.supported) return MirrorOutcome.unsupported;
    if (!(await _calendar.access()).canRead) return MirrorOutcome.noAccess;
    _settings.setBool(WeftSettings.calendarMirror, value: true);
    await _ensureCalendar();
    await _sync();
    return MirrorOutcome.ready;
  });

  /// Turns the mirror off and, with [remove], takes the calendar and all its
  /// events off the phone. Without it the calendar stays as it was, no
  /// longer kept in step.
  Future<void> disable({bool remove = true}) => _serial(() async {
    _settings.setBool(WeftSettings.calendarMirror, value: false);
    final id = calendarId;
    if (!remove || id == null) return;
    try {
      if ((await _calendar.access()).canRead) {
        await _calendar.deleteCalendar(id);
      }
    } on Object catch (error) {
      debugPrint('weft: Sennit calendar not removed: $error');
    }
    final state = {..._state}
      ..remove('calendarId')
      ..remove('sigs');
    _saveState(state);
  });

  /// Brings the calendar in line with what Sennit knows. Does nothing while
  /// off or without full access.
  Future<void> sync() => _serial(_sync);

  Future<void> _sync() async {
    if (!enabled || !_calendar.supported) return;
    if (!(await _calendar.access()).canRead) return;
    final id = await _ensureCalendar();
    final now = _now();
    final from = now.subtract(pastWindow);
    final to = now.add(inviteHorizon);

    final desired = <MirrorEntry>[..._inviteEntries(from, to)];
    var subscribedFailed =
        includesSubscribed && (subscribedLost?.call() ?? false);
    final shared = includesSubscribed ? subscribed?.call() : null;
    if (shared != null) {
      try {
        final events = await shared.load();
        final until = now.add(subscribedHorizon);
        for (final event in events.eventsBetween(from, until)) {
          // Rows here are written busy, so free events and moments stay out.
          if (!event.busy) continue;
          desired.add(
            MirrorEntry(
              key: 'ics:${event.uid}@${event.start.toUtc().toIso8601String()}',
              title: event.title.isEmpty ? untitled : event.title,
              start: event.start,
              end: event.end,
              allDay: event.allDay,
              location: event.location,
            ),
          );
        }
      } on Object catch (error) {
        // A server that is down must not empty the calendar.
        debugPrint('weft: shared calendars not mirrored: $error');
        subscribedFailed = true;
      }
    }

    final existing = await _calendar.events(from, to, calendarIds: {id});
    final signatures = _signatures;
    final plan = planMirror(
      desired: desired,
      existing: existing,
      signatures: signatures,
      keep: subscribedFailed ? (key) => key.startsWith('ics:') : null,
    );
    for (final eventId in plan.deletes) {
      await _calendar.delete(eventId);
    }
    for (final (:id, :entry) in plan.updates) {
      await _calendar.update(id, entry.draft);
    }
    for (final entry in plan.creates) {
      await _calendar.create(id, entry.draft);
    }

    // Signatures of what the calendar now holds, and nothing else.
    final held = {for (final event in existing) ?event.mirrorKey};
    final next = <String, String>{
      for (final entry in desired)
        if (held.contains(entry.key) || plan.creates.contains(entry))
          entry.key: entry.signature,
      if (subscribedFailed)
        for (final MapEntry(:key, :value) in signatures.entries)
          if (key.startsWith('ics:') && held.contains(key)) key: value,
    };
    _saveState({..._state, 'sigs': next, 'invites': _pruned(from)});
  }

  /// The remembered invitations as entries: those still open, in the
  /// window. Accepted ones are in the user's own calendar already.
  Iterable<MirrorEntry> _inviteEntries(DateTime from, DateTime to) sync* {
    final saved =
        _settings.getJson(WeftSettings.calendarInviteLinks) ?? const {};
    for (final MapEntry(key: uid, value: invite) in _invites.entries) {
      if (invite['c'] == true || invite['d'] == true) continue;
      if (saved.containsKey(uid)) continue;
      final start = DateTime.tryParse(invite['s'] as String? ?? '')?.toLocal();
      final title = invite['t'] as String?;
      if (start == null || title == null || title.trim().isEmpty) continue;
      final end =
          DateTime.tryParse(invite['e'] as String? ?? '')?.toLocal() ??
          start.add(const Duration(hours: 1));
      if (!end.isAfter(from) || !start.isBefore(to)) continue;
      yield MirrorEntry(
        key: 'invite:$uid',
        title: title,
        start: start,
        end: end,
        tentative: true,
        reminders: const [inviteReminder],
      );
    }
  }

  /// The invitations worth remembering: those not over before [from].
  Map<String, Object?> _pruned(DateTime from) => {
    for (final MapEntry(:key, :value) in _invites.entries)
      if ((DateTime.tryParse(
                value['e'] as String? ?? value['s'] as String? ?? '',
              ) ??
              from)
          .isAfter(from.subtract(const Duration(days: 1))))
        key: value,
  };

  /// The "Sennit" calendar's id: the remembered one while it exists, else
  /// one of ours found by name (after a reinstall), else a new one.
  Future<String> _ensureCalendar() async {
    final calendars = await _calendar.calendars();
    final known = calendarId;
    String? id;
    for (final calendar in calendars) {
      if (calendar.id == known) id = calendar.id;
    }
    id ??= calendars
        .where(
          (calendar) =>
              calendar.name == kMirrorCalendarName &&
              calendar.account == kMirrorCalendarName,
        )
        .firstOrNull
        ?.id;
    id ??= await _calendar.createCalendar(
      kMirrorCalendarName,
      colorHex: kMirrorCalendarColor,
    );
    if (id != known) {
      // A different calendar: what was recorded about the old one is moot.
      _saveState({..._state, 'calendarId': id}..remove('sigs'));
    }
    return id;
  }
}

/// Feeds every invitation update the repository sees into [CalendarMirror],
/// while the app runs.
class CalendarMirrorFollower {
  CalendarMirrorFollower(this._updates, this._mirror);

  final Stream<CalendarInvite> _updates;
  final CalendarMirror _mirror;
  StreamSubscription<CalendarInvite>? _subscription;

  void start() {
    _subscription ??= _updates.listen((invite) async {
      try {
        await _mirror.noteInvite(invite);
      } on Object catch (error) {
        debugPrint(
          'weft: Sennit calendar did not follow ${invite.uid}: $error',
        );
      }
    });
    // Whatever changed while the app was closed: an answer saved, an
    // invitation over, a shared calendar moved.
    unawaited(
      _mirror.sync().catchError(
        (Object error) => debugPrint('weft: Sennit calendar sync: $error'),
      ),
    );
  }

  void dispose() {
    unawaited(_subscription?.cancel());
    _subscription = null;
  }
}
