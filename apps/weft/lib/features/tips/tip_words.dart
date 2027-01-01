import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/localisation.dart';
import '../../app/tip_providers.dart';
import '../../services/tips/tip.dart';

/// How a tip looks and what it says.
typedef TipLook = ({IconData icon, Color hue});

TipLook tipLook(Tip tip) => switch (tip) {
  Tip.quietHours => (icon: Icons.bedtime_rounded, hue: const Color(0xFF4F5BD5)),
  Tip.replyReminders => (
    icon: Icons.reply_rounded,
    hue: const Color(0xFFE0662B),
  ),
  Tip.mergedChats => (
    icon: Icons.call_merge_rounded,
    hue: const Color(0xFF1E9E74),
  ),
  Tip.keepArchived => (
    icon: Icons.archive_rounded,
    hue: const Color(0xFF8A6D3B),
  ),
  Tip.sync => (icon: Icons.devices_rounded, hue: const Color(0xFF1D7FC4)),
  Tip.snooze => (icon: Icons.snooze_rounded, hue: const Color(0xFFC2378B)),
  Tip.voiceAsText => (
    icon: Icons.graphic_eq_rounded,
    hue: const Color(0xFF7B4DD8),
  ),
  Tip.widgets => (icon: Icons.widgets_rounded, hue: const Color(0xFF0E94A0)),
  Tip.appLock => (icon: Icons.lock_rounded, hue: const Color(0xFF5B6B7F)),
  Tip.searchByMeaning => (
    icon: Icons.manage_search_rounded,
    hue: const Color(0xFFB8860B),
  ),
};

typedef TipWords = ({String title, String body, String action});

TipWords tipWords(BuildContext context, WidgetRef ref, Tip tip) {
  final l10n = context.l10n;
  final desktop = switch (defaultTargetPlatform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    _ => false,
  };
  // The device's own 12- or 24-hour clock.
  MediaQuery.alwaysUse24HourFormatOf(context);
  String at(int minute) =>
      clockFormat().format(DateTime(2026, 1, 1, minute ~/ 60, minute % 60));
  final night = defaultQuietHours();

  return switch (tip) {
    Tip.quietHours => (
      title: l10n.tipQuietHoursTitle,
      body: l10n.tipQuietHoursBody(at(night.startMinute), at(night.endMinute)),
      action: l10n.tipActionTurnOn,
    ),
    Tip.replyReminders => (
      title: l10n.tipReplyRemindersTitle,
      body: l10n.tipReplyRemindersBody,
      action: l10n.tipActionTurnOn,
    ),
    Tip.mergedChats => (
      title: l10n.tipMergedChatsTitle,
      body: l10n.tipMergedChatsBody,
      action: l10n.tipActionLook,
    ),
    Tip.keepArchived => (
      title: l10n.tipKeepArchivedTitle,
      body: l10n.tipKeepArchivedBody,
      action: l10n.tipActionTurnOn,
    ),
    Tip.sync => (
      title: l10n.tipSyncTitle,
      body: l10n.tipSyncBody,
      action: l10n.tipActionTurnOn,
    ),
    Tip.snooze => (
      title: l10n.tipSnoozeTitle,
      body: desktop ? l10n.tipSnoozeBodyPointer : l10n.tipSnoozeBody,
      action: l10n.tipActionGotIt,
    ),
    Tip.voiceAsText => (
      title: l10n.tipVoiceTitle,
      body: l10n.tipVoiceBody,
      action: l10n.tipActionLearnMore,
    ),
    Tip.widgets => (
      title: l10n.tipWidgetsTitle,
      body: l10n.tipWidgetsBody,
      action: l10n.tipActionSetUp,
    ),
    Tip.appLock => (
      title: l10n.tipAppLockTitle,
      body: _lockBody(l10n, ref, desktop: desktop),
      action: l10n.tipActionSetUp,
    ),
    Tip.searchByMeaning => (
      title: l10n.tipSearchTitle,
      body: l10n.tipSearchBody,
      action: l10n.tipActionLearnMore,
    ),
  };
}

/// Names only what the machine can open the lock with.
String _lockBody(AppL10n l10n, WidgetRef ref, {required bool desktop}) {
  if (!desktop) return l10n.tipAppLockBody;
  final biometrics = ref.watch(tipBiometricsProvider).value ?? false;
  if (!biometrics) return l10n.tipAppLockBodyPin;
  return l10n.tipAppLockBodyOr(
    defaultTargetPlatform == TargetPlatform.windows
        ? 'Windows Hello'
        : 'Touch ID',
  );
}
