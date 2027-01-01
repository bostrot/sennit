import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/companion/companion_tools.dart';
import '../localisation.dart';
import '../outgoing_notices.dart';
import '../stores.dart';
import 'setting_catalogue.dart';
import 'setting_control.dart';
import 'setting_spec.dart';

/// Every change of a setting by the assistant or a program, and what waits
/// for the user. On this device only, in no backup and in no sync: a change
/// that waits here is agreed to here.
const String kSettingChangesKey = 'companion.setting_changes';

/// How long a program may not ask for a setting again after a no.
const Duration kSettingNoHolds = Duration(days: 1);

/// The longest that messages are silent without the user's tap: each day for
/// all of them, and for one chat, when the user names the end ("until
/// tomorrow") and when a program does.
const Duration kLongestQuiet = Duration(hours: 12);
const Duration kLongestMute = Duration(hours: 36);
const Duration kLongestProgramMute = Duration(hours: 12);

/// How many times in a day one of them is set without it.
const int kSilencesPerDay = 3;

/// A name from outside on a card: one line, without signs that nobody sees
/// or that turn the line around, and not longer than a card has room for.
String cleanName(String name) {
  final line = companionVisibleText(
    name.replaceAll(RegExp(r'[\s\u0085\u2028\u2029]+'), ' '),
  );
  return line.characters.length > 60 ? '${line.characters.take(60)}…' : line;
}

/// Where a change stands.
enum SettingChangeStatus {
  /// The user has it in front of them. Nothing is changed.
  waiting,
  changed,

  /// Taken back.
  undone,

  /// The user said no.
  refused,

  /// Nobody answered in time.
  expired,

  /// It could not be done.
  failed,

  /// Nothing to change it with but its page: the card leads there.
  page,
}

/// One change of one setting.
@immutable
class SettingChange {
  const SettingChange({
    required this.id,
    required this.setting,
    required this.at,
    required this.status,
    this.before,
    this.after,
    this.kept,
    this.chatId,
    this.chatTitle,
    this.client,
    this.clientId,
    this.message,
    this.undoes,
    this.undoneFor,
    this.mixed = false,
  });

  static SettingChange? fromJson(Object? json) {
    if (json is! Map) return null;
    final (id, setting, at) = (json['id'], json['setting'], json['at']);
    if (id is! String || setting is! String || at is! int) return null;
    // Unknown is not something to say yes to, or to undo.
    var status = SettingChangeStatus.failed;
    for (final s in SettingChangeStatus.values) {
      if (s.name == json['status']) status = s;
    }
    String? text(String key) => switch (json[key]) {
      final String s => s,
      _ => null,
    };
    return SettingChange(
      id: id,
      setting: setting,
      at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      // The program that asked is gone with the call that asked.
      status: status == SettingChangeStatus.waiting && json['client'] != null
          ? SettingChangeStatus.expired
          : status,
      before: json['before'],
      after: json['after'],
      kept: switch (json['kept']) {
        final Map<Object?, Object?> kept => kept.cast<String, Object?>(),
        _ => null,
      },
      chatId: text('chat'),
      chatTitle: text('chat_title'),
      client: text('client'),
      clientId: text('client_id'),
      message: text('message'),
      undoes: text('undoes'),
      undoneFor: text('undone_for'),
      mixed: json['mixed'] == true,
    );
  }

  final String id;

  /// The [SettingSpec.id].
  final String setting;
  final DateTime at;
  final SettingChangeStatus status;

  /// What it was set to, and is set to with the change.
  final Object? before;
  final Object? after;

  /// All that was stored with [before]: see [SettingKeep].
  final Map<String, Object?>? kept;

  /// The chat a setting of one chat is about.
  final String? chatId;
  final String? chatTitle;

  /// The program that asked, by the name the user gave its key; null for the
  /// assistant.
  final String? client;
  final String? clientId;

  /// The user's message it was made for.
  final String? message;

