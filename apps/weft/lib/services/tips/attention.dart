import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

/// What may ask for the user's attention without having been asked for.
///
/// One at a time and one a week, whichever it is: they all go through
/// [AttentionLog]. What is broken — a messenger signed out, keys still on
/// their way — and what just happened on another device is not in here and
/// never waits.
///
/// In the order they are considered when several are due.
enum AttentionKind {
  /// Whether anonymous usage statistics may be sent. First, because it is
  /// asked once ever and nothing is counted before it. For who had the app
  /// before the question; a new install answers it in the first start.
  statistics,

  /// The names out of the phone's address book.
  contacts,

  /// The other designs.
  design,

  /// What changed in the version just installed.
  whatsNew,

  /// The store's own rating sheet.
  rating,

  /// A star on GitHub, in copies no store sold.
  star,

  /// A feature the user has not found yet.
  tip;

  /// Drawn as a card in the chat list, where it stays until it is answered.
  bool get isCard =>
      this == contacts || this == design || this == star || this == tip;

  /// Waits for a calm moment too: online, not at night, and nothing went
  /// wrong since the app was started. The others only wait their turn.
  bool get needsCalm => this == rating || this == star || this == tip;
}

/// Every number of the queue, so tuning one is a one-line change.
abstract final class AttentionPolicy {
  /// Nothing in the first days, neither of a new install nor after the update
  /// that brought the queue.
  static const Duration settleIn = Duration(days: 3);

  /// The least time between two of them.
  static const Duration gap = Duration(days: 7);

  /// "What's new" only every other turn: with a release every few days it
  /// would take all of them.
  static const Duration whatsNewGap = Duration(days: 14);

  /// A card seen on this many days without an answer is one turned down.
  static const int ignoredDays = 3;
}

/// What is going on right now.
class AttentionMoment {
  const AttentionMoment({
    this.firstStart = false,
    this.inCall = false,
    this.typing = false,
    this.chatOpen = false,
    this.somethingElse = false,
    this.quietHours = false,
    this.hadError = false,
    this.offline = false,
  });

  /// The pages after signing in are still open.
  final bool firstStart;
  final bool inCall;
  final bool typing;

  /// A chat is open beside the chat list, where the window is wide enough.
  final bool chatOpen;

  /// A note that does not wait is in the chat list: a messenger signed out,
  /// another device's settings.
  final bool somethingElse;

  final bool quietHours;
  final bool hadError;
  final bool offline;

  bool allows(AttentionKind kind) =>
      !firstStart &&
      !inCall &&
      !typing &&
      !somethingElse &&
      // The one that covers the whole window.
      (kind != AttentionKind.statistics || !chatOpen) &&
      (!kind.needsCalm || (!quietHours && !hadError && !offline));
}

/// A card in the chat list.
class AttentionCard {
  const AttentionCard(this.kind, {this.tip});

  final AttentionKind kind;

  /// Which tip, for [AttentionKind.tip].
  final String? tip;

  @override
  bool operator ==(Object other) =>
      other is AttentionCard && other.kind == kind && other.tip == tip;

  @override
  int get hashCode => Object.hash(kind, tip);

  @override
  String toString() => 'AttentionCard(${kind.name}, $tip)';
}

/// When this device last asked for attention, and the card still waiting for
/// an answer. Never leaves the device.
class AttentionLog {
  AttentionLog(this._settings, this._clock);

  final SettingsStore _settings;
  final DateTime Function() _clock;

  /// Starts the first days, once. An install from before the queue starts them
  /// at the update, so it does not get at once what gathered until then.
  void start() {
    if (_settings.getInt(WeftSettings.attentionStartedMs) == null) {
      _settings.setInt(WeftSettings.attentionStartedMs, _now);
    }
  }

  int get _now => _clock().millisecondsSinceEpoch;

  /// The time stored under [key]. One in the future — the clock was wrong —
  /// is taken as now, or it would keep the queue shut until then.
  DateTime? _at(String key) {
    final ms = _settings.getInt(key);
    if (ms == null) return null;
    if (ms > _now) _settings.setInt(key, _now);
    return DateTime.fromMillisecondsSinceEpoch(ms > _now ? _now : ms);
  }

  bool _within(String key, Duration time) {
    final at = _at(key);
    return at != null && _clock().difference(at) < time;
  }

  bool get settlingIn =>
      _at(WeftSettings.attentionStartedMs) == null ||
      _within(WeftSettings.attentionStartedMs, AttentionPolicy.settleIn);

  /// Whether [kind] may take the next turn.
  bool free(AttentionKind kind) {
    if (card != null) return false;
    if (_within(WeftSettings.attentionLastMs, AttentionPolicy.gap)) {
      return false;
    }
    // The notes of the update that brought the queue come as they always
    // did; it is whatever follows them that waits.
    if (kind == AttentionKind.whatsNew) {
      return !_within(WeftSettings.reviewFirstSeenMs, _settleIn) &&
          !_within(
            WeftSettings.attentionWhatsNewMs,
            AttentionPolicy.whatsNewGap,
          );
    }
    return !settlingIn;
  }

  static const Duration _settleIn = AttentionPolicy.settleIn;

  /// [kind] is on screen: the next one waits from now on.
  void take(AttentionKind kind, {String? tip}) {
    _settings.setInt(WeftSettings.attentionLastMs, _now);
    if (kind == AttentionKind.whatsNew) {
      _settings.setInt(WeftSettings.attentionWhatsNewMs, _now);
    }
    if (kind.isCard) _write(AttentionCard(kind, tip: tip), [_today]);
  }

  /// Something outside the queue was on screen: a note that does not wait, a
  /// purchase, a question the user opened. The next one waits from now on.
  void touch() => _settings.setInt(WeftSettings.attentionLastMs, _now);

  /// The card without an answer yet.
  AttentionCard? get card => _read()?.card;

  /// Counts today as a day [card] was seen on. True when it had its days and
  /// is not to be shown again; the caller then says so with [close].
  bool seenAgain() {
    final open = _read();
    if (open == null || open.days.contains(_today)) return false;
    if (open.days.length >= AttentionPolicy.ignoredDays) return true;
    _write(open.card, [...open.days, _today]);
    return false;
  }

  /// [card] was answered, or is not true any more. The next one waits from
  /// here, so that closing one never uncovers another.
  void close() {
    if (_read() == null) return;
    _settings
      ..remove(WeftSettings.attentionCard)
      ..setInt(WeftSettings.attentionLastMs, _now);
  }

  String get _today {
    final now = _clock();
    return '${now.year}-${now.month}-${now.day}';
  }

  void _write(AttentionCard card, List<String> days) => _settings.setJson(
    WeftSettings.attentionCard,
    {'kind': card.kind.name, 'tip': ?card.tip, 'days': days},
  );

  ({AttentionCard card, List<String> days})? _read() {
    final json = _settings.getJson(WeftSettings.attentionCard);
    final kind = AttentionKind.values.asNameMap()[json?['kind']];
    if (kind == null || !kind.isCard) return null;
    final days = json!['days'];
    return (
      card: AttentionCard(kind, tip: json['tip'] as String?),
      days: days is List ? days.whereType<String>().toList() : const [],
    );
  }
}
