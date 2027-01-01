import 'package:weft_store/weft_store.dart';

import '../todo/todo_store.dart';
import 'now_marks.dart';

/// The rows an answer on the Now start tab writes: the marks, a to-do that is
/// done with what the statistics count of it, a to-do's priority and place, the
/// order of the list and that its note was closed, and the choice about "Good
/// to know".
bool isNowAnswerRow(String key) =>
    key.startsWith(NowMarkStore.prefix) ||
    key.startsWith(TodoStore.itemPrefix) ||
    key.startsWith(TodoStore.logPrefix) ||
    TodoStore.markPrefixes.any(key.startsWith) ||
    key == TodoStore.order ||
    key == TodoStore.orderNoteClosed ||
    key == TodoStore.pointsChangedAt ||
    key == _goodToKnow;

const String _goodToKnow = 'ai.feature.good_to_know';

/// Keeps what a browser answered in Sennit Web, `{"rows": {key: value}}` with
/// null for a removal, in the phone's own [settings].
///
/// Only [isNowAnswerRow]: a browser that could set any setting on the phone
/// could turn off its lock or point its AI at another server.
void saveNowAnswers(SettingsStore settings, Map<String, Object?> params) {
  final rows = params['rows'];
  if (rows is! Map ||
      !rows.keys.every((key) => key is String && isNowAnswerRow(key))) {
    throw ArgumentError.value(rows, 'rows', 'not answers from the start tab');
  }
  for (final MapEntry(key: key as String, :value) in rows.entries) {
    if (value is! String) {
      settings.remove(key);
    } else if (key.startsWith(NowMarkStore.prefix)) {
      // The phone may have answered the same question meanwhile.
      settings.setString(
        key,
        NowMarkStore.merge(mine: settings.getString(key), theirs: value)!,
      );
    } else {
      settings.setString(key, value);
    }
  }
}

/// Sennit Web's side: takes the phone's answers in and gives it the
/// browser's.
///
/// The browser keeps nothing of its own, so what is not on the phone is lost
/// with the tab.
class NowAnswerMirror {
  NowAnswerMirror(this._settings, this._send);

  final SettingsStore _settings;
  final Future<void> Function(Map<String, String?> rows) _send;

  /// The rows as the phone has them, as far as this browser knows.
  final Map<String, String> _phone = {};

  /// The phone's settings when the connection to it began. A row it no longer
  /// has was removed there while there was none.
  void start(Map<String, String?> all) {
    if (all.isEmpty) return;
    _answers().keys.where((key) => all[key] == null).forEach(_settings.remove);
    take(all);
  }

  /// What the phone says has changed. Already in the settings.
  void take(Map<String, String?> changes) {
    for (final MapEntry(:key, :value) in changes.entries) {
      if (!isNowAnswerRow(key)) continue;
      value == null ? _phone.remove(key) : _phone[key] = value;
    }
  }

  /// Sends what was answered here since.
  Future<void> push() async {
    final now = _answers();
    final rows = <String, String?>{
      for (final MapEntry(:key, :value) in now.entries)
        if (_phone[key] != value) key: value,
      for (final key in _phone.keys)
        if (!now.containsKey(key)) key: null,
    };
    if (rows.isEmpty) return;
    take(rows);
    await _send(rows);
  }

  Map<String, String> _answers() => {
    for (final MapEntry(:key, :value) in _settings.all().entries)
      if (isNowAnswerRow(key)) key: value,
  };
}