  /// The change this one would take back.
  final String? undoes;

  /// The user's message it was taken back for.
  final String? undoneFor;

  /// Whether it stands for changes of more than one of them: only the user
  /// takes it back.
  final bool mixed;

  /// Whether something was set, rather than asked for or shown.
  bool get made =>
      undoes == null &&
      (status == SettingChangeStatus.changed ||
          status == SettingChangeStatus.undone);

  bool _sameThing(SettingChange other) =>
      setting == other.setting && chatId == other.chatId;

  SettingChange copyWith({
    SettingChangeStatus? status,
    DateTime? at,
    Object? before,
    Map<String, Object?>? kept,
    String? undoneFor,
    bool? mixed,
  }) => SettingChange(
    id: id,
    setting: setting,
    at: at ?? this.at,
    status: status ?? this.status,
    before: before ?? this.before,
    after: after,
    kept: kept ?? this.kept,
    chatId: chatId,
    chatTitle: chatTitle,
    client: client,
    clientId: clientId,
    message: message,
    undoes: undoes,
    undoneFor: undoneFor ?? this.undoneFor,
    mixed: mixed ?? this.mixed,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'setting': setting,
    'at': at.toUtc().millisecondsSinceEpoch,
    'status': status.name,
    'before': ?before,
    'after': ?after,
    'kept': ?kept,
    'chat': ?chatId,
    'chat_title': ?chatTitle,
    'client': ?client,
    'client_id': ?clientId,
    'message': ?message,
    'undoes': ?undoes,
    'undone_for': ?undoneFor,
    if (mixed) 'mixed': true,
  };
}

/// The changes, oldest first, and the only place that makes or undoes one.
class SettingChanges extends Notifier<List<SettingChange>> {
  /// The most changes, and the most lines that changed nothing. Neither
  /// takes the other's place.
  static const int _keptChanges = 60;
  static const int _keptOthers = 40;
  int _count = 0;

  @override
  List<SettingChange> build() {
    final list = storesOrNull(
      ref,
    )?.settings.getJson(kSettingChangesKey)?['changes'];
    return [
      if (list is List)
        for (final raw in list) ?SettingChange.fromJson(raw),
    ];
  }

  SettingChange? byId(String id) {
    for (final change in state) {
      if (change.id == id) return change;
    }
    return null;
  }

  /// What is set now.
  Object? current(SettingSpec spec, String? chatId) =>
      spec.control?.get(ref, chatId);

  SettingChange _new(
    SettingSpec spec,
    SettingChangeStatus status, {
    Object? after,
    String? chatId,
    String? chatTitle,
    String? client,
    String? clientId,
    String? message,
    String? undoes,
  }) {
    final now = clock.now();
    return SettingChange(
      id: 's${now.microsecondsSinceEpoch.toRadixString(36)}${_count++}',
      setting: spec.id,
      at: now.toUtc(),
      status: status,
      before: spec.risk == SettingRisk.never ? null : current(spec, chatId),
      after: after,
      kept: spec.changeable ? _keep(spec, chatId) : null,
      chatId: chatId,
      chatTitle: chatTitle == null ? null : cleanName(chatTitle),
      client: client == null ? null : cleanName(client),
      clientId: clientId,
      message: message,
      undoes: undoes,
    );
  }

  /// What else [after] starts, for the card.
  String? brings(SettingSpec spec, AppL10n l10n, Object after) =>
      spec.brings?.call(ref, l10n, after);

  Map<String, Object?>? _keep(SettingSpec spec, String? chatId) {
    final keep = spec.keep;
    if (keep != null) return keep.read(ref, chatId);
    final key = spec.ownKey;
    final settings = storesOrNull(ref)?.settings;
    return key == null || settings == null
        ? null
        : {'stored': settings.getString(key)};
  }

