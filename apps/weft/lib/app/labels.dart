import 'dart:async';

import 'package:clock/clock.dart';
import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'stores.dart';

/// Settings key of the labels on each chat. Read by the background push
/// isolate too, which has no providers.
const String kChatLabelsKey = WeftSettings.chatLabels;

/// Settings key of each label's active hours. Synced, like the labels.
const String kLabelSchedulesKey = WeftSettings.labelSchedules;

const String _labelsKey = kChatLabelsKey;

/// User-made labels on chats — "Work", "Family", "Verein" — and the filter
/// built on them.
///
/// Stored as one JSON blob under settings rather than a table: the whole map
/// is read at startup, written on every change, and it is inbox metadata a
/// few hundred entries large at the very most. Device sync carries it whole,
/// so labels changed on two devices at once keep the later device's set.
class ChatLabels extends Notifier<Map<String, Set<String>>> {
  @override
  Map<String, Set<String>> build() {
    // Device sync brings labels set on another device.
    ref.watch(settingsRevisionProvider);
    return LabelSchedules.labelsFromJson(
      storesOrNull(ref)?.settings.getJson(_labelsKey),
    );
  }

  /// Every label anywhere, sorted — what the filter row offers.
  List<String> get all {
    final labels = <String>{for (final set in state.values) ...set};
    return labels.toList()..sort();
  }

  Set<String> ofChat(String chatId) => state[chatId] ?? const {};

  void toggle(Iterable<String> chatIds, String label) {
    final trimmed = label.trim();
    if (trimmed.isEmpty) return;

    final next = {
      for (final entry in state.entries) entry.key: {...entry.value},
    };
    // Bulk semantics: if *any* selected chat lacks the label, this adds it
    // everywhere; only when all carry it does the tap remove it. Matches what
    // "label these five" means when three already have it.
    final adding = chatIds.any((id) => !(next[id]?.contains(trimmed) ?? false));
    for (final id in chatIds) {
      final labels = next.putIfAbsent(id, () => {});
      if (adding) {
        labels.add(trimmed);
      } else {
        labels.remove(trimmed);
      }
      if (labels.isEmpty) next.remove(id);
    }
    state = next;
    _persist();
  }

  /// Makes [labels] the ones on [chatId].
  void put(String chatId, Set<String> labels) {
    state = {
      for (final entry in state.entries)
        if (entry.key != chatId) entry.key: entry.value,
      if (labels.isNotEmpty) chatId: labels,
    };
    _persist();
  }

  void _persist() {
    storesOrNull(ref)?.settings.setJson(_labelsKey, {
      'chats': {
        for (final entry in state.entries)
          entry.key: entry.value.toList()..sort(),
      },
    });
  }
}

final chatLabelsProvider =
    NotifierProvider<ChatLabels, Map<String, Set<String>>>(ChatLabels.new);

/// The label the inbox is filtered to, or null for all conversations.
///
/// Kept on this device and restored on the next start — unless no chat
/// carries the label any more, in which case the inbox opens unfiltered.
class LabelFilter extends Notifier<String?> {
  @override
  String? build() {
    final saved = storesOrNull(
      ref,
    )?.settings.getString(WeftSettings.inboxLastLabel);
    if (saved == null) return null;
    return ref.read(chatLabelsProvider.notifier).all.contains(saved)
        ? saved
        : null;
  }

  void select(String? label) {
    state = state == label ? null : label;
    try {
      final settings = ref.read(storesProvider).settings;
      final next = state;
      if (next == null) {
        settings.remove(WeftSettings.inboxLastLabel);
      } else {
        settings.setString(WeftSettings.inboxLastLabel, next);
      }
    } on Object {
      // Stores not bootstrapped (tests pumping the shell directly).
    }
  }
}

final labelFilterProvider = NotifierProvider<LabelFilter, String?>(
  LabelFilter.new,
);

