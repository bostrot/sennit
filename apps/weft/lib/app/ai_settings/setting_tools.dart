import 'dart:async';
import 'dart:math' show max;

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/weft_mcp.dart';

import '../localisation.dart';
import 'setting_catalogue.dart';
import 'setting_changes.dart';
import 'setting_control.dart';
import 'setting_request.dart';
import 'setting_spec.dart';
import 'setting_text.dart';

/// How long a program's call waits for the user's tap. Most clients give up
/// on a call after a minute.
const Duration kSettingAnswerTime = Duration(seconds: 50);

/// The most changes for one answer of the assistant.
const int kSettingChangesPerAnswer = 5;

/// The most cards for one answer that only lead to a page.
const int kSettingPagesPerAnswer = 2;

/// How long "undo that" means the last change.
const Duration kSettingUndoByWords = Duration(hours: 1);

/// The most changes a program may ask for in an hour, and have waiting.
const int kProgramSettingChangesPerHour = 30;
const int kProgramSettingChangesWaiting = 3;

/// The most settings [SettingTools.find] tells of at once.
const int _found = 6;

/// The settings tools, for the assistant and for programs: the same
/// catalogue, the same three levels.
///
/// The assistant gets one for each answer, with [request]: what the user
/// themselves said in the message being answered. Without words of theirs
/// that name the setting nothing is changed, whatever the model believes to
/// have read; see [SettingRequest]. A program has no such message. It has its
/// own permission, which is off until the user gives it.
class SettingTools implements WeftMcpSettings {
  SettingTools(
    this._ref, {
    this.request,
    this.readOthers,
    this.seesOthersText,
    required this.chats,
    this.show,
    this.answerTime = kSettingAnswerTime,
  });

  final Ref _ref;

  /// Null for programs.
  final SettingRequest? request;

  /// Whether this answer has already read what others wrote.
  final bool Function()? readOthers;

  /// Whether the model has words of others in front of it, from this answer
  /// or an earlier one. Then the user confirms every change.
  final bool Function()? seesOthersText;

  /// The chats the caller may know of.
  final List<Chat> Function() chats;

  /// Puts a card for a change in the assistant's chat.
  final void Function(SettingChange change)? show;
  final Duration answerTime;

  final Map<String, List<DateTime>> _asked = {};
  int _changes = 0;
  int _pages = 0;

  bool get _forAssistant => request != null;

  SettingChanges get _ledger => _ref.read(settingChangesProvider.notifier);

  List<SettingSpec> get _here => [
    for (final spec in settingCatalogue)
      if (spec.available?.call(_ref) ?? true) spec,
  ];

  // ---- finding ----------------------------------------------------------------

