import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/ai_settings/setting_spec.dart';
import '../../app/billing_providers.dart';
import '../../services/billing/entitlements.dart';
import 'ai_advanced_screen.dart';
import 'ai_features_screen.dart';
import 'ai_privacy_screen.dart';
import 'ai_screen.dart';
import 'app_lock_screen.dart';
import 'auto_reply_screen.dart';
import 'backup_screen.dart';
import 'companion_screen.dart';
import 'delete_account_screen.dart';
import 'device_calendar_screen.dart';
import 'device_sync_screen.dart';
import 'devices_screen.dart';
import 'integrations_screen.dart';
import 'link_previews_screen.dart';
import 'mcp_screen.dart';
import 'notifications_screen.dart';
import 'occasions_screen.dart';
import 'person_memory_settings_screen.dart';
import 'pro_screen.dart';
import 'profile_picture_screen.dart';
import 'quick_messages_screen.dart';
import 'reply_reminders_screen.dart';
import 'security_screen.dart';
import 'sennit_web_screen.dart';
import 'settings_screen.dart';
import 'sms_screen.dart';
import 'storage_screen.dart';
import 'surfaces_screen.dart';
import 'updates_screen.dart';

/// The Pro feature the settings screen asks for before it opens [page].
ProFeature? _gate(SettingPage page) => switch (page) {
  SettingPage.ai ||
  SettingPage.aiFeatures ||
  SettingPage.aiAdvanced ||
  SettingPage.aiPrivacy ||
  SettingPage.personMemory ||
  SettingPage.autoReply => ProFeature.aiReplies,
  SettingPage.integrations => ProFeature.integrations,
  SettingPage.mcp => ProFeature.mcpServer,
  _ => null,
};

/// What `main.dart` puts behind [settingPageOpenerProvider]. [messengers]
/// and [discover] are pages of other features.
void Function(BuildContext context, SettingPage page) openSettingPage(
  Ref ref, {
  required Widget messengers,
  required Widget discover,
}) => (context, page) {
  final gate = _gate(page);
  if (gate != null && !ref.read(proControllerProvider).unlocks(gate)) {
    return pushProScreen(context);
  }
  final Widget screen;
  switch (page) {
    case SettingPage.pro:
      return pushProScreen(context);
    case SettingPage.settings:
      screen = const SettingsScreen();
    case SettingPage.chats:
      screen = SettingsPage.chats.screen;
    case SettingPage.privacy:
      screen = SettingsPage.privacy.screen;
    case SettingPage.networks:
      screen = SettingsPage.messengers.screen;
    case SettingPage.appearance:
      screen = SettingsPage.look.screen;
    case SettingPage.mainScreen:
      screen = const MainScreenSettingsScreen();
    case SettingPage.notifications:
      screen = const NotificationsScreen();
    case SettingPage.replyReminders:
      screen = const ReplyRemindersScreen();
    case SettingPage.occasions:
      screen = const OccasionsScreen();
    case SettingPage.storage:
      screen = const StorageScreen();
    case SettingPage.linkPreviews:
      screen = const LinkPreviewsScreen();
    case SettingPage.surfaces:
      screen = const SurfacesScreen();
    case SettingPage.ai:
      screen = const AiSettingsScreen();
    case SettingPage.aiFeatures:
      screen = const AiFeaturesScreen();
    case SettingPage.aiAdvanced:
      screen = const AiAdvancedScreen();
    case SettingPage.aiPrivacy:
      screen = const AiPrivacyScreen();
    case SettingPage.personMemory:
      screen = const PersonMemorySettingsScreen();
    case SettingPage.autoReply:
      screen = const AutoReplyScreen();
    case SettingPage.quickMessages:
      screen = const QuickMessagesScreen();
    case SettingPage.companion:
      screen = const CompanionScreen();
    case SettingPage.calendar:
      screen = const DeviceCalendarScreen();
    case SettingPage.messengers:
      screen = messengers;
    case SettingPage.integrations:
      screen = const IntegrationsScreen();
    case SettingPage.devices:
      screen = const DevicesScreen();
    case SettingPage.deviceSync:
      screen = const DeviceSyncScreen();
    case SettingPage.security:
      screen = const SecurityScreen();
    case SettingPage.backup:
      screen = const BackupScreen();
    case SettingPage.appLock:
      screen = const AppLockSettingsScreen();
    case SettingPage.sennitWeb:
      screen = const SennitWebScreen();
    case SettingPage.mcp:
      screen = const McpScreen();
    case SettingPage.sms:
      screen = const SmsScreen();
    case SettingPage.updates:
      screen = const UpdatesScreen();
    case SettingPage.discover:
      screen = discover;
    case SettingPage.profilePicture:
      screen = const ProfilePictureScreen();
    case SettingPage.deleteAccount:
      screen = const DeleteAccountScreen();
  }
  unawaited(
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen)),
  );
};
