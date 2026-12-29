import 'dart:async';
import 'dart:convert' show utf8;

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'occasion_notices.dart';
import 'occasions.dart';

/// The settings key of the occasions already prepared, by
/// [DueOccasion.key]. Synced, so a greeting prepared on the phone is not
/// prepared — or sent — again by the laptop.
const String kOccasionLedgerKey = 'notify.occasions_done';

/// The settings key of the reminders this device queued with its OS. This
/// device's own bookkeeping; not synced.
const String kOccasionQueuedKey = 'notify.occasions_queued';

/// The settings key of the greetings being written or sent, by
/// [DueOccasion.key]: one the app was stopped in is looked at again at the next
/// start. This device's own; not synced.
const String kOccasionSendingKey = 'notify.occasions_sending';

/// How many days a ledger entry is kept: long enough for every time zone and
/// a device that syncs late, short enough to stay a handful of rows. A
/// birthday's stays for [kBirthdayGreetedDays].
const int kOccasionLedgerDays = 3;

/// The words on an occasion notification, supplied by the app's catalogue.
///
/// [name] is null while notification previews are off, or when the chat has
/// no usable name: the title then says only what the occasion is.
typedef OccasionWords = ({
  String Function(OccasionKind kind, Holiday? holiday, String? name) title,
  String ready,
  String sent,
  String notSent,
  String upcoming,
});

/// Prepares birthday and holiday greetings on the day.
///
/// `main` feeds it every chat list, as it does reply reminders; the settings
/// poke it through [replan]. Each pass asks [planOccasions] what is due now:
/// a greeting due is written ([write] with the user's AI, else [template]),
/// then either sent ([send]) or left in the chat as a draft ([saveDraft]),
/// and announced with a notification that opens the chat.
///
/// A greeting goes out in that time or not at all. Without a connection it is
/// not queued like what the user writes, but left as a draft, and the
/// notification says that it was not sent.
///
/// Each occasion is prepared once: its key goes into the ledger before
/// anything is written, so a crash halfway, a second pass or a second device
/// never prepares it twice. What a crash leaves is under
/// [kOccasionSendingKey]: the next start says whether it got out, or else
/// leaves the greeting as a draft. A greeting is sent only within
/// [kOccasionAutoSendGrace] of the set time, only with [mayAutoSend] (Sennit
/// Pro), and not when the user has written to the chat since the set time —
/// they greeted already, or another device did.
///
/// For when Sennit is not running at the set time, the next day's occasions
/// are also queued with the OS as plain reminders under the same
/// notification ids; the greeting itself is prepared the next time Sennit
/// runs that day, and its notification takes the reminder's place.
class OccasionService {
  OccasionService({
    required SettingsStore? store,
    required OccasionSettings Function() settings,
    required List<OccasionTarget> Function(List<Chat> chats) targets,
    required String Function(DueOccasion due, Chat chat) template,
    required Future<bool> Function(
      Chat chat,
      String text, {
      required String id,
      required DateTime until,
    })
    send,
    required Future<bool> Function(
      Chat chat,
      String text, {
      required String id,
      required DateTime since,
    })
    settleSend,
    required void Function(Chat chat, String text) saveDraft,
    required OccasionNotices notices,
    required OccasionWords Function() words,
    required String? Function(Chat chat) nameOf,
    Future<String?> Function(DueOccasion due, Chat chat)? write,
    bool Function()? mayAutoSend,
    bool Function()? showNames,
    bool Function()? ready,
    this.enabled = true,
  }) : _store = store,
       _settings = settings,
       _targets = targets,
       _template = template,
       _send = send,
       _settleSend = settleSend,
       _saveDraft = saveDraft,
       _notices = notices,
       _words = words,
       _nameOf = nameOf,
       _write = write,
       _mayAutoSend = mayAutoSend ?? (() => false),
       _showNames = showNames ?? (() => true),
       _ready = ready ?? (() => true);

  final SettingsStore? _store;
  final OccasionSettings Function() _settings;
  final List<OccasionTarget> Function(List<Chat> chats) _targets;
  final String Function(DueOccasion due, Chat chat) _template;
  final Future<bool> Function(
    Chat chat,
    String text, {
    required String id,
    required DateTime until,
  })
  _send;
  final Future<bool> Function(
    Chat chat,
    String text, {
    required String id,
    required DateTime since,
  })
  _settleSend;
  final void Function(Chat chat, String text) _saveDraft;
  final OccasionNotices _notices;
  final OccasionWords Function() _words;
  final String? Function(Chat chat) _nameOf;
  final Future<String?> Function(DueOccasion due, Chat chat)? _write;
  final bool Function() _mayAutoSend;
  final bool Function() _showNames;

