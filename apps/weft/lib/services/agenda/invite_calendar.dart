import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'native_calendar.dart';

/// How saving an invitation into the device calendar went.
enum InviteSaveOutcome {
  /// A new event, in [InviteSaveResult.calendarName].
  created,

  /// The event saved for it before, brought up to date.
  updated,

  /// No write access: the caller falls back to the system editor.
  noAccess,

  /// Access, but no calendar that takes writes.
  noCalendar,

  /// The calendar took the write but the event cannot be read back: nothing
  /// the user could find was saved, and the caller must say so rather than
  /// "saved".
  notSaved,
}

/// How a save went, and where the event is: [eventId] and [calendar] are
/// set when it was [InviteSaveOutcome.created] or
/// [InviteSaveOutcome.updated] — [calendar] only when the device can be
/// read, which write-only access cannot.
typedef InviteSaveResult = ({
  InviteSaveOutcome outcome,
  String? eventId,
  DeviceCalendarInfo? calendar,
});

InviteSaveResult _outcome(InviteSaveOutcome outcome) =>
    (outcome: outcome, eventId: null, calendar: null);

extension InviteSaveResultSaved on InviteSaveResult {
  /// Whether the event is in the device calendar now.
  bool get saved =>
      outcome == InviteSaveOutcome.created ||
      outcome == InviteSaveOutcome.updated;

  /// The calendar's name, for "Saved in …".
  String? get calendarName => calendar?.name;
}

/// Invitations as real events in the device calendar, kept in step with the
/// chat.
///
/// Accepting saves one, under the invitation's uid; a reschedule or an edit
/// moves that same event, a cancellation removes it, and declining after
/// accepting takes it out again. The uid is both remembered here
/// ([WeftSettings.calendarInviteLinks]) and written into the event's URL
/// ([inviteLinkUrl]), so the link holds when one of the two is lost — a
/// reinstall, or a sync provider that re-numbers events.
///
/// Only events Sennit saved are ever touched. An invitation the user never
/// accepted does not appear in their calendar because someone moved it, and
/// an event they deleted by hand stays deleted.
class InviteCalendar {
  InviteCalendar({
    required NativeCalendar calendar,
    required SettingsStore settings,
    required this.targetFor,
  }) : _calendar = calendar,
       _settings = settings;

  final NativeCalendar _calendar;
  final SettingsStore _settings;

  /// The calendar new events go into, out of the device's calendars.
  final DeviceCalendarInfo? Function(List<DeviceCalendarInfo> calendars)
  targetFor;

  /// How many links are kept; the oldest go first. An invitation two
  /// hundred invitations ago is not going to be moved.
  static const maxLinks = 200;

  /// How far around an invitation's time a lost link is looked for. A
  /// reschedule rarely moves an appointment further than this.
  static const searchWindow = Duration(days: 45);

  Map<String, String> get _links {
    final raw = _settings.getJson(WeftSettings.calendarInviteLinks);
    return {
      for (final MapEntry(:key, :value) in (raw ?? const {}).entries)
        if (value is String) key: value,
    };
  }

  void _saveLinks(Map<String, String> links) {
    final kept = links.entries.toList();
    if (kept.length > maxLinks) kept.removeRange(0, kept.length - maxLinks);
    _settings.setJson(WeftSettings.calendarInviteLinks, {
      for (final entry in kept) entry.key: entry.value,
    });
  }

  void _link(String uid, String eventId) =>
      _saveLinks({..._links..remove(uid), uid: eventId});

  void _unlink(String uid) => _saveLinks(_links..remove(uid));

  /// Whether an event was saved for invitation [uid].
  bool isSaved(String uid) => _links.containsKey(uid);

  /// The device event saved for [invite], or null.
  ///
  /// The remembered id first, checked against the uid in its URL — ids are
  /// reused. Then, when the device can be read, a search by URL around the
  /// invitation's time, for a link that was lost.
  Future<DeviceEvent?> savedEvent(
    CalendarInvite invite, {
    CalendarAccess? access,
  }) => _savedEvent(invite.uid, invite.start, access: access);

