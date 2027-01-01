import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

import 'tip.dart';

/// Every number of the tips, so tuning one is a one-line change. The week
/// between two notes is the queue's; see `AttentionPolicy`.
abstract final class TipPolicy {
  /// The first tip not before this day of use.
  static const int minActiveDays = 3;

  /// After this many tips, [laterGap] apart.
  static const int soonTips = 3;
  static const Duration laterGap = Duration(days: 14);

  /// A tip put off comes back once, after this long.
  static const Duration again = Duration(days: 60);
  static const int maxTimes = 2;

  /// Two put off in a row: none for this long.
  static const Duration pause = Duration(days: 30);

  /// Between two tips about a feature that has to be bought.
  static const Duration proGap = Duration(days: 60);
}

/// What became of a tip.
enum TipAnswer {
  /// On screen, or gone without an answer.
  shown,

  /// "Not now".
  later,

  /// Followed, or the feature is in use. Never again.
  done,
}

class TipRecord {
  const TipRecord({
    required this.at,
    required this.times,
    required this.answer,
    this.pro = false,
  });

  final DateTime at;

  /// How often it was on screen; 0 for a feature found without a tip.
  final int times;
  final TipAnswer answer;

  /// Whether it had to be bought when it was shown.
  final bool pro;
}

/// What became of the tips, one settings row each.
///
/// The rows sync with the other settings, sealed, where the user turned that
/// on: a tip answered or only seen on one device does not come on the next.
/// Without it each device keeps its own.
class TipLog {
  const TipLog(this._settings, this._clock);

  final SettingsStore _settings;
  final DateTime Function() _clock;

  /// The switch on the Discover page.
  bool get enabled =>
      _settings.getBool(WeftSettings.tipsEnabled, fallback: true);
  set enabled(bool value) =>
      _settings.setBool(WeftSettings.tipsEnabled, value: value);

  static String _key(Tip tip) => '${WeftSettings.tipPrefix}${tip.name}';

  TipRecord? of(Tip tip) {
    final json = _settings.getJson(_key(tip));
    final at = json?['at'];
    final answer = TipAnswer.values.asNameMap()[json?['answer']];
    if (at is! int || answer == null) return null;
    final times = json!['times'];
    return TipRecord(
      at: DateTime.fromMillisecondsSinceEpoch(at),
      times: times is int ? times : 1,
      answer: answer,
      pro: json['pro'] == true,
    );
  }

  void _write(Tip tip, TipAnswer answer, {int? times, bool? pro}) {
    final before = of(tip);
    _settings.setJson(_key(tip), {
      'at': _clock().millisecondsSinceEpoch,
      'times': times ?? before?.times ?? 0,
      'answer': answer.name,
      if (pro ?? before?.pro ?? false) 'pro': true,
    });
  }

  void shown(Tip tip, {required bool pro}) =>
      _write(tip, TipAnswer.shown, times: (of(tip)?.times ?? 0) + 1, pro: pro);

  void later(Tip tip) => _write(tip, TipAnswer.later);

  /// Followed, or the feature is on. Writes once: what is in use stays so,
  /// and is looked at often. Returns whether it wrote.
  bool done(Tip tip) {
    if (of(tip)?.answer == TipAnswer.done) return false;
    _write(tip, TipAnswer.done);
    return true;
  }

  /// The tip to show now, or null for none. The queue has said already that
  /// it is anybody's turn.
  Tip? next(Map<Tip, TipCase> cases, {required int activeDays}) {
    if (!enabled || activeDays < TipPolicy.minActiveDays) return null;
    final now = _clock();
    bool within(DateTime at, Duration time) => now.difference(at) < time;

    final seen = [
      for (final tip in Tip.values)
        if (of(tip) case final record? when record.times > 0) record,
    ]..sort((a, b) => b.at.compareTo(a.at));
    final times = seen.fold(0, (sum, record) => sum + record.times);

    if (times >= TipPolicy.soonTips &&
        within(seen.first.at, TipPolicy.laterGap)) {
      return null;
    }
    if (seen.length >= 2 &&
        seen.take(2).every((r) => r.answer != TipAnswer.done) &&
        within(seen.first.at, TipPolicy.pause)) {
      return null;
    }

    final proAllowed =
        times > 0 &&
        !seen.any(
          (r) =>
              r.pro &&
              (r.answer != TipAnswer.done || within(r.at, TipPolicy.proGap)),
        );

    for (final tip in Tip.values) {
      final tipCase = cases[tip];
      if (tipCase == null || tipCase.use != TipUse.unused || !tipCase.fits) {
        continue;
      }
      if (tipCase.costsPro && !proAllowed) continue;
      final record = of(tip);
      if (record != null &&
          (record.answer == TipAnswer.done ||
              record.times >= TipPolicy.maxTimes ||
              within(record.at, TipPolicy.again))) {
        continue;
      }
      return tip;
    }
    return null;
  }
}

/// The note about the star on GitHub: when it may come, and whether it did.
abstract final class StarPolicy {
  static const Duration minInstallAge = Duration(days: 21);
  static const int minActiveDays = 10;
  static const int minMessagesSent = 50;

  /// Once more this many months later, and never after that.
  static const int againMonths = 6;
  static const int maxTimes = 2;
}

/// One row that syncs like the tips', so the second one is the second one on
/// every device.
class StarLog {
  const StarLog(this._settings, this._clock);

  final SettingsStore _settings;
  final DateTime Function() _clock;

  ({DateTime? at, int times, bool opened}) get _state {
    final json = _settings.getJson(WeftSettings.starNote);
    final at = json?['at'];
    final times = json?['times'];
    return (
      at: at is int ? DateTime.fromMillisecondsSinceEpoch(at) : null,
      times: times is int ? times : 0,
      opened: json?['opened'] == true,
    );
  }

  bool get opened => _state.opened;

  void _write({
    required int times,
    required DateTime? at,
    bool opened = false,
  }) => _settings.setJson(WeftSettings.starNote, {
    'at': ?at?.millisecondsSinceEpoch,
    'times': times,
    if (opened) 'opened': true,
  });

  void shown() => _write(times: _state.times + 1, at: _clock());

  /// Somebody went to look, from the note or from Settings: never asked again.
  void open() {
    final state = _state;
    if (state.opened) return;
    _write(times: state.times, at: state.at ?? _clock(), opened: true);
  }

  bool due({
    required DateTime firstSeen,
    required int activeDays,
    required int messagesSent,
  }) {
    final now = _clock();
    if (now.difference(firstSeen) < StarPolicy.minInstallAge ||
        activeDays < StarPolicy.minActiveDays ||
        messagesSent < StarPolicy.minMessagesSent) {
      return false;
    }
    final state = _state;
    if (state.opened || state.times >= StarPolicy.maxTimes) return false;
    final at = state.at;
    return at == null ||
        !now.isBefore(
          DateTime(
            at.year,
            at.month + StarPolicy.againMonths,
            at.day,
            at.hour,
            at.minute,
          ),
        );
  }
}
