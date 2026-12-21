import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_core/weft_core.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/occasion_providers.dart';
import '../settings/occasions_screen.dart';

/// Occasions and greetings, as the shell sees them: a row under
/// Notifications, and the chat list to find today's birthdays in.
///
/// An adapter over the code where it lives today; the code itself moves into
/// a package of its own in a later step.
class GreetingsFeature extends SennitFeature {
  const GreetingsFeature();

  @override
  String get id => 'greetings';

  @override
  List<SettingsEntry> settingsEntries(FeatureContext c) => [
    SettingsEntry(
      id: 'greetings/settings',
      section: SettingsSection.notifications,
      icon: Icons.cake_outlined,
      title: (context) => context.l10n.occasionsTitle,
      page: (_) => const OccasionsScreen(),
      tile: (_) => const _OccasionsTile(),
      searchRows: (context) {
        final l10n = context.l10n;
        return [
          (
            title: l10n.occasionsEnableTitle,
            subtitle: l10n.occasionsEnableSubtitle,
          ),
          (
            title: l10n.occasionsTimeTitle,
            subtitle: l10n.occasionsTimeSubtitle,
          ),
          (
            title: l10n.occasionsAutoSendTitle,
            subtitle: l10n.occasionsAutoSendSubtitle,
          ),
          (
            title: l10n.occasionsHolidaysTitle,
            subtitle: l10n.occasionsHolidaysSubtitle,
          ),
          (
            title: l10n.occasionsTemplatesTitle,
            subtitle: l10n.occasionsTemplatesSubtitle,
          ),
          (
            title: l10n.occasionsUpcomingTitle,
            subtitle: l10n.occasionsUpcomingSubtitle,
          ),
        ];
      },
    ),
  ];

  /// A birthday or a chosen holiday today gets its greeting prepared at the
  /// set time, once.
  @override
  void onChats(FeatureContext c, List<Chat> chats) =>
      unawaited(c.read(occasionServiceProvider).onChats(chats));

  @override
  Future<void> onSignedOut(FeatureContext c) =>
      c.read(occasionServiceProvider).clear();
}

/// The way into occasions and greetings, saying whether they are on.
class _OccasionsTile extends ConsumerWidget {
  const _OccasionsTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(occasionSettingsProvider);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(context.l10n.occasionsTitle),
      subtitle: Text(
        settings.enabled
            ? context.l10n.occasionsRowSubtitleOn(
                occasionTimeLabel(context, settings.minuteOfDay),
              )
            : context.l10n.occasionsRowSubtitleOff,
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const OccasionsScreen())),
    );
  }
}
