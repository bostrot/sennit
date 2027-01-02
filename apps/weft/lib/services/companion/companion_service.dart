import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_store/weft_store.dart';

import 'companion.dart';
import 'companion_notices.dart';
import 'companion_prompt.dart';
import 'companion_tools.dart'
    show
        CompanionCardShelf,
        CompanionCardStatus,
        CompanionSendCard,
        kCompanionOpenCardsKey;
import 'crisis.dart';

/// Asks the model for the companion's next message: an answer when [task]
/// is null, else a reach-out ([background]).
typedef CompanionWriter =
    Future<CompanionResult> Function(
      List<CompanionMessage> conversation, {
      String? task,
      bool background,
    });

/// The words the service needs from the catalogue.
typedef CompanionWords = ({
  String defaultName,
  String Function(String name) intro,
  String Function(String name) noticeTitle,
  String hiddenBody,
});

/// Everything the chat and the settings show.
@immutable
class CompanionSnapshot {
  const CompanionSnapshot({
    this.settings = const CompanionSettings(),
    this.conversation = const [],
    this.notes = const [],
    this.thinking = false,
    this.failure,
    this.unreadCount = 0,
    this.draft = '',
  });

  final CompanionSettings settings;

  /// What has been said, oldest first. A reach-out prepared for later is
  /// not in it until its time comes.
  final List<CompanionMessage> conversation;
  final List<CompanionNote> notes;

  /// The companion is writing: the model has not answered yet, or its answer
  /// is held back for [companionTypingTime].
  final bool thinking;

  /// Why the last answer did not come, until the next one does.
  final CompanionFailure? failure;

  /// How much the companion wrote since the user last looked.
  final int unreadCount;
  bool get unread => unreadCount > 0;

  /// What the user typed and did not send.
  final String draft;
}

/// The AI companion: its conversation, its memory, and its messages written
/// first.
///
/// Everything is kept in [store] under [kCompanionPrefix], which does not
/// sync: none of it leaves the device except in the user's own encrypted
/// backups and as the request to the model the user set up, and none of it is
/// used for anything else.
///
/// Writing first: when the plan ([nextReachOut]) puts the next message
/// within a day and a half, it is written right away and kept back until its
/// time, with a notification queued with the OS for that time — so it
/// arrives with Sennit closed. Anything that moves the plan — the user
/// writing, a setting, the switch — takes the prepared message and its
/// notification back. Nothing is written or queued while the companion is
/// off.
class CompanionService implements CompanionCardShelf {
  CompanionService({
    required SettingsStore? store,
    required bool Function() enabled,
    required CompanionWriter write,
    required CompanionNotices notices,
    required CompanionWords Function() words,
    bool Function()? mayReachOut,
    bool Function()? showPreviews,
    UtcOffsetAt offsetAt = systemUtcOffsetAt,
    Duration Function(String text) typingTime = companionTypingTime,
    void Function()? stopTools,
    this.active = true,
  }) : _stopTools = stopTools ?? _nothing,
       _store = store,
       _enabled = enabled,
       _write = write,
       _notices = notices,
       _words = words,
       _mayReachOut = mayReachOut ?? (() => true),
       _showPreviews = showPreviews ?? (() => true),
       _offsetAt = offsetAt,
       _typingTime = typingTime {
    _load();
  }

  final SettingsStore? _store;
  final bool Function() _enabled;
  final CompanionWriter _write;
  final CompanionNotices _notices;
  final CompanionWords Function() _words;
  final bool Function() _mayReachOut;
  final bool Function() _showPreviews;
  final UtcOffsetAt _offsetAt;
  final Duration Function(String text) _typingTime;

  /// Stops an answer that is using tools: once nobody wants it, it must not
  /// go on reading or sending.
  final void Function() _stopTools;
  static void _nothing() {}

  /// False where another device writes first: Sennit Web.
  final bool active;

  CompanionSettings _settings = const CompanionSettings();
  List<CompanionMessage> _all = [];
  List<CompanionNote> _notes = [];
  DateTime? _readAt;
  DateTime? _deletedAt;

  /// How many answers the model is still writing.
  int _asking = 0;

  /// Moves on when what was asked is no longer wanted; an answer to an
  /// earlier round is dropped.
  int _round = 0;

  /// The answer kept back while the companion still shows as typing. Already
  /// stored, so closing Sennit meanwhile does not lose it.
  String? _held;
  Completer<void>? _holding;
  Timer? _reveal;
  CompanionFailure? _failure;
  bool _preparing = false;
  DateTime? _lastAttempt;
  Timer? _wake;
  bool _disposed = false;
  int _ids = 0;

