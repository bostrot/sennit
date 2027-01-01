import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/schedule/when.dart';
import '../chat_mute.dart';
import '../localisation.dart';
import 'setting_request.dart';
import 'setting_text.dart';

/// The words of every language the app has, to understand a name or a value
/// in any of them.
final List<AppL10n> settingLanguages = [
  for (final locale in AppL10n.supportedLocales) lookupAppL10n(locale),
];

/// What a text turned out to mean for a setting.
class SettingInput {
  const SettingInput.value(Object this.value) : problem = null;

  /// Not understood. [problem] says to a model what would be.
  const SettingInput.unclear(String this.problem) : value = null;

  final Object? value;
  final String? problem;
}

/// Reads a setting. [chatId] is null for one that is not about a chat.
typedef SettingGet = Object? Function(Ref ref, String? chatId);

/// Writes one, with everything the settings page does along with it. False
/// when it could not: a permission the system did not give.
typedef SettingSet =
    FutureOr<bool> Function(Ref ref, Object value, String? chatId);

/// How a setting is read, written, understood and shown.
///
/// A value is JSON, so that it can be kept for undoing: a bool, a number, a
/// choice's id, or for hours `[start, end]` in minutes.
sealed class SettingControl {
  const SettingControl(this.get, this.set);

  final SettingGet get;
  final SettingSet set;

  /// [text] as a value, as a person or a model writes it.
  SettingInput parse(String text, {required Object? current});

  /// [value] in the words of the settings page.
  String show(AppL10n l10n, Object value);

  /// What it can be set to, short, for a model.
  String get allowed;

  /// Whether [value] works here now, or something has to be set up first.
  bool ready(Ref ref, Object value) => true;

  static bool same(Object? a, Object? b) => a is List && b is List
      ? a.length == b.length && a.indexed.every((e) => e.$2 == b[e.$1])
      : a == b;
}

const String _on =
    'on|true|yes|1|enabled|enable|show|an|ein|ja|einschalten|aktiviert|'
    'si|sí|activado|oui|activé|sim|ativado|ligado|चालू|हाँ|开|开启|打开|是|تشغيل|'
    'نعم|مفعل|شغل';
const String _off =
    'off|false|no|0|none|never|disabled|disable|hide|aus|nein|nie|kein|keine|'
    'ausschalten|deaktiviert|desactivado|nunca|non|désactivé|jamais|não|'
    'desativado|desligado|बंद|नहीं|कभी नहीं|关|关闭|否|从不|إيقاف|لا|معطل|أوقف|أبدا';

bool? _readSwitch(String text) {
  final said = wordsOf(text).join(' ');
  bool among(String words) =>
      words.split('|').any((w) => wordsOf(w).join(' ') == said);
  if (among(_on)) return true;
  if (among(_off)) return false;
  return null;
}

String _onOff(AppL10n l10n, bool on) =>
    on ? l10n.notificationsModeOn : l10n.notificationsModeOff;

/// On or off.
class ToggleControl extends SettingControl {
  const ToggleControl(super.get, super.set);

  @override
  SettingInput parse(String text, {required Object? current}) =>
      switch (_readSwitch(text)) {
        final on? => SettingInput.value(on),
        null => const SettingInput.unclear('The value is "on" or "off".'),
      };

  @override
  String show(AppL10n l10n, Object value) => _onOff(l10n, value == true);

  @override
  String get allowed => 'on, off';
}

/// One thing a [ChoiceControl] can be set to.
class SettingOption {
  const SettingOption(
    this.id,
    this.label, {
    this.words = '',
    this.hidden = false,
    this.ready,
  });

  final Object id;
  final String Function(AppL10n l10n) label;

  /// What else it is called, parted by `|`.
  final String words;

  /// True for one that is set only on its page.
  final bool hidden;

  /// Whether it works now; null when it always does.
  final bool Function(Ref ref)? ready;

  /// Whether [text] names it.
  bool namedIn(String text) =>
      settingLanguages.any((l) => phraseIn(label(l), text) == 1) ||
      saysAnyOf(text, words);

  bool _is(String text) {
    final said = wordsOf(text).join(' ');
    bool same(String name) => wordsOf(name).join(' ') == said;
    return same('$id') ||
        settingLanguages.any((l) => same(label(l))) ||
        (words.isNotEmpty && words.split('|').any(same));
  }
}