  /// False while it is not yet known who is who: nothing is planned then, and
  /// whoever knows calls [replan].
  final bool Function() _ready;

  /// How often everything was planned.
  @visibleForTesting
  int plannings = 0;

  /// False where another device prepares the greetings: Sennit Web, whose
  /// phone does.
  final bool enabled;

  List<Chat>? _chats;
  DateTime? _lastRun;
  Timer? _wake;
  final Set<String> _inFlight = {};
  bool _disposed = false;

  /// What the inbox looks like now. Cheap on most ticks: the plan is made at
  /// most once a minute unless the chat list changes size.
  Future<void> onChats(List<Chat> chats) async {
    final first = _chats == null || _chats!.length != chats.length;
    _chats = chats;
    final last = _lastRun;
    if (!first &&
        last != null &&
        clock.now().difference(last) < const Duration(minutes: 1)) {
      return;
    }
    await _run();
  }

  /// Plans again now: the settings, a birthday or the clock changed.
  Future<void> replan() => _run();

  /// Every greeting still being written.
  @visibleForTesting
  Future<void> settle() async {
    while (_pending.isNotEmpty) {
      await Future.wait([..._pending]);
    }
  }

  final Set<Future<void>> _pending = {};

  Future<void> _run() async {
    if (_disposed || !enabled) return;
    final chats = _chats;
    if (chats == null || !_ready()) return;
    plannings++;
    _lastRun = clock.now();
    final settings = _settings();
    final targets = _targets(chats);
    final now = clock.now();
    final plan = planOccasions(
      now: now,
      settings: settings,
      targets: targets,
      handled: _ledger(),
    );
    final byId = {for (final chat in chats) chat.id: chat};
    _settleLeft(chats, settings);
    for (final due in plan.due) {
      final chat = byId[due.chatId];
      if (chat == null || !_inFlight.add(due.key)) continue;
      // Before it counts as done: stopped in between, nobody would hear of it.
      _note(due, chat, _template(due, chat), settings);
      _remember(due.key);
      _start(due.key, _prepare(due, chat, settings));
    }
    _schedule(plan, settings);
    await _queueReminders(plan, settings, targets, byId);
  }

  void _start(String key, Future<void> work) {
    late final Future<void> job;
    job = work.whenComplete(() {
      _inFlight.remove(key);
      _pending.remove(job);
    });
    _pending.add(job);
  }

  Future<void> _prepare(
    DueOccasion due,
    Chat chat,
    OccasionSettings settings,
  ) async {
    String? text;
    try {
      text = await _write?.call(due, chat);
    } on Object catch (error) {
      // The error, never the chat: it may quote what the model was sent.
      debugPrint('weft: occasions: AI greeting failed (${error.runtimeType})');
    }
    // What takes over from this one finds it noted, and not yet sent.
    if (_disposed) return;
    if (text == null || text.trim().isEmpty) text = _template(due, chat);
    if (!due.send || !_mayAutoSend() || _wroteSince(chat, due, settings)) {
      return _leaveDraft(due, chat, text, _words().ready);
    }
    final midnight = DateTime(due.day.year, due.day.month, due.day.day + 1);
    final late = _setTime(due, settings).add(kOccasionAutoSendGrace);
    final until = late.isBefore(midnight) ? late : midnight;
    _note(due, chat, text, settings, sending: true);
    final greeting = text;
    await _finish(
      due.key,
      due,
      chat,
      text,
      () => _send(chat, greeting, id: _sendId(due.key), until: until),
    );
  }

  Future<void> _leaveDraft(
    DueOccasion due,
    Chat chat,
    String text,
    String words,
  ) async {
    _saveDraft(chat, text);
    await _announce(due, chat, words);
    _forget(due.key);
    debugPrint('weft: occasions: ${due.kind.name} greeting drafted');
  }

  /// Waits for [send] and says what became of it. If the greeting is not out,
  /// it is left in the chat as a draft.
  Future<void> _finish(
    String key,
    DueOccasion due,
    Chat chat,
    String text,
    Future<bool> Function() send,
  ) async {
    var sent = false;
    try {
      sent = await send();
    } on Object catch (error) {
      debugPrint('weft: occasions: send failed (${error.runtimeType})');
    }
    // What takes over from this one finds it among those being sent.
    if (_disposed) return;
    if (!sent) _saveDraft(chat, text);
    final words = _words();
    await _announce(due, chat, sent ? words.sent : words.notSent);
    _forget(key);
    debugPrint(
      'weft: occasions: ${due.kind.name} greeting '
      '${sent ? 'sent' : 'not sent'}',
    );
  }