  final StreamController<void> _changes = StreamController.broadcast();

  /// Fires whenever [snapshot] changes.
  Stream<void> get changes => _changes.stream;

  /// What there is to show now.
  CompanionSnapshot get snapshot {
    final now = clock.now();
    final shown = [
      for (final m in _all)
        if (!m.at.isAfter(now) && m.id != _held) _withName(m),
    ];
    final readAt = _readAt;
    return CompanionSnapshot(
      settings: _settings,
      conversation: shown,
      notes: _notes,
      thinking: _asking > 0 || _held != null,
      failure: _failure,
      unreadCount: shown
          .where(
            (m) => m.fromCompanion && (readAt == null || m.at.isAfter(readAt)),
          )
          .length,
      draft: draft,
    );
  }

  CompanionSettings get settings => _settings;

  /// The name it goes by: the user's, or the catalogue's.
  String get name => _settings.nameOr(_words().defaultName);

  /// [message], with the introduction in today's words. It is the app's own
  /// text rather than anything the model wrote, so it follows the name the
  /// user picks later — also when it was stored under an earlier one.
  CompanionMessage _withName(CompanionMessage message) =>
      message.kind != CompanionMessageKind.intro
      ? message
      : CompanionMessage(
          id: message.id,
          fromCompanion: true,
          text: _words().intro(name),
          at: message.at,
          kind: message.kind,
        );

  /// A reach-out written and kept back for later, if any.
  @visibleForTesting
  CompanionMessage? get prepared {
    final now = clock.now();
    for (final m in _all) {
      if (m.reachOut && m.at.isAfter(now)) return m;
    }
    return null;
  }

  // ---- reading and writing the store --------------------------------------

  void _load() {
    final store = _store;
    if (store == null) return;
    _settings = CompanionSettings.fromJson(
      store.getJson(kCompanionSettingsKey),
    );
    final conversation = store.getJson(kCompanionConversationKey)?['messages'];
    _all = [
      if (conversation is List)
        for (final raw in conversation) ?CompanionMessage.fromJson(raw),
    ];
    final open = store.getJson(kCompanionOpenCardsKey)?['ids'];
    _openCards = {if (open is List) ...open.whereType<String>()};
    _all = [
      for (final m in _all)
        // From a backup: nobody knows whether it went out after that.
        m.card?.status == CompanionCardStatus.pending &&
                !_openCards.contains(m.id)
            ? _withCard(m, m.card!.copyWith(status: CompanionCardStatus.failed))
            : m,
    ];
    final notes = store.getJson(kCompanionMemoryKey)?['notes'];
    _notes = [
      if (notes is List)
        for (final raw in notes) ?CompanionNote.fromJson(raw),
    ];
    DateTime? time(String key) => switch (store.getInt(key)) {
      final ms? => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
      null => null,
    };
    _readAt = time(kCompanionReadKey);
    _deletedAt = time(kCompanionDeletedKey);
  }

  void _saveConversation() {
    if (_all.length > kCompanionMaxMessages) {
      _all = _all.sublist(_all.length - kCompanionMaxMessages);
    }
    _store?.setJson(kCompanionConversationKey, {
      'messages': [for (final m in _all) m.toJson()],
    });
  }

  void _saveNotes() => _store?.setJson(kCompanionMemoryKey, {
    'notes': [for (final n in _notes) n.toJson()],
  });

  void _changed() {
    if (!_disposed) _changes.add(null);
  }

  String _newId() =>
      '${clock.now().microsecondsSinceEpoch.toRadixString(36)}-${_ids++}';

  // ---- what the user does ---------------------------------------------------

  /// Stores [next] and plans again: a new frequency or new quiet hours move
  /// the next message.
  Future<void> updateSettings(CompanionSettings next) async {
    _settings = next;
    _store?.setJson(kCompanionSettingsKey, next.toJson());
    _changed();
    await _drop();
    await plan();
  }

  /// The switch was flipped. On: the companion introduces itself, saying it
  /// is an AI, unless it already has. Off: whatever was prepared is taken
  /// back.
  Future<void> switched() async {
    if (_enabled()) {
      if (!_all.any((m) => m.kind == CompanionMessageKind.intro)) {
        _all = [
          ..._all,
          CompanionMessage(
            id: _newId(),
            fromCompanion: true,
            text: _words().intro(name),
            at: clock.now(),
            kind: CompanionMessageKind.intro,
          ),
        ];
        _saveConversation();
        _changed();
      }
    } else {
      _stopAnswering();
      await _drop();
    }
    await plan();
  }

