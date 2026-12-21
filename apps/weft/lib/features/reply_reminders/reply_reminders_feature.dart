import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_core/weft_core.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/reply_reminder_providers.dart';
import '../settings/reply_reminders_screen.dart';

/// Reply reminders, as the shell sees them: a row under Notifications, and
/// the chat list to queue and take back reminders from.
///
/// An adapter over the code where it lives today; the code itself moves into
/// a package of its own in a later step.
class ReplyRemindersFeature extends SennitFeature {
  const ReplyRemindersFeature();

  @override
  String get id => 'reply_reminders';

  @override
  List<SettingsEntry> settingsEntries(FeatureContext c) => [
    SettingsEntry(
      id: 'reply_reminders/settings',
      section: SettingsSection.notifications,
      icon: Icons.notifications_active_outlined,
      title: (context) => context.l10n.replyRemindersTitle,
      page: (_) => const ReplyRemindersScreen(),
      tile: (_) => const _ReplyRemindersTile(),
      searchRows: (context) {
        final l10n = context.l10n;
        return [
          (
            title: l10n.replyRemindersEnableTitle,
            subtitle: l10n.replyRemindersEnableSubtitle,
          ),
          (
            title: l10n.replyRemindersIntervalTitle,
            subtitle: l10n.replyRemindersIntervalSubtitle,
          ),
          (
            title: l10n.replyRemindersIncludeMutedTitle,
            subtitle: l10n.replyRemindersIncludeMutedSubtitle,
          ),
          (
            title: l10n.replyRemindersQuietHoursTitle,
            subtitle: l10n.replyRemindersQuietHoursSubtitle,
          ),
          (
            title: l10n.replyRemindersReactionsTitle,
            subtitle: l10n.replyRemindersReactionsSubtitle,
          ),
        ];
      },
    ),
  ];

  /// A chat read and not answered is queued a reminder, and one answered has
  /// its reminders taken back. A no-op until the user switches reminders on.
  @override
  void onChats(FeatureContext c, List<Chat> chats) =>
      unawaited(c.read(replyReminderServiceProvider).onChats(chats));

  @override
  Future<void> onSignedOut(FeatureContext c) =>
      c.read(replyReminderServiceProvider).clear();
}

/// The way into reply reminders, saying whether they are on.
class _ReplyRemindersTile extends ConsumerWidget {
  const _ReplyRemindersTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(replyReminderSettingsProvider);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(context.l10n.replyRemindersTitle),
      subtitle: Text(
        settings.enabled
            ? replyReminderIntervalLabel(context, settings.interval)
            : context.l10n.replyRemindersRowSubtitleOff,
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const ReplyRemindersScreen()),
      ),
    );
  }
}
