import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_notify/weft_notify.dart';

import '../../app/l10n_labels.dart';
import '../../app/labels.dart';
import '../../app/localisation.dart';
import 'settings_section.dart';

/// Every label, each with its active hours — Work on weekdays from nine to
/// six, Family always.
class LabelsScreen extends ConsumerWidget {
  const LabelsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(chatLabelsProvider);
    final labels = ref.read(chatLabelsProvider.notifier).all;
    final schedules = ref.watch(labelSchedulesProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.labelsTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            ShortText(
              l10n.labelsExplanation,
              more: l10n.labelsMore,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            if (labels.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: WeftSpace.lg),
                child: Text(l10n.labelsEmpty),
              ),
            for (final label in labels)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.label_outline_rounded),
                title: Text(label),
                subtitle: Text(labelScheduleSummary(context, schedules[label])),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => openLabelSchedule(context, label),
              ),
          ],
        ),
      ),
    );
  }
}

/// Opens [label]'s active hours.
void openLabelSchedule(BuildContext context, String label) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => LabelScheduleScreen(label: label)),
  );
}

/// "Mon–Fri, 09:00–18:00", or "Always" for a label without hours.
String labelScheduleSummary(BuildContext context, LabelSchedule? schedule) {
  final l10n = context.l10n;
  if (schedule == null) return l10n.labelScheduleAlways;
  final days = _dayRuns(schedule.days)
      .map(
        (run) => run.$1 == run.$2
            ? l10n.autoReplyWeekday(run.$1)
            : '${l10n.autoReplyWeekday(run.$1)}–${l10n.autoReplyWeekday(run.$2)}',
      )
      .join(' · ');
  if (schedule.startMinute == schedule.endMinute) {
    return l10n.labelScheduleSummaryAllDay(days);
  }
  return l10n.labelScheduleSummary(
    days,
    _formatMinute(context, schedule.startMinute),
    _formatMinute(context, schedule.endMinute),
  );
}

/// Consecutive weekdays folded into runs, Monday first: {1,2,3,4,5,7} →
/// (1,5), (7,7). Runs of two stay two separate days, which reads better than
/// "Sat–Sun".
List<(int, int)> _dayRuns(Set<int> days) {
  final sorted = days.toList()..sort();
  final runs = <(int, int)>[];
  for (final day in sorted) {
    if (runs.isNotEmpty && runs.last.$2 == day - 1) {
      runs.last = (runs.last.$1, day);
    } else {
      runs.add((day, day));
    }
  }
  return [
    for (final run in runs)
      if (run.$2 - run.$1 == 1) ...[
        (run.$1, run.$1),
        (run.$2, run.$2),
      ] else
        run,
  ];
}

String _formatMinute(BuildContext context, int minute) =>
    TimeOfDay(hour: minute ~/ 60, minute: minute % 60).format(context);

/// One label's active hours and what happens outside them.
class LabelScheduleScreen extends ConsumerWidget {
  const LabelScheduleScreen({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final schedule = ref.watch(labelSchedulesProvider)[label];
    final notifier = ref.read(labelSchedulesProvider.notifier);
    void update(LabelSchedule next) => notifier.set(label, next);

    Future<void> pickTime({required bool start}) async {
      final current = schedule;
      if (current == null) return;
      final minute = start ? current.startMinute : current.endMinute;
      final picked = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
      );
      if (picked == null) return;
      final chosen = picked.hour * 60 + picked.minute;
      // Read again: the schedule may have changed while the picker was open.
      final latest = ref.read(labelSchedulesProvider)[label];
      if (latest == null) return;
      update(
        start
            ? latest.copyWith(startMinute: chosen)
            : latest.copyWith(endMinute: chosen),
      );
    }

    return Scaffold(
      appBar: WeftAppBar(title: Text(label)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            SwitchListTile(
              title: Text(l10n.labelScheduleActiveHoursTitle),
              subtitle: Text(l10n.labelScheduleActiveHoursSubtitle),
              value: schedule != null,
              onChanged: (on) =>
                  notifier.set(label, on ? LabelSchedule() : null),
              contentPadding: EdgeInsets.zero,
            ),
            if (schedule != null) ...[
              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: l10n.labelScheduleDaysTitle,
                subtitle: l10n.labelScheduleDaysSubtitle,
                more: l10n.labelScheduleDaysMore,
              ),
              Wrap(
                spacing: WeftSpace.xs,
                runSpacing: WeftSpace.xs,
                children: [
                  for (var day = DateTime.monday; day <= DateTime.sunday; day++)
                    FilterChip(
                      label: Text(l10n.autoReplyWeekday(day)),
                      selected: schedule.days.contains(day),
                      onSelected: (on) {
                        final days = {...schedule.days};
                        if (on) {
                          days.add(day);
                        } else {
                          days.remove(day);
                        }
                        // At least one day: none would be "never on", which
                        // is switching the label's chats off for good.
                        if (days.isEmpty) return;
                        update(schedule.copyWith(days: days));
                      },
                    ),
                ],
              ),
              const SizedBox(height: WeftSpace.sm),
              _TimeTile(
                icon: Icons.wb_sunny_outlined,
                label: l10n.labelScheduleStartLabel,
                title: l10n.notificationsQuietFrom,
                value: _formatMinute(context, schedule.startMinute),
                onTap: () => pickTime(start: true),
              ),
              _TimeTile(
                icon: Icons.bedtime_outlined,
                label: l10n.labelScheduleEndLabel,
                title: l10n.notificationsQuietUntil,
                value: _formatMinute(context, schedule.endMinute),
                onTap: () => pickTime(start: false),
              ),
              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: l10n.labelScheduleOutsideTitle,
                subtitle: l10n.labelScheduleOutsideSubtitle,
              ),
              SwitchListTile(
                title: Text(l10n.labelScheduleHideTitle),
                subtitle: Text(l10n.labelScheduleHideSubtitle),
                value: schedule.hideOutside,
                onChanged: (v) => update(schedule.copyWith(hideOutside: v)),
                contentPadding: EdgeInsets.zero,
              ),
              SwitchListTile(
                title: Text(l10n.labelScheduleMuteTitle),
                subtitle: Text(l10n.labelScheduleMuteSubtitle),
                value: schedule.muteOutside,
                onChanged: (v) => update(schedule.copyWith(muteOutside: v)),
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One end of the active hours, read out as a value that can be changed.
class _TimeTile extends StatelessWidget {
  const _TimeTile({
    required this.icon,
    required this.label,
    required this.title,
    required this.value,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String title;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      label: label,
      value: value,
      hint: context.l10n.notificationsChangeTimeHint,
      excludeSemantics: true,
      onTap: onTap,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        title: Text(title),
        trailing: Text(value, style: context.text.titleMedium),
        onTap: onTap,
      ),
    );
  }
}