/// Each label's active hours, keyed by label name.
///
/// Its own settings key rather than a field in the labels blob, so labelling a
/// chat and editing hours on two devices at once cannot overwrite each other.
class LabelSchedulesNotifier extends Notifier<Map<String, LabelSchedule>> {
  @override
  Map<String, LabelSchedule> build() {
    ref.watch(settingsRevisionProvider);
    return LabelSchedules.schedulesFromJson(
      storesOrNull(ref)?.settings.getJson(kLabelSchedulesKey),
    );
  }

  /// Sets [label]'s hours, or removes them when [schedule] is null.
  ///
  /// The offset is stamped with this device's on every write, as quiet hours
  /// do, so the background isolate reads the hours in the user's timezone.
  void set(String label, LabelSchedule? schedule) {
    final next = {...state};
    if (schedule == null) {
      next.remove(label);
    } else {
      next[label] = schedule.copyWith(
        offsetMinutes: clock.now().timeZoneOffset.inMinutes,
      );
    }
    _write(next);
  }

  /// Re-stamps every schedule with [offsetMinutes] when it has drifted — a
  /// change to or from summer time, or a flight — so a notification decided
  /// in the background keeps agreeing with the inbox. Writes only on a change.
  void restampOffset(int offsetMinutes) {
    if (state.values.every((s) => s.offsetMinutes == offsetMinutes)) return;
    _write({
      for (final entry in state.entries)
        entry.key: entry.value.copyWith(offsetMinutes: offsetMinutes),
    });
  }

  void _write(Map<String, LabelSchedule> next) {
    final settings = storesOrNull(ref)?.settings;
    if (settings != null) {
      if (next.isEmpty) {
        settings.remove(kLabelSchedulesKey);
      } else {
        settings.setJson(
          kLabelSchedulesKey,
          LabelSchedules.schedulesToJson(next),
        );
      }
    }
    state = next;
  }
}

final labelSchedulesProvider =
    NotifierProvider<LabelSchedulesNotifier, Map<String, LabelSchedule>>(
      LabelSchedulesNotifier.new,
    );

/// The labels and their hours together, as the notification pipeline and the
/// inbox ask about them.
final labelSchedulesBookProvider = Provider<LabelSchedules>((ref) {
  final schedules = ref.watch(labelSchedulesProvider);
  if (schedules.isEmpty) return LabelSchedules.none;
  return LabelSchedules(
    labelsByChat: ref.watch(chatLabelsProvider),
    schedules: schedules,
  );
});

/// The labels whose chats are out of the inbox right now.
///
/// Checked once a minute, and only while some label has hours: a label's
/// hours start and end on the minute, and with no schedules there is nothing
/// to tick for. Publishes only when the set changes, so the inbox is not
/// rebuilt every minute.
class HiddenLabelsNotifier extends Notifier<Set<String>> {
  static const SetEquality<String> _equality = SetEquality();

  @override
  Set<String> build() {
    final schedules = ref.watch(labelSchedulesProvider);
    if (schedules.isEmpty) return const {};
    final timer = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
    ref.onDispose(timer.cancel);
    return _compute(schedules);
  }

  Set<String> _compute(Map<String, LabelSchedule> schedules) =>
      LabelSchedules(schedules: schedules).hiddenLabelsAt(clock.now());

  void _tick() {
    // Once per run, and again when this device's own offset moves — never on
    // every tick, or two synced devices in different timezones would take
    // turns rewriting the schedules once a minute.
    final offset = clock.now().timeZoneOffset.inMinutes;
    if (_stampedOffset != offset) {
      _stampedOffset = offset;
      ref.read(labelSchedulesProvider.notifier).restampOffset(offset);
    }
    final next = _compute(ref.read(labelSchedulesProvider));
    if (!_equality.equals(next, state)) state = next;
  }
}

/// This device's offset when it last re-stamped the schedules. Top-level
/// rather than a field: a notifier is rebuilt, and so recreated, by the very
/// write the re-stamp makes.
int? _stampedOffset;

final hiddenLabelsProvider =
    NotifierProvider<HiddenLabelsNotifier, Set<String>>(
      HiddenLabelsNotifier.new,
    );