  /// Greetings a run of the app was stopped in while writing or sending them.
  void _settleLeft(List<Chat> chats, OccasionSettings settings) {
    for (final MapEntry(:key, :value) in _sending().entries) {
      final day = occasionKeyDay(key);
      if (value is! Map || day == null) continue;
      final what = key.split('|').first;
      final (at, text) = (value['room'], value['text']);
      if (text is! String) continue;
      // The chat may be merged with another since.
      final chat = chats
          .where((chat) => chat.id == at || chat.roomIds.contains(at))
          .firstOrNull;
      if (chat == null || !_inFlight.add(key)) continue;
      final due = DueOccasion(
        chatId: chat.id,
        kind: what == OccasionKind.birthday.name
            ? OccasionKind.birthday
            : OccasionKind.holiday,
        holiday: Holiday.byId(what),
        day: day,
        send: value['send'] == true,
      );
      // It may have been stopped before that, too.
      _remember(key);
      if (value['sending'] != true) {
        // Nothing went out, and it may be another day by now.
        final words = _words();
        final missed = due.send && !_wroteSince(chat, due, settings);
        _start(
          key,
          _leaveDraft(due, chat, text, missed ? words.notSent : words.ready),
        );
        continue;
      }
      final since = value['since'];
      _start(
        key,
        _finish(
          key,
          due,
          chat,
          text,
          () => _settleSend(
            chat,
            text,
            id: _sendId(key),
            since: since is int
                ? DateTime.fromMillisecondsSinceEpoch(since)
                : _setTime(due, settings),
          ),
        ),
      );
    }
  }

  Map<String, Object?> _sending() => {...?_store?.getJson(kOccasionSendingKey)};

  /// Notes that [text] is what [due] gets if the app is stopped now. With
  /// [sending] it may be out already.
  void _note(
    DueOccasion due,
    Chat chat,
    String text,
    OccasionSettings settings, {
    bool sending = false,
  }) {
    _store?.setJson(kOccasionSendingKey, {
      ..._sending(),
      due.key: {
        'room': chat.roomIds.firstOrNull ?? chat.id,
        'text': text,
        'send': due.send && _mayAutoSend(),
        'sending': sending,
        'since': _setTime(due, settings).millisecondsSinceEpoch,
      },
    });
  }

  void _forget(String key) {
    final left = _sending();
    if (left.remove(key) == null) return;
    if (left.isEmpty) {
      _store?.remove(kOccasionSendingKey);
    } else {
      _store?.setJson(kOccasionSendingKey, left);
    }
  }

  /// What the message with the greeting [key] is called on its way: the same
  /// after a restart.
  static String _sendId(String key) =>
      'greeting-${sha256.convert(utf8.encode(key)).toString().substring(0, 24)}';

  Future<void> _announce(DueOccasion due, Chat chat, String body) async {
    if (_disposed) return;
    final words = _words();
    final name = _showNames() ? _nameOf(chat) : null;
    await _notices.show(
      OccasionNotice(
        id: occasionNoticeId(due.key),
        chatId: chat.id,
        title: words.title(due.kind, due.holiday, name),
        body: body,
      ),
    );
  }

  DateTime _setTime(DueOccasion due, OccasionSettings settings) => DateTime(
    due.day.year,
    due.day.month,
    due.day.day,
  ).add(Duration(minutes: settings.minuteOfDay));

  /// Whether the user wrote to [chat] since the set time on the day: then
  /// they greeted already, or another device sent the greeting.
  bool _wroteSince(Chat chat, DueOccasion due, OccasionSettings settings) {
    final last = chat.lastMessage;
    if (last == null || !last.isOwn) return false;
    return !last.timestamp.toLocal().isBefore(_setTime(due, settings));
  }

  void _schedule(OccasionPlan plan, OccasionSettings settings) {
    _wake?.cancel();
    _wake = null;
    final next = plan.next;
    if (next == null) return;
    final at = DateTime(
      next.day.year,
      next.day.month,
      next.day.day,
    ).add(Duration(minutes: next.minuteOfDay));
    var delay = at.difference(clock.now());
    if (delay.isNegative) delay = Duration.zero;
    // A timer far out drifts with sleep and clock changes; waking daily at
    // most re-plans against the real clock.
    if (delay > const Duration(hours: 12)) delay = const Duration(hours: 12);
    _wake = Timer(delay + const Duration(seconds: 1), () => unawaited(_run()));
  }

