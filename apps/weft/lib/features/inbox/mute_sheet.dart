import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/chat_mute.dart';
import '../../app/localisation.dart';

/// How long a mute chosen in the app lasts.
///
/// The same lengths other messengers offer, short enough to cover a meeting or
/// a night, a day for a group that will not stop talking today, and long
/// enough to sit out a busy week, plus the open-ended mute the menu used to
/// write on its own. A day is 24 hours from now, as Signal counts it.
enum MuteLength {
  oneHour(Duration(hours: 1)),
  eightHours(Duration(hours: 8)),
  oneDay(Duration(days: 1)),
  oneWeek(Duration(days: 7)),
  untilUnmuted(null);

  const MuteLength(this.duration);

  /// Null for [untilUnmuted]: no end.
  final Duration? duration;
}

/// Asks how long to mute for. Null when the reader dismissed the sheet.
Future<MuteLength?> showMuteSheet(BuildContext context) {
  final l10n = context.l10n;
  return showWeftPanel<MuteLength>(
    context: context,
    showDragHandle: true,
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      ListTile row(MuteLength length, IconData icon, String label) => ListTile(
        leading: Icon(icon),
        title: Text(label),
        onTap: () => Navigator.of(context).pop(length),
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
                    l10n.muteSheetTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
              row(
                MuteLength.oneHour,
                Icons.schedule_rounded,
                l10n.muteForOneHour,
              ),
              row(
                MuteLength.eightHours,
                Icons.nights_stay_outlined,
                l10n.muteForEightHours,
              ),
              row(MuteLength.oneDay, Icons.today_outlined, l10n.muteForOneDay),
              row(
                MuteLength.oneWeek,
                Icons.date_range_rounded,
                l10n.muteForOneWeek,
              ),
              row(
                MuteLength.untilUnmuted,
                Icons.notifications_off_outlined,
                l10n.muteUntilUnmuted,
              ),
              // Which kind of mute ends up where — the open question the
              // menu has to answer, since only one of them follows the reader
              // to their other apps.
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  WeftSpace.md,
                  WeftSpace.xs,
                  WeftSpace.md,
                  WeftSpace.md,
                ),
                child: Text(
                  l10n.muteSheetFootnote,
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
}

/// Asks how long, then mutes each of [chatIds] for that long.
///
/// False when the reader dismissed the sheet, so a caller with a selection to
/// clear can leave it as it was.
Future<bool> chooseAndMute(
  BuildContext context,
  WidgetRef ref,
  Iterable<String> chatIds,
) async {
  final length = await showMuteSheet(context);
  if (length == null) return false;
  for (final id in chatIds.toList()) {
    await muteChatFor(ref, id, duration: length.duration);
  }
  return true;
}