  Future<DeviceEvent?> _savedEvent(
    String uid,
    DateTime around, {
    CalendarAccess? access,
  }) async {
    access ??= await _calendar.access();
    if (!access.canRead) return null;
    final id = _links[uid];
    if (id != null) {
      final event = await _calendar.event(id);
      if (event != null && event.inviteUid == uid) return event;
    }
    final nearby = await _calendar.events(
      around.subtract(searchWindow),
      around.add(searchWindow),
    );
    for (final event in nearby) {
      if (event.inviteUid == uid) {
        _link(uid, event.id);
        return event;
      }
    }
    return null;
  }

  /// Saves [invite] — new, or over the event saved for it before — into
  /// [calendarId] when it names a writable calendar (a group's linked one),
  /// else the chosen calendar.
  Future<InviteSaveResult> save(CalendarInvite invite, {String? calendarId}) =>
      saveEvent(
        invite.uid,
        draftFor(invite),
        calendarId: calendarId,
        around: invite.start,
      );

  /// Saves [draft] under [uid] — new, or over the event saved under it
  /// before — into [calendarId], or the chosen calendar when null.
  ///
  /// The same bookkeeping as an invitation, for an event made from a message:
  /// its uid is the message's, so saving it twice moves one event. An event
  /// saved before in another calendar than [calendarId] names moves there.
  ///
  /// Where the device can be read, the event is read back before the save
  /// counts: a provider that answers with an id and keeps nothing, or a
  /// calendar the event cannot be found in, is
  /// [InviteSaveOutcome.notSaved], never a "saved" the user cannot find.
  Future<InviteSaveResult> saveEvent(
    String uid,
    DeviceEventDraft draft, {
    String? calendarId,
    DateTime? around,
  }) async {
    final access = await _calendar.access();
    if (!access.canWrite) return _outcome(InviteSaveOutcome.noAccess);

    // Write-only access cannot list calendars or look for the old event;
    // the system's default calendar is the one there is.
    List<DeviceCalendarInfo>? calendars;
    DeviceCalendarInfo? target;
    if (access.canRead) {
      calendars = await _calendar.calendars();
      target =
          calendars
              .where((c) => c.id == calendarId && !c.readOnly)
              .firstOrNull ??
          targetFor(calendars);
    }

    final existing = await _savedEvent(
      uid,
      around ?? draft.start,
      access: access,
    );
    if (existing != null) {
      final movesTo = calendarId != null && existing.calendarId != calendarId
          ? target
          : null;
      if (movesTo == null || movesTo.id == existing.calendarId) {
        await _calendar.update(existing.id, draft);
        final home = calendars
            ?.where((c) => c.id == existing.calendarId)
            .firstOrNull;
        return _verified(
          uid,
          existing.id,
          draft,
          home,
          InviteSaveOutcome.updated,
          access,
        );
      }
      // Another calendar was chosen: the old copy goes, so there is one.
      await _calendar.delete(existing.id);
      _unlink(uid);
    }

    if (access.canRead && target == null) {
      return _outcome(InviteSaveOutcome.noCalendar);
    }
    final id = await _calendar.create(target?.id, draft);
    return _verified(uid, id, draft, target, InviteSaveOutcome.created, access);
  }

