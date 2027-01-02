import 'package:flutter/material.dart';
import 'package:weft_mcp/weft_mcp.dart';

import '../services/companion/companion_tool_desk.dart';
import '../services/companion/companion_tools.dart';
import 'localisation.dart';

/// Words for the companion's tools that its chat and its settings share.

String companionModeLabel(AppL10n l10n, CompanionToolMode mode) =>
    switch (mode) {
      CompanionToolMode.manual => l10n.companionModeManual,
      CompanionToolMode.askActions => l10n.companionModeAsk,
      CompanionToolMode.trusted => l10n.companionModeTrusted,
      CompanionToolMode.yolo => l10n.companionModeYolo,
    };

String companionModeBody(AppL10n l10n, CompanionToolMode mode) =>
    switch (mode) {
      CompanionToolMode.manual => l10n.companionModeManualBody,
      CompanionToolMode.askActions => l10n.companionModeAskBody,
      CompanionToolMode.trusted => l10n.companionModeTrustedBody,
      CompanionToolMode.yolo => l10n.companionModeYoloBody,
    };

IconData companionModeIcon(CompanionToolMode mode) => switch (mode) {
  CompanionToolMode.manual => Icons.back_hand_outlined,
  CompanionToolMode.askActions => Icons.rule_rounded,
  CompanionToolMode.trusted => Icons.how_to_reg_outlined,
  CompanionToolMode.yolo => Icons.bolt_rounded,
};

/// What the user sees a tool called: a word for Sennit's own, and for a
/// server's what it calls itself, with the server's name beside it.
String companionToolLabel(AppL10n l10n, CompanionToolActivity activity) {
  final server = activity.server;
  if (server != null) {
    return l10n.companionToolOfServer(
      companionVisibleText(activity.label ?? activity.tool),
      companionVisibleText(server),
    );
  }
  return switch (activity.tool) {
    'list_chats' => l10n.companionToolChats,
    'get_chat' => l10n.companionToolChat,
    'search_messages' => l10n.companionToolSearch,
    'list_contacts' => l10n.companionToolContacts,
    'bridge_status' => l10n.companionToolNetworks,
    'list_todos' => l10n.companionToolTodos,
    'list_calendar_events' => l10n.companionToolCalendar,
    'send_message' => l10n.companionToolSend,
    'schedule_message' => l10n.companionToolSchedule,
    'change_scheduled_message' => l10n.companionToolChangeScheduled,
    'cancel_scheduled_message' => l10n.companionToolCancelScheduled,
    'list_scheduled_messages' => l10n.settingsScheduledTitle,
    'list_broadcast_lists' => l10n.broadcastListsTitle,
    'find_settings' => l10n.companionToolFindSettings,
    'change_setting' => l10n.companionToolChangeSetting,
    'undo_setting' => l10n.companionToolUndoSetting,
    final other => other,
  };
}

/// Where what the companion uses goes, one sentence for each thing switched
/// on.
List<String> companionToolsPrivacy(
  AppL10n l10n,
  String name,
  CompanionToolSettings settings,
) => [
  if (settings.read) l10n.companionPrivacyRead(name),
  if (settings.write) l10n.companionPrivacyWrite(name),
  if (settings.changeSettings) l10n.companionPrivacySettings(name),
  if (settings.usesServers) l10n.companionPrivacyServers(name),
];

/// Why a server did not answer the way it should.
String companionServerFailure(AppL10n l10n, McpClientFailure failure) =>
    switch (failure) {
      McpClientFailure.unauthorized => l10n.companionServerUnauthorized,
      McpClientFailure.notMcp ||
      McpClientFailure.tooLarge ||
      McpClientFailure.refused => l10n.companionServerNotMcp,
      McpClientFailure.redirected => l10n.companionServerRedirected,
      McpClientFailure.timedOut => l10n.companionServerTimedOut,
      McpClientFailure.unreachable ||
      McpClientFailure.cancelled => l10n.companionServerUnreachable,
    };