/// One of a few.
class ChoiceControl extends SettingControl {
  const ChoiceControl(
    super.get,
    super.set, {
    required this.options,
    this.ordered = false,
    this.other,
  });

  final List<SettingOption> options;

  /// What a value is called that is none of [options]: one the user made on
  /// its page.
  final String Function(AppL10n l10n)? other;

  /// Whether they go from less to more, so that "more" means the next one.
  final bool ordered;

  @override
  bool ready(Ref ref, Object value) => options
      .where((o) => o.id == value)
      .every((o) => o.ready?.call(ref) ?? true);

  Iterable<SettingOption> get _offered => options.where((o) => !o.hidden);

  @override
  SettingInput parse(String text, {required Object? current}) {
    final offered = _offered.toList();
    for (final option in offered) {
      if (option._is(text)) return SettingInput.value(option.id);
    }
    // "Not dark" leaves open what instead.
    if (_readSwitch(text) == null && saysNot(text)) {
      return SettingInput.unclear('The value is one of: $allowed.');
    }
    if (ordered) {
      final at = offered.indexWhere((o) => o.id == current);
      final by = _moreOrLess(text);
      if (at >= 0 && by != 0) {
        return SettingInput.value(
          offered[(at + by).clamp(0, offered.length - 1)].id,
        );
      }
    }
    final named = offered.where((o) => o.namedIn(text)).toList();
    if (named.length == 1) return SettingInput.value(named.single.id);
    if (_readSwitch(text) == false) {
      for (final option in offered) {
        if (option.id == 'off' || option.id == 'never') {
          return SettingInput.value(option.id);
        }
      }
    }
    return SettingInput.unclear('The value is one of: $allowed.');
  }

  @override
  String show(AppL10n l10n, Object value) {
    for (final option in options) {
      if (option.id == value) return option.label(l10n);
    }
    return other?.call(l10n) ?? '$value';
  }

  @override
  String get allowed => _offered.map((o) => '${o.id}').join(', ');
}

int _moreOrLess(String text) => saysAnyOf(text, kMoreWords)
    ? 1
    : saysAnyOf(text, kLessWords)
    ? -1
    : 0;

/// A number between two ends.
class NumberControl extends SettingControl {
  const NumberControl(
    super.get,
    super.set, {
    required this.min,
    required this.max,
    required this.step,
    required this.normal,
    this.percent = false,
  });

  final int min;
  final int max;
  final int step;
  final int normal;
  final bool percent;

  static const _back =
      'default|normal|standard|reset|100%|predeterminado|par defaut|padrao|'
      'सामान्य|默认|عادي|افتراضي';

  static final _number = RegExp(r'([+\-−])?\s*(\d+(?:\.\d+)?)');
  static final _oddNumber = RegExp(r'\d\s*e\s*[+\-]?\d|\.\d{3}|\d{7}');

  @override
  SettingInput parse(String text, {required Object? current}) {
    final now = current is num ? current.round() : normal;
    final folded = foldText(text).replaceAll(',', '.');
    final numbers = _number.allMatches(folded).toList();
    // "1e309", "1.000.000" and "100 or 200" are not a size.
    if (numbers.length > 1 || _oddNumber.hasMatch(folded)) {
      return SettingInput.unclear('The value is $allowed.');
    }
    final digits = numbers.firstOrNull;
    int held(num value) =>
        ((value / step).round() * step).clamp(min, max).toInt();
    if (digits != null) {
      var amount = double.parse(digits[2]!);
      // "1.2" times as large.
      if (percent && amount <= 3) amount *= 100;
      final sign = digits[1];
      if (sign != null) amount = sign == '+' ? now + amount : now - amount;
      if (amount < min || amount > max) {
        return SettingInput.unclear('The value is $allowed.');
      }
      return SettingInput.value(held(amount));
    }
    if (saysAnyOf(text, _back)) return SettingInput.value(normal);
    if (saysAnyOf(text, 'max|maximum|biggest|largest|am größten|最大')) {
      return SettingInput.value(max);
    }
    if (saysAnyOf(text, 'min|minimum|smallest|am kleinsten|最小')) {
      return SettingInput.value(min);
    }
    final by = _moreOrLess(text);
    if (by != 0) return SettingInput.value(held(now + by * step));
    return SettingInput.unclear('The value is $allowed.');
  }

