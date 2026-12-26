import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../outgoing_notices.dart';
import '../stores.dart';
import 'setting_catalogue.dart';
import 'setting_control.dart';
import 'setting_spec.dart';

/// Every change of a setting by the assistant or a program, and what waits
/// for the user. On this device only, in no backup and in no sync: a change
/// that waits here is agreed to here.
const String kSettingChangesKey = 'companion.setting_changes';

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
    this.wasUnset = false,
    this.chatId,
    this.chatTitle,
    this.client,
    this.clientId,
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
      wasUnset: json['was_unset'] == true,
      chatId: text('chat'),
      chatTitle: text('chat_title'),
      client: text('client'),
      clientId: text('client_id'),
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

  /// Whether the user had never chosen [before]: undoing puts that back.
  final bool wasUnset;

  /// The chat a setting of one chat is about.
  final String? chatId;
  final String? chatTitle;

  /// The program that asked, by the name the user gave its key; null for the
  /// assistant.
  final String? client;
  final String? clientId;

  SettingChange copyWith({
    SettingChangeStatus? status,
    DateTime? at,
    Object? before,
    bool? wasUnset,
  }) => SettingChange(
    id: id,
    setting: setting,
    at: at ?? this.at,
    status: status ?? this.status,
    before: before ?? this.before,
    after: after,
    wasUnset: wasUnset ?? this.wasUnset,
    chatId: chatId,
    chatTitle: chatTitle,
    client: client,
    clientId: clientId,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'setting': setting,
    'at': at.toUtc().millisecondsSinceEpoch,
    'status': status.name,
    'before': ?before,
    'after': ?after,
    if (wasUnset) 'was_unset': true,
    'chat': ?chatId,
    'chat_title': ?chatTitle,
    'client': ?client,
    'client_id': ?clientId,
  };
}

/// The changes, oldest first, and the only place that makes or undoes one.
class SettingChanges extends Notifier<List<SettingChange>> {
  static const int _kept = 60;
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
  }) {
    final now = clock.now();
    return SettingChange(
      id: 's${now.microsecondsSinceEpoch.toRadixString(36)}${_count++}',
      setting: spec.id,
      at: now.toUtc(),
      status: status,
      before: spec.risk == SettingRisk.never ? null : current(spec, chatId),
      after: after,
      wasUnset: _isUnset(spec),
      chatId: chatId,
      chatTitle: chatTitle,
      client: client,
      clientId: clientId,
    );
  }

  bool _isUnset(SettingSpec spec) => switch (spec.ownKey) {
    final key? => storesOrNull(ref)?.settings.getString(key) == null,
    null => false,
  };

  /// Keeps a card that leads to the page of [spec].
  SettingChange leadTo(SettingSpec spec) =>
      _add(_new(spec, SettingChangeStatus.page));

  /// Puts a change in front of the user.
  SettingChange ask(
    SettingSpec spec,
    Object after, {
    String? chatId,
    String? chatTitle,
    String? client,
    String? clientId,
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
      ),
    );
    if (client != null) {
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
  }) async {
    if (spec.risk != SettingRisk.harmless) {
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
      // As it is at the tap: that is what undoing goes back to.
      final change = waiting.copyWith(
        at: clock.now().toUtc(),
        before: current(spec, waiting.chatId),
        wasUnset: _isUnset(spec),
      );
      final done = await _write(spec, after, waiting.chatId);
      _put(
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

  /// The user said no.
  void refuse(String id) => _close(id, SettingChangeStatus.refused);

  /// Nobody said anything.
  void expire(String id) => _close(id, SettingChangeStatus.expired);

  void _close(String id, SettingChangeStatus status) {
    final change = byId(id);
    if (change?.status == SettingChangeStatus.waiting &&
        !_writing.contains(id)) {
      _put(change!.copyWith(status: status));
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
        change.before != null &&
        spec != null &&
        spec.changeable &&
        SettingControl.same(current(spec, change.chatId), change.after);
  }

  /// Puts back what was set before [id].
  Future<bool> undo(String id) async {
    final change = byId(id);
    if (change == null || !canUndo(change)) return false;
    final spec = settingById(change.setting)!;
    final done = await _write(spec, change.before!, change.chatId);
    if (!done) return false;
    final key = spec.ownKey;
    if (change.wasUnset && key != null) {
      storesOrNull(ref)?.settings.remove(key);
      ref.read(settingsRevisionProvider.notifier).bump();
    }
    _put(change.copyWith(status: SettingChangeStatus.undone));
    return true;
  }

  Future<bool> _write(SettingSpec spec, Object value, String? chatId) async {
    final control = spec.control;
    if (control == null || !spec.changeable) return false;
    try {
      return await control.set(ref, value, chatId);
    } on Object catch (error) {
      debugPrint(
        'weft: setting ${spec.id} was not changed (${error.runtimeType})',
      );
      return false;
    }
  }

  SettingChange _add(SettingChange change) {
    final next = [...state, change];
    // Old ones go first; one that waits is never dropped.
    var spare = next.length - _kept;
    state = [
      for (final c in next)
        if (c.status == SettingChangeStatus.waiting || spare-- <= 0) c,
    ];
    _persist();
    return change;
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
      if (change.status == SettingChangeStatus.changed ||
          change.status == SettingChangeStatus.undone)
        change,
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