  /// Queues the next day's occasions with the OS, so a reminder arrives at
  /// the set time with Sennit closed, and takes back what is no longer
  /// planned.
  Future<void> _queueReminders(
    OccasionPlan plan,
    OccasionSettings settings,
    List<OccasionTarget> targets,
    Map<String, Chat> byId,
  ) async {
    final wanted = <int, OccasionNotice>{};
    final next = plan.next;
    final handled = _ledger();
    if (next != null && settings.enabled) {
      final at = DateTime(
        next.day.year,
        next.day.month,
        next.day.day,
      ).add(Duration(minutes: next.minuteOfDay));
      // Only what is close: a reminder queued weeks ahead outlives a changed
      // birthday on another device.
      if (at.difference(clock.now()) <= const Duration(hours: 36)) {
        final words = _words();
        final showNames = _showNames();
        for (final due in occasionsOn(next.day, settings, targets)) {
          if (handled.contains(due.key)) continue;
          final chat = byId[due.chatId];
          if (chat == null) continue;
          final id = occasionNoticeId(due.key);
          wanted[id] = OccasionNotice(
            id: id,
            chatId: chat.id,
            title: words.title(
              due.kind,
              due.holiday,
              showNames ? _nameOf(chat) : null,
            ),
            body: words.upcoming,
            at: at,
          );
        }
      }
    }
    final queued = _queued();
    final key = [...wanted.keys]..sort();
    final signature = [
      for (final id in key) '$id@${wanted[id]!.at!.millisecondsSinceEpoch}',
    ].join(',');
    if (_queuedSignature == signature && _requeued) return;
    _queuedSignature = signature;
    final first = !_requeued;
    _requeued = true;
    for (final id in queued) {
      if (!wanted.containsKey(id)) await _notices.cancel(id);
    }
    for (final notice in wanted.values) {
      // Every launch queues again: an app update or a force stop drops what
      // the OS held.
      if (first || !queued.contains(notice.id)) {
        await _notices.schedule(notice);
      }
    }
    _store?.setJson(kOccasionQueuedKey, {'ids': key});
  }

  String? _queuedSignature;
  bool _requeued = false;

  Set<String> _ledger() {
    final raw = _store?.getJson(kOccasionLedgerKey)?['done'];
    return raw is List ? {...raw.whereType<String>()} : {..._memoryLedger};
  }

  /// The ledger when there is no store: tests, and a launch still starting.
  final Set<String> _memoryLedger = {};

  void _remember(String key) {
    _memoryLedger.add(key);
    final store = _store;
    if (store == null) return;
    final today = CalendarDay.of(clock.now());
    final kept = [
      for (final entry in _ledger())
        if (occasionKeyDay(entry) case final day?
            when day.daysUntil(today).abs() <
                (entry.startsWith('${OccasionKind.birthday.name}|')
                    ? kBirthdayGreetedDays
                    : kOccasionLedgerDays))
          entry,
      key,
    ];
    store.setJson(kOccasionLedgerKey, {
      'done': {...kept}.toList(),
    });
  }

  Set<int> _queued() {
    final raw = _store?.getJson(kOccasionQueuedKey)?['ids'];
    return raw is List ? {...raw.whereType<int>()} : const {};
  }

  /// Takes back every queued reminder: signing out.
  Future<void> clear() async {
    _wake?.cancel();
    _wake = null;
    for (final id in _queued()) {
      await _notices.cancel(id);
    }
    _store
      ?..remove(kOccasionQueuedKey)
      ..remove(kOccasionSendingKey);
    _queuedSignature = null;
    _requeued = false;
    _chats = null;
  }

  void dispose() {
    _disposed = true;
    _wake?.cancel();
  }
}

/// The occasions [day] holds for [targets], whatever the time: what the OS
/// is asked to remind about.
List<DueOccasion> occasionsOn(
  CalendarDay day,
  OccasionSettings settings,
  Iterable<OccasionTarget> targets,
) => planOccasions(
  // Late enough that everything is due, early enough to be the same day.
  now: DateTime(day.year, day.month, day.day, 23, 59),
  settings: settings.copyWith(minuteOfDay: 0),
  targets: targets,
).due;

/// A stable notification id for the occasion [key]: FNV-1a, folded into a
/// range of its own so it does not meet a message's.
int occasionNoticeId(String key) {
  var hash = 0x811c9dc5;
  for (final unit in key.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return 0x30000000 | (hash & 0x0fffffff);
}