  /// [outcome] once event [id] reads back as [draft] — the same start, in
  /// the calendar it was written to — else [InviteSaveOutcome.notSaved].
  /// Without read access the write's own answer is all there is: an id
  /// means the store took it.
  Future<InviteSaveResult> _verified(
    String uid,
    String id,
    DeviceEventDraft draft,
    DeviceCalendarInfo? calendar,
    InviteSaveOutcome outcome,
    CalendarAccess access,
  ) async {
    if (id.isEmpty) return _outcome(InviteSaveOutcome.notSaved);
    if (access.canRead) {
      final DeviceEvent? stored;
      try {
        stored = await _calendar.event(id);
      } on Object catch (error) {
        debugPrint('weft: saved event $id cannot be read back: $error');
        _unlink(uid);
        return _outcome(InviteSaveOutcome.notSaved);
      }
      if (stored == null ||
          !_sameDay(stored.start, draft.start, draft.allDay) ||
          (calendar != null && stored.calendarId != calendar.id)) {
        debugPrint('weft: saved event $id is not where it was written');
        _unlink(uid);
        return _outcome(InviteSaveOutcome.notSaved);
      }
    }
    _link(uid, id);
    return (outcome: outcome, eventId: id, calendar: calendar);
  }

  /// Whether [stored] is [wanted] as the store keeps it: the same moment, or
  /// for an all-day event the same date (stores keep those at UTC midnight).
  static bool _sameDay(DateTime stored, DateTime wanted, bool allDay) {
    if (!allDay) return stored.isAtSameMomentAs(wanted);
    bool same(DateTime a) =>
        a.year == wanted.year && a.month == wanted.month && a.day == wanted.day;
    return same(stored) || same(stored.toUtc()) || same(stored.toLocal());
  }

  /// Brings the event saved for [invite] in line with it: moved, renamed, or
  /// removed when it was called off. Nothing happens for an invitation that
  /// was never saved. Returns whether the device calendar changed.
  Future<bool> follow(CalendarInvite invite) async {
    if (!isSaved(invite.uid)) return false;
    final access = await _calendar.access();
    if (!access.canRead) return false;
    final existing = await savedEvent(invite, access: access);
    if (existing == null) {
      // Deleted by hand: that was the user's answer, and it stands.
      _unlink(invite.uid);
      return false;
    }
    if (invite.cancelled) {
      await _calendar.delete(existing.id);
      _unlink(invite.uid);
      return true;
    }
    final draft = draftFor(invite);
    if (existing.title == draft.title &&
        existing.start.isAtSameMomentAs(draft.start) &&
        existing.end.isAtSameMomentAs(draft.end)) {
      return false;
    }
    await _calendar.update(existing.id, draft);
    return true;
  }

  /// Takes out the event saved for [invite], if there is one: declining
  /// after accepting.
  Future<void> remove(CalendarInvite invite) async {
    if (!isSaved(invite.uid)) return;
    final existing = await savedEvent(invite);
    if (existing != null) await _calendar.delete(existing.id);
    _unlink(invite.uid);
  }

  /// What [invite] looks like as a device event. An hour long when it
  /// names no end, as the system editor would have made it.
  static DeviceEventDraft draftFor(CalendarInvite invite) => DeviceEventDraft(
    title: invite.title,
    start: invite.start,
    end: invite.end ?? invite.start.add(const Duration(hours: 1)),
    inviteUid: invite.uid,
  );
}

/// Follows every invitation update the repository sees into the device
/// calendar, while the app runs.
class InviteCalendarFollower {
  InviteCalendarFollower(this._updates, this._calendar);

  final Stream<CalendarInvite> _updates;
  final InviteCalendar _calendar;
  StreamSubscription<CalendarInvite>? _subscription;

  /// Calls made one after another, so two quick edits cannot race each
  /// other's update of the same event.
  Future<void> _queue = Future.value();

  void start() {
    _subscription ??= _updates.listen((invite) {
      _queue = _queue.then((_) async {
        try {
          await _calendar.follow(invite);
        } on Object catch (error) {
          debugPrint('weft: calendar did not follow ${invite.uid}: $error');
        }
      });
    });
  }

  /// Waits for what has arrived so far to be applied. For tests.
  @visibleForTesting
  Future<void> get settled => _queue;

  void dispose() {
    unawaited(_subscription?.cancel());
    _subscription = null;
  }
}