  /// Whether [after] is set only after the user's tap: because of what it is,
  /// or because the user wants to be asked every time.
  ///
  /// Read when it is needed, not before: the user may just have changed it.
  /// Without [after]: whether any value would.
  bool asks(
    SettingSpec spec,
    Object? after, {
    String? chatId,
    bool program = false,
  }) => companionToolAsks(
    mode: CompanionToolSettings.fromJson(
      storesOrNull(ref)?.settings.getJson(kCompanionToolsKey),
    ).mode,
    use: CompanionToolUse.setting,
    ownTap:
        spec.risk != SettingRisk.harmless ||
        after != null &&
            ((spec.tapFor?.call(ref, after) ?? false) ||
                spec.silences &&
                    _addsUp(spec, after, chatId, program: program)),
  );

  /// Whether [after] makes messages silent for too long, counted together
  /// with what was changed in the last day: one short time after another is
  /// a long one.
  bool _addsUp(
    SettingSpec spec,
    Object after,
    String? chatId, {
    required bool program,
  }) {
    if (after is! num && after is! List) return false;
    final now = clock.now();
    final recent = [
      for (final c in state)
        if (c.setting == spec.id && _silencedOn(c, now)) c,
    ];
    if (recent.length >= kSilencesPerDay) return true;
    if (after is num) {
      var length = after.toInt() - now.millisecondsSinceEpoch;
      for (final c in recent) {
        if (c.chatId != chatId) continue;
        if (c.after case final num until) {
          length += until.toInt() - c.at.millisecondsSinceEpoch;
        }
      }
      final most = program ? kLongestProgramMute : kLongestMute;
      return length > (most + const Duration(minutes: 1)).inMilliseconds;
    }
    final quiet = <int>{};
    for (final hours in [after, for (final c in recent) c.after]) {
      if (hours case [final num start, final num end]) {
        final from = start.toInt();
        for (var m = 0; m < (end.toInt() - from) % 1440; m++) {
          quiet.add((from + m) % 1440);
        }
      }
    }
    return quiet.length > kLongestQuiet.inMinutes;
  }

  /// Whether [change] made something silent within a day of [now].
  static bool _silencedOn(SettingChange change, DateTime now) =>
      change.made &&
      change.after != false &&
      (settingById(change.setting)?.silences ?? false) &&
      now.difference(change.at) < const Duration(days: 1);

  /// Keeps a card that leads to the page of [spec].
  SettingChange leadTo(SettingSpec spec, {String? message}) =>
      _add(_new(spec, SettingChangeStatus.page, message: message));

  /// Puts a change in front of the user.
  SettingChange ask(
    SettingSpec spec,
    Object after, {
    String? chatId,
    String? chatTitle,
    String? client,
    String? clientId,
    String? message,
    String? undoes,
  }) {
    // One question about one thing: the newest.
    for (final old in [...state]) {
      if (old.setting == spec.id &&
          old.chatId == chatId &&
          old.clientId == clientId) {
        expire(old.id);
      }
    }
    final change = _add(
      _new(
        spec,
        SettingChangeStatus.waiting,
        after: after,
        chatId: chatId,
        chatTitle: chatTitle,
        client: client,
        clientId: clientId,
        message: message,
        undoes: undoes,
      ),
    );
    if (change.client case final client?) {
      unawaited(ref.read(outgoingNoticesProvider).asksSetting(client));
    }
    return change;
  }

  /// Changes [spec], which has to be one that needs no tap.
  Future<SettingChange> change(
    SettingSpec spec,
    Object after, {
    String? chatId,
    String? chatTitle,
    String? client,
    String? clientId,
    String? message,
  }) async {
    if (asks(spec, after, chatId: chatId, program: clientId != null)) {
      throw StateError('${spec.id} is not changed without the user');
    }
    final change = _new(
      spec,
      SettingChangeStatus.changed,
      after: after,
      chatId: chatId,
      chatTitle: chatTitle,
      client: client,
      clientId: clientId,
      message: message,
    );
    final done = await _write(spec, after, chatId);
    return _add(
      done ? change : change.copyWith(status: SettingChangeStatus.failed),
    );
  }