  @override
  Future<McpSettingsResult> find(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final query = '${args['query'] ?? ''}'.trim();
    if (query.isEmpty) {
      return McpSettingsResult(
        McpSettingsStatus.listed,
        'Pass what the setting is about as query. These can be changed: '
        '${[for (final spec in _here)
          if (spec.changeable) spec.id].join(', ')}.',
      );
    }
    final found = _matching(query).take(_found).toList();
    if (found.isEmpty) {
      return const McpSettingsResult(
        McpSettingsStatus.listed,
        'No setting is called that. Try another word.',
      );
    }
    final l10n = weftPlatformL10n();
    return McpSettingsResult(
      McpSettingsStatus.listed,
      'Change one with change_setting and its id.',
      data: {
        'settings': [for (final spec in found) _described(spec, l10n)],
      },
    );
  }

  Map<String, Object?> _described(SettingSpec spec, AppL10n l10n) {
    final control = spec.control;
    if (spec.risk == SettingRisk.never || control == null) {
      // Not even what it is set to.
      return {
        'id': spec.id,
        'name': spec.name(l10n),
        'only': 'the user, on its page in Sennit',
      };
    }
    final value = spec.perChat ? null : _ledger.current(spec, null);
    return {
      'id': spec.id,
      'name': spec.name(l10n),
      'about': ?spec.about?.call(l10n),
      if (value != null) 'value': _plain(control, value),
      'can_be': control.allowed,
      'for': spec.scope,
      if (_ledger.asks(spec, null)) 'needs': "the user's tap in Sennit",
    };
  }

  /// [value] for a model: the same words [SettingControl.parse] takes.
  static String _plain(SettingControl control, Object value) =>
      switch (control) {
        ToggleControl() => value == true ? 'on' : 'off',
        ChoiceControl() => '$value'.split(' ').first,
        _ => control.show(lookupAppL10n(_english), value),
      };

  static final _english = AppL10n.supportedLocales.firstWhere(
    (l) => l.languageCode == 'en',
  );

  /// The settings [query] may mean, the likeliest first.
  List<SettingSpec> _matching(String query) {
    final scored = [
      for (final spec in _here)
        if (_score(spec, query) case final score when score > 0)
          (spec: spec, score: score),
    ]..sort((a, b) => b.score.compareTo(a.score));
    return [for (final (:spec, score: _) in scored) spec];
  }

  double _score(SettingSpec spec, String query) {
    if (spec.id == query) return 10;
    final words = wordsOf(query);
    if (words.join(' ') == wordsOf(spec.id).join(' ')) return 9;
    var best = 0.0;
    for (final l10n in settingLanguages) {
      final name = spec.name(l10n);
      if (wordsOf(name).join(' ') == words.join(' ')) return 8;
      // Either way round: a query is often shorter than the name.
      final asked = phraseIn(query, name);
      if (asked == 1) best = best < 4 ? 4 : best;
      final said = phraseIn(name, query);
      if (said == 1) best = best < 5 ? 5 : best;
      if (said >= 0.5 && best < 1 + said) best = 1 + said;
      if (best < 2 && spec.about != null) {
        if (phraseIn(query, spec.about!(l10n)) == 1) best = 2;
      }
    }
    if (saysAnyOf(query, spec.words) && best < 6) best = 6;
    if (best < 3 && spec.words.split('|').any((w) => phraseIn(query, w) == 1)) {
      best = 3;
    }
    return best;
  }

  /// The one setting [name] means, or null and the ones it may be.
  (SettingSpec?, List<SettingSpec>) _resolve(String name) {
    final found = _matching(name);
    if (found.isEmpty) return (null, const []);
    final top = _score(found.first, name);
    final equal = [
      for (final spec in found)
        if (_score(spec, name) == top) spec,
    ];
    if (equal.length == 1 && top >= 4) return (equal.single, const []);
    // "Mute" and "text size" are of the app and of one chat, or of messages:
    // what the user said decides.
    final said = request?.words;
    if (said != null) {
      final meant = [
        for (final spec in equal)
          if (saysAnyOf(said, spec.words)) spec,
      ];
      if (meant.length == 1) return (meant.single, const []);
    }
    return (null, found.take(_found).toList());
  }

  // ---- changing ---------------------------------------------------------------

  @override
  Future<McpSettingsResult> change(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final name = '${args['setting'] ?? ''}'.trim();
    final text = '${args['value'] ?? ''}'.trim();
    // Before anything is looked up: a model that was told to by a message
    // learns nothing either.
    if (_notAsked() case final why?) return McpSettingsResult.refused(why);
    final (spec, candidates) = _resolve(name);
    if (spec == null) {
      return McpSettingsResult.refused(
        candidates.isEmpty
            ? 'There is no such setting. Nothing was changed. Look for it '
                  'with find_settings.'
            : 'Nothing was changed. Which one? '
                  '${candidates.map((s) => s.id).join(', ')}.',
      );
    }
    final control = spec.control;
    final request = this.request;

    final parsed = control == null || spec.risk == SettingRisk.never
        ? null
        : control.parse(
            text,
            current: spec.perChat ? null : _ledger.current(spec, null),
          );
    if (request != null && !_names(request, spec, parsed?.value)) {
      return McpSettingsResult.refused(
        SettingRequest.notAsked,
        setting: spec.id,
      );
    }

    // Never by anything but the user, whoever asks.
    if (spec.risk == SettingRisk.never || control == null) {
      return _leadTo(spec);
    }
    final after = parsed?.value;
    if (after == null) {
      return McpSettingsResult.refused(
        'Nothing was changed. ${parsed?.problem ?? ''}',
        setting: spec.id,
      );
    }
    Chat? chat;
    if (spec.perChat) {
      final (found, problem) = _chatMeant('${args['chat'] ?? ''}');
      if (found == null) {
        return McpSettingsResult.refused(problem!, setting: spec.id);
      }
      chat = found;
    }

    final before = _ledger.current(spec, chat?.id);
    if (before == null) {
      return McpSettingsResult.refused(
        'Nothing was changed. This only means something once the setting it '
        'belongs to is on, such as quiet hours.',
        setting: spec.id,
      );
    }
    if (_alreadyDone(spec, chat) case final done?) return done;
    final said = request == null
        ? _Said.yes
        : _saidValue(request, spec, control, before, after, chat);
    if (said == _Said.other) {
      return McpSettingsResult.refused(
        'Nothing was changed: that is not what the user asked for. They said '
        '"${request!.words}".',
        setting: spec.id,
      );
    }
    if (SettingControl.same(before, after)) {
      return McpSettingsResult(
        McpSettingsStatus.unchanged,
        'It is set to that already: ${_plain(control, after)}.',
        setting: spec.id,
      );
    }
    if (!control.ready(_ref, after)) {
      return McpSettingsResult.refused(
        'Nothing was changed: that has to be set up first, by the user, on '
        'its page in Sennit.',
        setting: spec.id,
      );
    }
    if (_saidNo(caller, spec, chat?.id) ?? _overLimit(caller) case final why?) {
      return McpSettingsResult.refused(why, setting: spec.id);
    }

    final client = _forAssistant ? null : caller.label;
    final clientId = _forAssistant ? null : caller.id;
    final fromTo =
        'from ${_plain(control, before)} to ${_plain(control, after)}';
    if (_ledger.asks(spec, after, chatId: chat?.id, program: !_forAssistant) ||
        said == _Said.no ||
        (seesOthersText?.call() ?? false)) {
      final waiting = _ledger.ask(
        spec,
        after,
        chatId: chat?.id,
        chatTitle: chat?.title,
        client: client,
        clientId: clientId,
        message: request?.message,
      );
      if (!_forAssistant) return _answerTo(waiting, spec, fromTo);
      show?.call(waiting);
      return McpSettingsResult(
        McpSettingsStatus.waitingForUser,
        'Not changed yet ($fromTo). The user has to tap Change on the card '
        'in this chat. Tell them, and do not call again.',
        setting: spec.id,
      );
    }
    final done = await _ledger.change(
      spec,
      after,
      chatId: chat?.id,
      chatTitle: chat?.title,
      client: client,
      clientId: clientId,
      message: request?.message,
    );
    if (done.status != SettingChangeStatus.changed) {
      return McpSettingsResult.refused(
        'It could not be changed. Nothing was changed.',
        setting: spec.id,
      );
    }
    _forAssistant
        ? show?.call(done)
        : _ref.read(programSettingNoteProvider.notifier).show(done);
    return McpSettingsResult(
      McpSettingsStatus.changed,
      'Changed $fromTo. The user can undo it in Sennit.',
      setting: spec.id,
    );
  }

  McpSettingsResult _leadTo(SettingSpec spec) {
    final request = this.request;
    if (request == null) {
      return McpSettingsResult(
        McpSettingsStatus.onlyUser,
        spec.risk == SettingRisk.never
            ? 'Not changed. No program can change this: it protects the '
                  "user's account, devices or data. The user can, in "
                  "Sennit's settings."
            : 'Not changed. This has its own page in Sennit, and only the '
                  'user can change it there.',
        setting: spec.id,
      );
    }
    final cards = _forMessage.where(
      (c) => c.status == SettingChangeStatus.page,
    );
    if (!cards.any((c) => c.setting == spec.id)) {
      if (max(_pages, cards.length) >= kSettingPagesPerAnswer) {
        return McpSettingsResult(
          McpSettingsStatus.onlyUser,
          'Not changed. Only the user can change this, on its page in the '
          'settings. There are enough cards for one answer: tell them.',
          setting: spec.id,
        );
      }
      _pages++;
      show?.call(_ledger.leadTo(spec, message: request.message));
    }
    return McpSettingsResult(
      McpSettingsStatus.onlyUser,
      'Not changed. Only the user can change this, on its page. A card '
      'in this chat opens it: tell them.',
      setting: spec.id,
    );
  }

  /// What the assistant did for this same message of the user's, in this
  /// answer or in one that was asked for again.
  Iterable<SettingChange> get _forMessage {
    final message = request?.message;
    return message == null
        ? const []
        : _ref
              .read(settingChangesProvider)
              .where((c) => c.client == null && c.message == message);
  }

  /// The answer when [spec] was already set for this message, or null. An
  /// answer that is asked for again does not do it twice.
  McpSettingsResult? _alreadyDone(SettingSpec spec, Chat? chat) {
    final before = _forMessage
        .where((c) => c.setting == spec.id && c.chatId == chat?.id)
        .lastOrNull;
    return switch (before?.status) {
      SettingChangeStatus.changed => McpSettingsResult(
        McpSettingsStatus.unchanged,
        'Already done for this message. Nothing was changed again.',
        setting: spec.id,
      ),
      SettingChangeStatus.waiting => McpSettingsResult(
        McpSettingsStatus.waitingForUser,
        'Not changed yet: the card for it is in this chat already, and waits '
        'for the user. Tell them.',
        setting: spec.id,
      ),
      SettingChangeStatus.undone ||
      SettingChangeStatus.refused => McpSettingsResult.refused(
        'Nothing was changed: the user did not want that, or took it back.',
        setting: spec.id,
      ),
      _ => null,
    };
  }

  /// Waits for the user's answer to a program's [change].
  Future<McpSettingsResult> _answerTo(
    SettingChange change,
    SettingSpec spec,
    String fromTo,
  ) async {
    final answered = Completer<SettingChangeStatus>();
    final listening = _ref.listen(settingChangesProvider, (_, changes) {
      for (final c in changes) {
        if (c.id == change.id &&
            c.status != SettingChangeStatus.waiting &&
            !answered.isCompleted) {
          answered.complete(c.status);
        }
      }
    });
    final timer = Timer(answerTime, () => _ledger.expire(change.id));
    try {
      return switch (await answered.future) {
        SettingChangeStatus.changed ||
        SettingChangeStatus.undone => McpSettingsResult(
          McpSettingsStatus.changed,
          'The user agreed. Changed $fromTo.',
          setting: spec.id,
        ),
        SettingChangeStatus.refused => McpSettingsResult(
          McpSettingsStatus.refused,
          'The user said no. Nothing was changed. Do not ask again.',
          setting: spec.id,
        ),
        SettingChangeStatus.expired => McpSettingsResult(
          McpSettingsStatus.timedOut,
          'The user did not answer in Sennit within ${answerTime.inSeconds} '
          'seconds. Nothing was changed, and the request is closed. Ask the '
          'user to open Sennit, then try again.',
          setting: spec.id,
        ),
        _ => McpSettingsResult.refused(
          'It could not be changed. Nothing was changed.',
          setting: spec.id,
        ),
      };
    } finally {
      timer.cancel();
      listening.close();
    }
  }

  // ---- undoing ----------------------------------------------------------------

  @override
  Future<McpSettingsResult> undo(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final request = this.request;
    if (_notAsked() case final why?) return McpSettingsResult.refused(why);
    if (request != null && !request.asksUndo) {
      return const McpSettingsResult.refused(SettingRequest.notAsked);
    }
    final message = request?.message;
    final changes = _ref.read(settingChangesProvider);
    if (message != null && changes.any((c) => c.undoneFor == message)) {
      return const McpSettingsResult(
        McpSettingsStatus.unchanged,
        'Already undone for this message. Nothing was changed again.',
      );
    }
    final mine = [
      for (final change in changes)
        if (change.status == SettingChangeStatus.changed &&
            change.undoes == null &&
            (_forAssistant
                ? change.client == null
                : change.clientId == caller.id))
          change,
    ].lastOrNull;
    final spec = mine == null ? null : settingById(mine.setting);
    if (mine == null || spec == null) {
      return const McpSettingsResult.refused('There is nothing to undo.');
    }
    if (request != null && !_meansUndoOf(request, mine, spec)) {
      return McpSettingsResult.refused(
        'Nothing was undone: the last change was ${spec.id}, and it is not '
        'clear that the user means it. They can undo it in the list of '
        'changes in the AI settings.',
        setting: spec.id,
      );
    }
    if (mine.mixed) {
      return McpSettingsResult.refused(
        'Nothing was undone: only the user can, in the list of changes in the '
        'AI settings.',
        setting: spec.id,
      );
    }
    if (!_ledger.canUndo(mine)) {
      return McpSettingsResult.refused(
        'It was changed again since then, so nothing was undone.',
        setting: spec.id,
      );
    }
    final control = spec.control!;
    final before = mine.before!;
    final fromTo =
        'from ${_plain(control, mine.after!)} to ${_plain(control, before)}';
    if (_saidNo(caller, spec, mine.chatId) case final why?) {
      return McpSettingsResult.refused(why, setting: spec.id);
    }
    if (_ledger.asks(
          spec,
          before,
          chatId: mine.chatId,
          program: !_forAssistant,
        ) ||
        (seesOthersText?.call() ?? false)) {
      // Back to online for everyone is a change like any other.
      if (_overLimit(caller) case final why?) {
        return McpSettingsResult.refused(why, setting: spec.id);
      }
      final waiting = _ledger.ask(
        spec,
        before,
        chatId: mine.chatId,
        chatTitle: mine.chatTitle,
        client: mine.client,
        clientId: mine.clientId,
        message: message,
        undoes: mine.id,
      );
      if (!_forAssistant) return _answerTo(waiting, spec, fromTo);
      show?.call(waiting);
      return McpSettingsResult(
        McpSettingsStatus.waitingForUser,
        'Not undone yet ($fromTo). The user has to tap Change on the card '
        'in this chat. Tell them.',
        setting: spec.id,
      );
    }
    if (!await _ledger.undo(mine.id, message: message)) {
      return McpSettingsResult.refused(
        'It could not be undone.',
        setting: spec.id,
      );
    }
    return McpSettingsResult(
      McpSettingsStatus.undone,
      'Undone: $fromTo.',
      setting: spec.id,
    );
  }

  // ---- who asked ----------------------------------------------------------------

  /// Why nothing at all may be changed now, or null.
  String? _notAsked() {
    final request = this.request;
    if (request == null) return null;
    if (readOthers?.call() ?? false) return SettingRequest.tooLate;
    return request.refusal;
  }

  /// Whether the user's words take back [change], the last one: soon after
  /// it, and about nothing else. "Undo the reminder for Ben" is no setting.
  bool _meansUndoOf(
    SettingRequest request,
    SettingChange change,
    SettingSpec spec,
  ) {
    if (clock.now().difference(change.at) > kSettingUndoByWords) return false;
    final of = request.undoOf;
    if (of.isEmpty) return true;
    final chat = change.chatTitle;
    return spec.isMeantBy(of, value: change.before) ||
        spec.isMeantBy(of, value: change.after) ||
        chat != null && phraseIn(chat, of) == 1;
  }

  /// Why a program may not ask for [spec] now, or null: the user said no to
  /// it not long ago.
  String? _saidNo(McpApiKey caller, SettingSpec spec, String? chatId) {
    if (_forAssistant) return null;
    final now = clock.now();
    return _ref
            .read(settingChangesProvider)
            .any(
              (c) =>
                  c.setting == spec.id &&
                  c.chatId == chatId &&
                  c.clientId == caller.id &&
                  SettingChanges.holds(c, now),
            )
        ? 'Nothing was changed: the user said no to this. Do not ask again '
              'today.'
        : null;
  }

  /// Whether the user's own words are about [spec].
  bool _names(SettingRequest request, SettingSpec spec, Object? value) {
    if (spec.isMeantBy(request.words, value: value)) return true;
    // "Even bigger", right after "make the text bigger".
    final steps = switch (spec.control) {
      NumberControl() => true,
      ChoiceControl(:final ordered) => ordered,
      _ => false,
    };
    if (!steps || request.saysMore == request.saysLess) return false;
    final last = [
      for (final change in _ref.read(settingChangesProvider))
        if (change.client == null &&
            change.status == SettingChangeStatus.changed)
          change,
    ].lastOrNull;
    return last != null &&
        last.setting == spec.id &&
        spec.risk == SettingRisk.harmless &&
        clock.now().difference(last.at) < const Duration(minutes: 10);
  }

  /// Whether the user's words say [after], leave the value open, or say
  /// another one.
  _Said _saidValue(
    SettingRequest request,
    SettingSpec spec,
    SettingControl control,
    Object before,
    Object after,
    Chat? chat,
  ) {
    final words = request.words;
    final onOrOff = request.onOrOff;
    final more = request.saysMore;
    final either = more != request.saysLess;
    _Said only(bool yes) => yes ? _Said.yes : _Said.no;
    _Said exactly(bool yes) => yes ? _Said.yes : _Said.other;
    switch (control) {
      case ToggleControl():
        return onOrOff == null
            ? only(after == true)
            : exactly(after == onOrOff);
      case ChoiceControl(:final options, :final ordered):
        if (onOrOff == false) {
          // "Turn off dark mode" is not "dark".
          return const {'off', 'never', 'hidden'}.contains(after)
              ? _Said.yes
              : options.any((o) => o.id == after && o.namedIn(words))
              ? _Said.other
              : _Said.no;
        }
        final named = [
          for (final o in options)
            if (o.namedIn(words)) o.id,
        ];
        if (named.isNotEmpty) return exactly(named.contains(after));
        final from = options.indexWhere((o) => o.id == before);
        if (!ordered || !either || from < 0) return _Said.no;
        final by = options.indexWhere((o) => o.id == after) - from;
        return by == 0
            ? _Said.no
            : by > 0 != more
            ? _Said.other
            : only(by.abs() == 1);
      case NumberControl():
        if (control.parse(words, current: before).value == after) {
          return _Said.yes;
        }
        final by = (after as num) - (before as num);
        return either && by != 0 && by > 0 != more ? _Said.other : _Said.no;
      case HoursControl():
        final times = clockTimesIn(words);
        if (times.length == 2) {
          return exactly(SettingControl.same(times, after));
        }
        if (onOrOff != null && onOrOff == (after == false)) return _Said.other;
        return only(after == false && onOrOff == false);
      case TimeControl():
        final times = clockTimesIn(words);
        return times.length == 1 ? exactly(times.single == after) : _Said.no;
      case MuteControl():
        final lifts = saysAnyOf(words, kUnmuteWords);
        if (after == false) return only(lifts || onOrOff == false);
        if (lifts) return _Said.other;
        final title = chat?.title ?? '';
        final until = control.saidIn(words, [
          ...settingAskWords,
          ...spec.words.split('|'),
          title,
          ...title.split(RegExp(r'\s+')),
        ]);
        return switch ((until, after)) {
          (null, _) => _Said.no,
          (final int said, final int given) => exactly(
            (said - given).abs() < const Duration(minutes: 2).inMilliseconds,
          ),
          _ => exactly(until == after),
        };
    }
  }

  /// The chat a change is for. For the assistant only one that the user
  /// named themselves.
  (Chat?, String?) _chatMeant(String given) {
    const which =
        'Nothing was changed: it is not clear which chat. Ask the user for '
        'its name, and pass it as chat.';
    final all = chats();
    final request = this.request;
    if (request == null) {
      for (final chat in all) {
        if (chat.id == given) return (chat, null);
      }
    }
    final wanted = wordsOf(given);
    if (wanted.isEmpty) return (null, which);
    bool said(List<String> words) {
      if (request == null) return true;
      final own = wordsOf(request.words);
      return words.every(own.contains) ||
          saysAnyOf(request.words, words.join(' '));
    }

    if (!said(wanted)) return (null, which);
    final exact = [
      for (final chat in all)
        if (wordsOf(chat.title).join(' ') == wanted.join(' ')) chat,
    ];
    final near = exact.isNotEmpty
        ? exact
        : [
            for (final chat in all)
              if (wanted.every(wordsOf(chat.title).contains)) chat,
          ];
    return near.length == 1
        ? (near.single, null)
        : (
            null,
            near.isEmpty
                ? 'Nothing was changed: there is no chat of that name.'
                : 'Nothing was changed: ${near.length} chats have that name. '
                      'Ask the user for the full name.',
          );
  }

  String? _overLimit(McpApiKey caller) {
    if (_forAssistant) {
      final made = _forMessage
          .where((c) => c.status != SettingChangeStatus.page)
          .length;
      return max(_changes++, made) < kSettingChangesPerAnswer
          ? null
          : 'Nothing was changed: that is enough for one answer. Ask the '
                'user before you go on.';
    }
    final now = clock.now();
    final asked = _asked.putIfAbsent(caller.id, () => [])
      ..removeWhere((at) => now.difference(at) > const Duration(hours: 1));
    if (asked.length >= kProgramSettingChangesPerHour) {
      return 'Nothing was changed: too many changes in an hour. Try later.';
    }
    final waiting = _ref
        .read(waitingSettingChangesProvider)
        .where((c) => c.clientId == caller.id);
    if (waiting.length >= kProgramSettingChangesWaiting) {
      return 'Nothing was changed: the user has not answered your earlier '
          'requests yet.';
    }
    asked.add(now);
    return null;
  }
}

/// What the user's words say about a value.
enum _Said {
  yes,

  /// Nothing, or nothing clear: they confirm it.
  no,

  /// Another one.
  other,
}
