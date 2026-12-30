import 'package:flutter/material.dart';

import 'localisation.dart';

/// Date then time, starting at [from]; null when either step is dismissed or
/// the moment picked has already passed.
Future<DateTime?> pickScheduleTime(
  BuildContext context, {
  required DateTime from,
}) async {
  final now = DateTime.now();
  final start = from.isAfter(now) ? from : now;
  final date = await showDatePicker(
    context: context,
    initialDate: start,
    firstDate: DateTime(now.year, now.month, now.day),
    lastDate: now.add(const Duration(days: 365)),
  );
  if (date == null || !context.mounted) return null;
  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay.fromDateTime(start),
  );
  if (time == null || !context.mounted) return null;
  final when = DateTime(
    date.year,
    date.month,
    date.day,
    time.hour,
    time.minute,
  );
  if (!when.isAfter(DateTime.now())) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(context.l10n.chatTimeAlreadyPast)));
    return null;
  }
  return when;
}