  /// The user read the conversation.
  void markRead() {
    final now = clock.now();
    _readAt = now;
    _store?.setInt(kCompanionReadKey, now.toUtc().millisecondsSinceEpoch);
    _changed();
  }

  /// Sends the user's [text] and asks for the companion's answer.
  ///
  /// A message that reads like a crisis ([looksLikeCrisis]) gets the crisis
  /// lines straight away, before and whatever the model answers; and so does
  /// one the model marks as a crisis.
  ///
  /// [replyTo] is the id of the message this one answers, if one was picked.
  Future<void> send(String text, {String? replyTo}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !_enabled()) return;
    // The user wrote first: what was prepared would answer nothing.
    await _drop();
    // An answer still held back was given before this message.
    _showHeld();
    final now = clock.now();
    final crisis = looksLikeCrisis(trimmed);
    _all = [
      ..._all,
      CompanionMessage(
        id: _newId(),
        fromCompanion: false,
        text: trimmed,
        at: now,
        replyTo: replyTo,
      ),
      if (crisis) _crisisCard(now),
    ];
    _saveConversation();
    markRead();
    await _answer(crisisShown: crisis);
  }

  /// Asks again after an answer did not come.
  Future<void> retry() async {
    if (snapshot.thinking || !_enabled() || _all.isEmpty) return;
    // What was said last, by either side: the app's cards are neither.
    final last = _all.lastWhere((m) => !m.kind.isCard, orElse: () => _all.last);
    if (last.fromCompanion) return;
    await _answer(crisisShown: _crisisSinceUserWrote());
  }

  bool _crisisSinceUserWrote() {
    for (final m in _all.reversed) {
      if (m.kind == CompanionMessageKind.crisisResources) return true;
      if (!m.fromCompanion) return false;
    }
    return false;
  }

  CompanionMessage _crisisCard(DateTime at) => CompanionMessage(
    id: _newId(),
    fromCompanion: true,
    text: '',
    at: at,
    kind: CompanionMessageKind.crisisResources,
  );

  Future<void> _answer({required bool crisisShown}) async {
    final round = _round;
    final waited = clock.stopwatch()..start();
    _asking++;
    _failure = null;
    _changed();
    CompanionResult result;
    try {
      result = await _write(snapshot.conversation);
    } on Object catch (error) {
      debugPrint('weft: companion: answer failed (${error.runtimeType})');
      result = (answer: null, failure: CompanionFailure.unreachable);
    }
    // Switched off, signed out or deleted while it was being written.
    if (_disposed || round != _round) return;
    _asking--;
    final answer = result.answer;
    if (answer == null) {
      _failure = result.failure ?? CompanionFailure.empty;
      _changed();
      return;
    }
    // One at a time: an answer held back until now goes first.
    _showHeld();
    _failure = null;
    final now = clock.now();
    final crisis = answer.crisis && !crisisShown;
    final message = CompanionMessage(
      id: _newId(),
      fromCompanion: true,
      text: answer.text,
      at: now,
      fromSennit: answer.fromSennit,
      fromOthers: answer.fromOthers,
    );
    _all = [..._all, message, if (crisis) _crisisCard(now)];
    _saveConversation();
    _remember(answer);
    final rest = _typingTime(answer.text) - waited.elapsed;
    // Helplines never wait for an animation.
    if (!crisis && rest > Duration.zero) {
      await _hold(message.id, rest);
      if (_disposed || round != _round) return;
    }
    markRead();
    // Another answer still on its way plans the next message itself.
    if (_asking == 0) await plan();
  }

  /// Keeps the answer [id] back for [rest], or until [_showHeld].
  Future<void> _hold(String id, Duration rest) {
    final holding = Completer<void>();
    _held = id;
    _holding = holding;
    _reveal = Timer(rest, _showHeld);
    _changed();
    return holding.future;
  }

  /// Shows the answer held back, if any.
  void _showHeld() {
    _reveal?.cancel();
    _reveal = null;
    _held = null;
    _holding?.complete();
    _holding = null;
  }

  /// Stops waiting for an answer: nobody wants it any more. One that is
  /// written already is shown.
  void _stopAnswering() {
    _stopTools();
    _round++;
    _asking = 0;
    _showHeld();
    _changed();
  }

  /// What was typed and not sent.
  String get draft => _store?.getString(kCompanionDraftKey) ?? '';

  void saveDraft(String text) {
    if (text.trim() == draft.trim()) return;
    if (text.trim().isEmpty) {
      _store?.remove(kCompanionDraftKey);
    } else {
      _store?.setString(kCompanionDraftKey, text);
    }
    _changed();
  }

  /// Whether [message] can be deleted by itself. The introduction, which says
  /// this is an AI, and the helplines stay for as long as the conversation.
  static bool canDelete(CompanionMessage message) =>
      message.kind == CompanionMessageKind.text;

  /// Deletes one message. A question still being answered takes its answer
  /// with it.
  Future<void> deleteMessage(String id) async {
    final shown = snapshot.conversation;
    final message = shown.where((m) => m.id == id).firstOrNull;
    if (message == null || !canDelete(message)) return;
    final question = shown
        .where((m) => !m.fromCompanion && m.kind == CompanionMessageKind.text)
        .lastOrNull;
    if (question?.id == id) {
      if (_asking > 0) _stopAnswering();
      _failure = null;
    }
    _all = [
      for (final m in _all)
        if (m.id != id) m,
    ];
    final now = clock.now();
    _deletedAt = now;
    _store?.setInt(kCompanionDeletedKey, now.toUtc().millisecondsSinceEpoch);
    _saveConversation();
    _changed();
    await plan();
  }

  void _remember(CompanionAnswer answer) {
    if (answer.remember.isEmpty) return;
    _notes = rememberNotes(
      _notes,
      answer.remember,
      now: clock.now(),
      newId: _newId,
      fromSennit: answer.fromSennit,
      fromOthers: answer.fromOthers,
    );
    _saveNotes();
  }

  /// Forgets one remembered note.
  void deleteNote(String id) {
    _notes = [
      for (final n in _notes)
        if (n.id != id) n,
    ];
    _saveNotes();
    _changed();
  }

  /// Forgets everything: the conversation and the memory. The introduction
  /// comes again while the companion is on.
  Future<void> deleteAll() async {
    _stopAnswering();
    await _notices.cancel();
    _all = [];
    _notes = [];
    _openCards = {};
    _failure = null;
    _store
      ?..remove(kCompanionConversationKey)
      ..remove(kCompanionMemoryKey)
      ..remove(kCompanionReadKey)
      ..remove(kCompanionDraftKey)
      ..remove(kCompanionOpenCardsKey)
      ..remove(kCompanionDeletedKey);
    _readAt = null;
    _deletedAt = null;
    _changed();
    await switched();
  }

  /// A backup was restored under this service: reads everything again, before
  /// the next save would put the old conversation back over the restored one.
  ///
  /// A message prepared for later is taken back. In an archive it is another
  /// device's, which has the notification for it and this one has not.
  Future<void> restored() async {
    if (_disposed) return;
    _stopAnswering();
    _failure = null;
    _load();
    await _drop();
    _changed();
    await switched();
  }

  // ---- messages to other people --------------------------------------------

  @override
  List<({String id, String text, DateTime at, CompanionSendCard card})>
  get cards => [
    for (final m in _all)
      if (m.card case final card?)
        (id: m.id, text: m.text, at: m.at, card: card),
  ];

  /// Shows a message to somebody else in the conversation, and returns the
  /// line's id.
  @override
  String addCard(CompanionSendCard card, String text) {
    final id = _newId();
    _all = [
      ..._all,
      CompanionMessage(
        id: id,
        fromCompanion: true,
        text: text,
        at: clock.now(),
        kind: CompanionMessageKind.sendCard,
        card: card,
      ),
    ];
    _noteOpen(id, card);
    _saveConversation();
    _changed();
    return id;
  }

  /// Shows the change of a setting that is kept as [change].
  void addSettingCard(String change) {
    _all = [
      ..._all,
      CompanionMessage(
        id: _newId(),
        fromCompanion: true,
        text: '',
        at: clock.now(),
        kind: CompanionMessageKind.settingCard,
        setting: change,
      ),
    ];
    _saveConversation();
    _changed();
  }

  /// The cards of this device that wait for a tap.
  Set<String> _openCards = {};

  /// Stored before anything else happens to the card: one that is no longer
  /// waiting must never be found waiting again.
  void _noteOpen(String id, CompanionSendCard card) {
    final waits = card.status == CompanionCardStatus.pending;
    if (waits == _openCards.contains(id)) return;
    _openCards = waits ? {..._openCards, id} : ({..._openCards}..remove(id));
    _store?.setJson(kCompanionOpenCardsKey, {'ids': _openCards.toList()});
  }

  static CompanionMessage _withCard(
    CompanionMessage message,
    CompanionSendCard card, {
    String? text,
  }) => CompanionMessage(
    id: message.id,
    fromCompanion: true,
    text: text ?? message.text,
    at: message.at,
    kind: message.kind,
    card: card,
  );

  /// Stores [card], and [text] when it was edited, on the line with [id].
  @override
  void updateCard(String id, CompanionSendCard card, {String? text}) {
    _noteOpen(id, card);
    _all = [
      for (final m in _all)
        m.id == id && m.card != null ? _withCard(m, card, text: text) : m,
    ];
    _saveConversation();
    _changed();
  }

  // ---- writing first --------------------------------------------------------

  /// Takes back a prepared message and its notification.
  Future<void> _drop() async {
    final pending = prepared;
    if (pending == null) return;
    _all = [
      for (final m in _all)
        if (m.id != pending.id) m,
    ];
    _saveConversation();
    await _notices.cancel();
  }

  /// Delivers what is due, prepares what is near and sets the next wake.
  /// Called at launch, on resume, after anything changes and by its own
  /// timer.
  Future<void> plan() async {
    _wake?.cancel();
    _wake = null;
    if (_disposed || !active) return;
    if (!_enabled()) {
      await _drop();
      return;
    }
    final now = clock.now();
    final pending = prepared;
    final said = [
      for (final m in _all)
        if (m.id != pending?.id) m,
    ];
    final next = nextReachOut(
      enabled: true,
      settings: _settings,
      conversation: said,
      since: _deletedAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      offsetAt: _offsetAt,
    );
    if (pending != null) {
      final still =
          next != null &&
          !inQuietHours(
            localMinuteOfDay(pending.at, _offsetAt),
            _settings.quietStart,
            _settings.quietEnd,
          );
      if (!still) {
        await _drop();
      } else {
        _wakeAt(pending.at);
        return;
      }
    }
    if (next == null) return;
    final ahead = next.difference(now);
    if (ahead > const Duration(hours: 36)) {
      _wakeAt(next.subtract(const Duration(hours: 36)));
      return;
    }
    if (!_mayReachOut()) return;
    final last = _lastAttempt;
    if (_preparing ||
        (last != null && now.difference(last) < const Duration(minutes: 30))) {
      _wakeAt(now.add(const Duration(minutes: 30)));
      return;
    }
    await _prepare(next);
  }

  Future<void> _prepare(DateTime planned) async {
    _preparing = true;
    _lastAttempt = clock.now();
    try {
      final now = clock.now();
      var at = planned.isAfter(now) ? planned : now;
      // Due now but inside the quiet hours: their end.
      at = outOfQuietHours(at, _settings, _offsetAt);
      final local = at.toUtc().add(_offsetAt(at));
      final said = snapshot.conversation;
      final askedAs = name;
      CompanionResult result;
      try {
        result = await _write(
          said,
          task: companionReachOutTask(
            when: companionWhenPhrase(local),
            hasHistory: said.any((m) => !m.fromCompanion) || _notes.isNotEmpty,
          ),
          background: true,
        );
      } on Object catch (error) {
        debugPrint('weft: companion: reach-out failed (${error.runtimeType})');
        return;
      }
      final answer = result.answer;
      // Switched off, or the user wrote, while it was being written.
      if (_disposed || !_enabled() || answer == null) return;
      final text = answer.text;
      if (said.length != snapshot.conversation.length) return;
      // Renamed meanwhile: it may sign with the old name.
      if (askedAs != name) return;
      final message = CompanionMessage(
        id: _newId(),
        fromCompanion: true,
        text: text,
        at: at,
        reachOut: true,
        fromSennit: answer.fromSennit,
        fromOthers: answer.fromOthers,
      );
      _all = [..._all, message];
      _saveConversation();
      _remember(answer);
      final notice = CompanionNotice(
        title: _words().noticeTitle(name),
        body: _showPreviews() ? text : _words().hiddenBody,
        at: at,
      );
      if (at.difference(clock.now()) < const Duration(minutes: 1)) {
        await _notices.show(notice);
        _changed();
      } else {
        await _notices.schedule(notice);
        _wakeAt(at);
      }
      debugPrint('weft: companion: reach-out prepared');
    } finally {
      _preparing = false;
    }
  }

  void _wakeAt(DateTime at) {
    _wake?.cancel();
    var delay = at.difference(clock.now());
    if (delay.isNegative) delay = Duration.zero;
    // A timer far out drifts with sleep and clock changes.
    if (delay > const Duration(hours: 6)) delay = const Duration(hours: 6);
    _wake = Timer(delay + const Duration(seconds: 1), () {
      _changed();
      unawaited(plan());
    });
  }

  /// Takes back what was queued: signing out.
  Future<void> clear() async {
    _wake?.cancel();
    _wake = null;
    _stopAnswering();
    await _drop();
  }

  void dispose() {
    _disposed = true;
    _wake?.cancel();
    _showHeld();
    unawaited(_changes.close());
  }
}