  /// Changes being written: a second tap, or the end of the wait, finds
  /// them no longer waiting.
  final Set<String> _writing = {};

  /// The user's tap on a change that waits.
  Future<void> approve(String id) async {
    final waiting = byId(id);
    if (waiting?.status != SettingChangeStatus.waiting || !_writing.add(id)) {
      return;
    }
    final spec = settingById(waiting!.setting);
    final after = waiting.after;
    try {
      if (spec == null || !spec.changeable || after == null) {
        _put(waiting.copyWith(status: SettingChangeStatus.failed));
        return;
      }
      if (waiting.undoes case final undone?) {
        final done = await undo(undone, message: waiting.message);
        _putLast(
          waiting.copyWith(
            at: clock.now().toUtc(),
            status: done
                ? SettingChangeStatus.undone
                : SettingChangeStatus.failed,
          ),
        );
        return;
      }
      // As it is at the tap: that is what undoing goes back to.
      final change = waiting.copyWith(
        at: clock.now().toUtc(),
        before: current(spec, waiting.chatId),
        kept: _keep(spec, waiting.chatId),
      );
      final done = await _write(spec, after, waiting.chatId);
      _putLast(
        change.copyWith(
          status: done
              ? SettingChangeStatus.changed
              : SettingChangeStatus.failed,
        ),
      );
    } finally {
      _writing.remove(id);
    }
  }

  /// The user said no. Kept with the time of that, which is when it starts
  /// to hold.
  void refuse(String id) => _close(id, SettingChangeStatus.refused);

  /// Nobody said anything.
  void expire(String id) => _close(id, SettingChangeStatus.expired);

  void _close(String id, SettingChangeStatus status) {
    final change = byId(id);
    if (change?.status == SettingChangeStatus.waiting &&
        !_writing.contains(id)) {
      _put(change!.copyWith(status: status, at: clock.now().toUtc()));
    }
  }

  /// The key called [keyId] was revoked: what it still wants is off.
  void refuseAll(String keyId) {
    for (final change in [...state]) {
      if (change.clientId == keyId) refuse(change.id);
    }
  }

  /// Whether [change] can be taken back: it was made, and what it set is
  /// still set.
  bool canUndo(SettingChange change) {
    final spec = settingById(change.setting);
    return change.status == SettingChangeStatus.changed &&
        change.undoes == null &&
        change.before != null &&
        spec != null &&
        spec.changeable &&
        SettingControl.same(current(spec, change.chatId), change.after);
  }

  /// Puts back what was set before [id], with all that was stored with it.
  Future<bool> undo(String id, {String? message}) async {
    final change = byId(id);
    if (change == null || !canUndo(change)) return false;
    final spec = settingById(change.setting)!;
    final kept = change.kept;
    final keep = spec.keep;
    final bool done;
    if (keep != null && kept != null) {
      done = await _tried(spec, () => keep.putBack(ref, kept, change.chatId));
    } else {
      done = await _write(spec, change.before!, change.chatId);
      final key = spec.ownKey;
      final settings = storesOrNull(ref)?.settings;
      if (done && kept != null && key != null && settings != null) {
        switch (kept['stored']) {
          case final String stored:
            settings.setString(key, stored);
          case _:
            settings.remove(key);
        }
        ref.read(settingsRevisionProvider.notifier).bump();
      }
    }
    if (!done) return false;
    _put(
      change.copyWith(status: SettingChangeStatus.undone, undoneFor: message),
    );
    return true;
  }

  Future<bool> _write(SettingSpec spec, Object value, String? chatId) async {
    final control = spec.control;
    if (control == null || !spec.changeable) return false;
    return _tried(spec, () => control.set(ref, value, chatId));
  }

  Future<bool> _tried(SettingSpec spec, FutureOr<bool> Function() write) async {
    try {
      return await write();
    } on Object catch (error) {
      debugPrint(
        'weft: setting ${spec.id} was not changed (${error.runtimeType})',
      );
      return false;
    }
  }