  @override
  String show(AppL10n l10n, Object value) => percent
      ? l10n.appearanceTextSizePercent((value as num).round())
      : '$value';

  @override
  String get allowed =>
      '$min to $max${percent ? ' percent' : ''}, bigger, smaller';
}

String _clock(AppL10n l10n, int minute) => clockFormat(
  l10n.localeName,
).format(DateTime(2000, 1, 1, minute ~/ 60, minute % 60));

final _time = RegExp(
  r'(?<!\d)(\d{1,2})(?:[:.h](\d{2}))?(?!\d)\s*(a\.?m\b|p\.?m\b)?',
);

/// The clock times in [text], as minutes of the day. None when a number in it
/// is no time.
List<int> clockTimesIn(String text) {
  final folded = foldText(text);
  final times = [for (final m in _time.allMatches(folded)) _minute(m)];
  return times.contains(null) ||
          folded.replaceAll(_time, ' ').contains(RegExp(r'\d'))
      ? const []
      : times.nonNulls.toList();
}

int? _minute(RegExpMatch match) {
  var hour = int.parse(match[1]!);
  final minute = int.parse(match[2] ?? '0');
  final half = match[3]?.substring(0, 1);
  if (half != null) {
    if (hour < 1 || hour > 12) return null;
    hour = hour % 12 + (half == 'p' ? 12 : 0);
  }
  if (hour == 24) hour = 0;
  return hour > 23 || minute > 59 ? null : hour * 60 + minute;
}

/// Hours of the day, from one time to another, or off.
class HoursControl extends SettingControl {
  const HoursControl(super.get, super.set, {required this.usual});

  /// What "on" means when no hours are set.
  final List<int> usual;

  @override
  SettingInput parse(String text, {required Object? current}) {
    final times = clockTimesIn(text);
    if (times.length == 2 && times[0] != times[1]) {
      return SettingInput.value(times);
    }
    return switch (_readSwitch(text)) {
      false => const SettingInput.value(false),
      true => SettingInput.value(current is List ? current : usual),
      null => SettingInput.unclear('The value is $allowed.'),
    };
  }

  @override
  String show(AppL10n l10n, Object value) => value is List && value.length == 2
      ? l10n.aiSettingHours(
          _clock(l10n, (value[0] as num).toInt()),
          _clock(l10n, (value[1] as num).toInt()),
        )
      : _onOff(l10n, false);

  @override
  String get allowed => 'two times like 22:00-07:00, or off';
}

/// A time of day.
class TimeControl extends SettingControl {
  const TimeControl(super.get, super.set);

  @override
  SettingInput parse(String text, {required Object? current}) {
    final times = clockTimesIn(text);
    return times.length == 1
        ? SettingInput.value(times.single)
        : const SettingInput.unclear('The value is a time like 09:00.');
  }

  @override
  String show(AppL10n l10n, Object value) =>
      _clock(l10n, (value as num).toInt());

  @override
  String get allowed => 'a time like 09:00';
}

/// A mute: off, on, or until a moment, in milliseconds since the epoch.
class MuteControl extends SettingControl {
  const MuteControl(super.get, super.set);

  static const _until =
      'until|till|til|bis|hasta|jusqu|jusqua|jusque|jusqu à|ate|até|तक|直到|到|حتى|'
      'for|für|por|pendant|para|zum|la|el|le|o|a|au|à|as|às';
  static const _minutes =
      'minute|minutes|min|minuten|minuto|minutos|मिनट|دقيقة|دقائق';
  static const _hours =
      'hour|hours|h|stunde|stunden|hora|horas|heure|heures|घंटा|घंटे|ساعة|ساعات';
  static const _days =
      'day|days|tag|tage|dia|dias|jour|jours|दिन|يوم|أيام|ايام';
  static const _weeks =
      'week|weeks|woche|wochen|semana|semanas|semaine|semaines|हफ़्ता|हफ़्ते|'
      'أسبوع|أسابيع';
  static const _forever =
      'forever|always|indefinitely|muted|mute|immer|dauerhaft|stumm|siempre|'
      'toujours|sempre|हमेशा|一直|永久|静音|دائما';

