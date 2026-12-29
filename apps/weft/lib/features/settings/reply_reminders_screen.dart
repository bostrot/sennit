import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_notify/weft_notify.dart';

import '../../app/auto_reply_providers.dart' show autoReplyEndpointProvider;
import '../../app/localisation.dart';
import '../../app/reply_reminder_providers.dart';
import 'excluded_chats_list.dart';
import 'settings_section.dart';

/// "Every 30 minutes", "Every 3 hours" — an interval as the settings say it.
String replyReminderIntervalLabel(BuildContext context, Duration interval) {
  final l10n = context.l10n;
  return interval.inMinutes % 60 == 0
      ? l10n.replyRemindersEveryHours(interval.inHours)
      : l10n.replyRemindersEveryMinutes(interval.inMinutes);
}

/// Reply reminders: a nudge about a message read and not answered.
///
/// Off unless switched on, and everything below the switch is hidden while it
/// is off, the way the notification master switch hides what it disables.
class ReplyRemindersScreen extends ConsumerWidget {
  const ReplyRemindersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(replyReminderSettingsProvider);
    final notifier = ref.read(replyReminderSettingsProvider.notifier);
    final aiAvailable = ref.watch(autoReplyEndpointProvider) != null;
    void update(ReplyReminderSettings Function(ReplyReminderSettings) change) =>
        notifier.edit(change);

    // The interval on file, even if it is not one of the presets, so a value
    // from an older build is shown as selected rather than as nothing.
    final intervals = {...kReplyReminderIntervals, settings.interval}.toList()
      ..sort();

    return Scaffold(
      appBar: WeftAppBar(title: Text(context.l10n.replyRemindersTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            SwitchListTile(
              title: Text(context.l10n.replyRemindersEnableTitle),
              subtitle: Text(context.l10n.replyRemindersEnableSubtitle),
              value: settings.enabled,
              onChanged: (v) => update((s) => s.copyWith(enabled: v)),
              contentPadding: EdgeInsets.zero,
            ),
            ShowMore(
              context.l10n.replyRemindersEnableMore,
              about: context.l10n.replyRemindersEnableTitle,
            ),
            // Shown with reminders off too: the inbox's "needs reply" filter
            // goes by the same rule.
            SwitchListTile(
              title: Text(context.l10n.replyRemindersReactionsTitle),
              subtitle: Text(context.l10n.replyRemindersReactionsSubtitle),
              value: settings.reactionsCountAsReply,
              onChanged: (v) =>
                  update((s) => s.copyWith(reactionsCountAsReply: v)),
              contentPadding: EdgeInsets.zero,
            ),
            if (settings.enabled) ...[
              // Only with a model to ask: without one the switch would do
              // nothing, and every reminder comes as before.
              if (aiAvailable) ...[
                SwitchListTile(
                  title: Text(context.l10n.replyRemindersAskAiTitle),
                  subtitle: Text(context.l10n.replyRemindersAskAiSubtitle),
                  value: settings.askAi,
                  onChanged: (v) => update((s) => s.copyWith(askAi: v)),
                  contentPadding: EdgeInsets.zero,
                ),
                ShowMore(
                  context.l10n.replyRemindersAskAiMore,
                  about: context.l10n.replyRemindersAskAiTitle,
                ),
              ],
              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: context.l10n.replyRemindersIntervalTitle,
                subtitle: context.l10n.replyRemindersIntervalSubtitle,
              ),
              Wrap(
                spacing: WeftSpace.sm,
                runSpacing: WeftSpace.sm,
                children: [
                  for (final interval in intervals)
                    ChoiceChip(
                      label: Text(
                        replyReminderIntervalLabel(context, interval),
                      ),
                      selected: interval == settings.interval,
                      onSelected: (_) =>
                          update((s) => s.copyWith(interval: interval)),
                    ),
                ],
              ),

              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: context.l10n.replyRemindersWhichChatsTitle,
                subtitle: context.l10n.replyRemindersWhichChatsSubtitle,
                more: context.l10n.replyRemindersWhichChatsMore,
              ),
              SwitchListTile(
                title: Text(context.l10n.replyRemindersIncludeGroupsTitle),
                subtitle: Text(
                  context.l10n.replyRemindersIncludeGroupsSubtitle(
                    kReplyReminderMaxGroupPeers,
                  ),
                ),
                value: settings.includeGroups,
                onChanged: (v) => update((s) => s.copyWith(includeGroups: v)),
                contentPadding: EdgeInsets.zero,
              ),
              SwitchListTile(
                title: Text(context.l10n.replyRemindersIncludeMutedTitle),
                subtitle: Text(context.l10n.replyRemindersIncludeMutedSubtitle),
                value: settings.includeMuted,
                onChanged: (v) => update((s) => s.copyWith(includeMuted: v)),
                contentPadding: EdgeInsets.zero,
              ),
              SwitchListTile(
                title: Text(context.l10n.replyRemindersQuietHoursTitle),
                subtitle: Text(context.l10n.replyRemindersQuietHoursSubtitle),
                value: settings.respectQuietHours,
                onChanged: (v) =>
                    update((s) => s.copyWith(respectQuietHours: v)),
                contentPadding: EdgeInsets.zero,
              ),

              const Divider(height: WeftSpace.xl),
              ExcludedChatsRow(
                title: context.l10n.replyRemindersExcludedTitle,
                explanation: context.l10n.replyRemindersExcludedSubtitle,
                excluded: replyReminderSettingsProvider.select(
                  (s) => s.excludedChats,
                ),
                onChanged: notifier.setChatExcluded,
                icon: Icons.notifications_paused_outlined,
                includeAgainTooltip: context.l10n.replyRemindersIncludeAgain,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