  SettingChange _add(SettingChange change) {
    state = _tidy([...state, change]);
    _persist();
    return change;
  }

  /// [all] without the oldest, where there are too many.
  ///
  /// What still counts stays: a question, a no that still holds, what made
  /// something silent in the last day, and the newest change of each setting.
  /// An older change of the same setting goes into the next one, which then
  /// leads back to where the user had it.
  List<SettingChange> _tidy(List<SettingChange> all) {
    final now = clock.now();
    final list = [...all];
    var others = list.where((c) => !c.made).length - _keptOthers;
    list.removeWhere(
      (c) =>
          !c.made &&
          c.status != SettingChangeStatus.waiting &&
          !holds(c, now) &&
          others-- > 0,
    );
    var spare = list.where((c) => c.made).length - _keptChanges;
    for (var i = 0; i < list.length && spare > 0;) {
      final old = list[i];
      if (!old.made || _silencedOn(old, now)) {
        i++;
        continue;
      }
      if (old.status == SettingChangeStatus.changed) {
        final next = list.indexWhere(
          (c) => c.made && c.status == old.status && c._sameThing(old),
          i + 1,
        );
        if (next < 0 && !SettingControl.same(old.before, old.after)) {
          i++;
          continue;
        }
        if (next > 0 && SettingControl.same(list[next].before, old.after)) {
          list[next] = list[next].copyWith(
            before: old.before,
            kept: old.kept,
            mixed:
                old.mixed ||
                list[next].mixed ||
                old.clientId != list[next].clientId,
          );
        }
      }
      list.removeAt(i);
      spare--;
    }
    return list;
  }

  /// Whether [change] is a no of the user's to a program that still holds.
  static bool holds(SettingChange change, DateTime now) =>
      change.status == SettingChangeStatus.refused &&
      change.clientId != null &&
      now.difference(change.at) < kSettingNoHolds;

  /// [change] as the newest one: it has only now been made.
  void _putLast(SettingChange change) {
    state = [
      for (final c in state)
        if (c.id != change.id) c,
      change,
    ];
    _put(change);
  }

  void _put(SettingChange change) {
    state = [for (final c in state) c.id == change.id ? change : c];
    _persist();
    if (change.client != null &&
        !state.any(
          (c) => c.client != null && c.status == SettingChangeStatus.waiting,
        )) {
      unawaited(ref.read(outgoingNoticesProvider).settingAnswered());
    }
  }

  void _persist() => storesOrNull(ref)?.settings.setJson(kSettingChangesKey, {
    'changes': [for (final c in state) c.toJson()],
  });

  /// Another account signed in.
  void forget() {
    state = const [];
    storesOrNull(ref)?.settings.remove(kSettingChangesKey);
  }
}

final settingChangesProvider =
    NotifierProvider<SettingChanges, List<SettingChange>>(SettingChanges.new);

/// What programs wait for, oldest first.
final waitingSettingChangesProvider = Provider<List<SettingChange>>(
  (ref) => [
    for (final change in ref.watch(settingChangesProvider))
      if (change.client != null && change.status == SettingChangeStatus.waiting)
        change,
  ],
);

/// What "Changed by AI" lists: what was changed, newest first.
final settingHistoryProvider = Provider<List<SettingChange>>(
  (ref) => [
    for (final change in ref.watch(settingChangesProvider).reversed)
      if (change.made) change,
  ],
);

/// The last thing a program changed without asking, until the note about it
/// was read or went away.
class ProgramSettingNote extends Notifier<SettingChange?> {
  @override
  SettingChange? build() => null;

  void show(SettingChange change) => state = change;
  void clear() => state = null;
}

final programSettingNoteProvider =
    NotifierProvider<ProgramSettingNote, SettingChange?>(
      ProgramSettingNote.new,
    );