  @override
  SettingInput parse(String text, {required Object? current}) {
    final now = clock.now();
    SettingInput until(DateTime at) =>
        SettingInput.value(at.toUtc().millisecondsSinceEpoch);
    if (saysAnyOf(text, 'unmute|unmuted|laut|取消静音') || saysNot(text)) {
      return const SettingInput.value(false);
    }
    final folded = foldText(text);
    const howLong = SettingInput.unclear(
      'The value is a time, at most a year.',
    );
    // "-5 days", "1e9 minutes".
    if (RegExp(r'(^|\s)[-−]\s*\d|\d\s*e\s*\d|\d{5}').hasMatch(folded)) {
      return howLong;
    }
    final amount = RegExp(
      r'(\d+(?:[.,]\d+)?|\ba\b|\ban\b|eine?|una?|une?|uma?)\s*',
    ).firstMatch(folded);
    if (amount != null) {
      final n = double.tryParse(amount[1]!.replaceAll(',', '.')) ?? 1;
      for (final (words, han, unit) in const [
        (_minutes, '分钟', Duration(minutes: 1)),
        (_hours, '小时', Duration(hours: 1)),
        (_days, '天', Duration(days: 1)),
        (_weeks, '周', Duration(days: 7)),
      ]) {
        if (saysAnyOf(text, words) ||
            RegExp('\\d\\s*(个)?$han').hasMatch(folded)) {
          final length = Duration(minutes: (unit.inMinutes * n).round());
          if (length <= Duration.zero || length > kScheduleHorizon) {
            return howLong;
          }
          return until(now.add(length));
        }
      }
    }
    final day = _bare(text);
    if (day.isEmpty) return const SettingInput.value(true);
    // "Until tomorrow" is until the morning, not until midnight.
    for (final time in [null, '08:00']) {
      final moment = resolveMoment(day: day, time: time, now: now).moment;
      if (moment != null) return until(moment);
    }
    final only = resolveMoment(time: day, now: now).moment;
    if (only != null) return until(only);
    final times = clockTimesIn(day);
    if (times.length == 1) {
      final next = resolveMoment(
        day: 'tomorrow',
        time:
            '${'${times[0] ~/ 60}'.padLeft(2, '0')}:'
            '${'${times[0] % 60}'.padLeft(2, '0')}',
        now: now,
      ).moment;
      if (next != null) return until(next);
    }
    if (saysAnyOf(text, _forever)) return const SettingInput.value(true);
    return switch (_readSwitch(text)) {
      final on? => SettingInput.value(on),
      null => SettingInput.unclear('The value is $allowed.'),
    };
  }

  /// How long the user said in [words]: until when, or true for "forever".
  /// Null when they did not, or not clearly. [around] is what else a message
  /// says: who, and that it is about muting.
  Object? saidIn(String words, Iterable<String> around) {
    final left = withoutPhrases(words, around);
    if (wordsOf(left).isEmpty) return null;
    if (saysAnyOf(left, _forever)) return true;
    final value = parse(left, current: null).value;
    return value is int ? value : null;
  }

  /// [text] without the "until" around the day.
  static String _bare(String text) {
    var left = text.trim().toLowerCase().replaceAll('’', "'");
    var before = '';
    while (left != before) {
      before = left;
      for (final word in _until.split('|')) {
        final han = RegExp(r'\p{Script=Han}', unicode: true).hasMatch(word);
        if (left.startsWith(han ? word : '$word ')) {
          left = left.substring(word.length).trim();
        }
        if (left.endsWith(' $word')) {
          left = left.substring(0, left.length - word.length).trim();
        }
      }
      if (left.startsWith("jusqu'à ")) left = left.substring(8).trim();
    }
    return left;
  }

  @override
  String show(AppL10n l10n, Object value) => switch (value) {
    final int ms => mutedUntilLabel(
      l10n,
      DateTime.fromMillisecondsSinceEpoch(ms),
    ),
    true => l10n.notificationsModeMuted,
    _ => l10n.aiSettingNotMuted,
  };

  @override
  String get allowed => 'on, off, "2 hours", "until tomorrow"';
}
