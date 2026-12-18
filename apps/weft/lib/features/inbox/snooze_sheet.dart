import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/snooze.dart';
import '../schedule/scheduled_screen.dart' show pickScheduleTime;

/// What the snooze sheet answered: a preset's time, or "pick one" — the date
/// and time pickers open after the sheet has closed.
sealed class _SnoozeChoice {
  const _SnoozeChoice();
}

class _At extends _SnoozeChoice {
  const _At(this.when);
  final DateTime when;
}

class _Custom extends _SnoozeChoice {
  const _Custom();
}

/// Asks until when to snooze. Null when the reader dismissed it.
Future<DateTime?> showSnoozeSheet(BuildContext context) async {
  final l10n = context.l10n;
  final now = clock.now();
  final choice = await showWeftPanel<_SnoozeChoice>(
    context: context,
    showDragHandle: true,
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      final today = DateTime(now.year, now.month, now.day);
      String when(DateTime at) {
        final day = DateTime(at.year, at.month, at.day);
        return day == today
            ? DateFormat.Hm().format(at)
            : DateFormat.MMMEd().add_Hm().format(at);
      }

      ListTile row(IconData icon, String label, DateTime at) => ListTile(
        leading: Icon(icon),
        title: Text(label),
        trailing: Text(
          when(at),
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
        ),
        onTap: () => Navigator.of(context).pop(_At(at)),
      );

      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  WeftSpace.md,
                  WeftSpace.sm,
                  WeftSpace.md,
                  WeftSpace.xs,
                ),
                child: Semantics(
                  header: true,
                  child: Text(
                    l10n.snoozeSheetTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
              for (final (preset, at) in snoozePresets(now))
                switch (preset) {
                  SnoozePreset.oneHour => row(
                    Icons.schedule_rounded,
                    l10n.snoozeOneHour,
                    at,
                  ),
                  SnoozePreset.thisEvening => row(
                    Icons.nights_stay_outlined,
                    l10n.snoozeThisEvening,
                    at,
                  ),
                  SnoozePreset.tomorrowMorning => row(
                    Icons.wb_twilight_rounded,
                    l10n.snoozeTomorrowMorning,
                    at,
                  ),
                  SnoozePreset.nextWeek => row(
                    Icons.date_range_rounded,
                    l10n.snoozeNextWeek,
                    at,
                  ),
                },
              ListTile(
                leading: const Icon(Icons.edit_calendar_outlined),
                title: Text(l10n.snoozePickTime),
                onTap: () => Navigator.of(context).pop(const _Custom()),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  WeftSpace.md,
                  WeftSpace.xs,
                  WeftSpace.md,
                  WeftSpace.md,
                ),
                child: Text(
                  l10n.snoozeSheetFootnote,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
  if (choice == null || !context.mounted) return null;
  return switch (choice) {
    _At(when: final at) => at,
    _Custom() => pickScheduleTime(
      context,
      from: now.add(const Duration(hours: 3)),
    ),
  };
}

/// Asks until when, then snoozes each of [chatIds] and says so.
///
/// False when the reader dismissed the sheet, so a caller with a selection to
/// clear can leave it as it was.
Future<bool> chooseAndSnooze(
  BuildContext context,
  WidgetRef ref,
  Iterable<String> chatIds,
) async {
  final ids = chatIds.toList();
  final container = ProviderScope.containerOf(context, listen: false);
  final until = await showSnoozeSheet(context);
  if (until == null || !context.mounted) return false;
  snoozeChatsFrom(ref, ids, until);
  final l10n = context.l10n;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(snoozedUntilLabel(l10n, until)),
        action: SnackBarAction(
          label: l10n.snoozeUndo,
          onPressed: () => unsnoozeChatsIn(container, ids),
        ),
      ),
    );
  return true;
}
