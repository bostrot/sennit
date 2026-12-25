import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart' show AiPrompt, storedAiPrompt;
import 'package:weft_design/weft_design.dart' show WeftDesign;
import 'package:weft_notify/weft_notify.dart'
    show NotificationPolicy, ReactionNotifications;
import 'package:weft_store/weft_store.dart';

import '../services/ai/ai_binding.dart';
import '../services/attachments/chat_prefetch.dart'
    show MediaPrefetch, mediaPrefetch;
import '../services/companion/companion_tools.dart';
import '../services/links/link_preview_service.dart' show LinkPreviewSettings;
import '../services/notifications/chat_sound_settings.dart'
    show canChooseChatSound;
import '../services/notifications/push_registration.dart' show PushGatewayMode;
import '../services/snapshot/snapshot_writer.dart' show SnapshotSettings;
import '../services/web/pairing_registry.dart' show PairingRegistry;
import '../services/web/relay_connection.dart' show RelayStatus;
import 'inbox_shortcuts.dart';
import 'mcp_service.dart';
import 'sennit_web_providers.dart';
import 'shortcuts.dart' show composerHasSoftKeyboard;
import 'stores.dart';
import 'transcription_service.dart' show transcriptionExcludedNetworks;

/// The folded parts of the settings, one per page that has one.
enum AdvancedArea {
  sync,
  messengers,
  notifications,
  look,
  widgets,
  chats,
  storage,
  previews,
  recovery,
  ai,
  prompts,
  companion,
  calendar,
}

/// A setting that sits in a folded part, and how to tell that the user moved
/// it away from its default.
///
/// The one list behind "2 changed" on a fold, the badge in search and the
/// switch's start value. A setting added to a folded part belongs here too.
enum AdvancedSetting {
  syncSecrets(AdvancedArea.sync),
  hiddenNetworks(AdvancedArea.messengers),
  mentionsOnly(AdvancedArea.notifications),
  mentionsBreakMute(AdvancedArea.notifications),
  reactions(AdvancedArea.notifications),
  reactionSound(AdvancedArea.notifications),
  quietMentions(AdvancedArea.notifications),
  quietSilently(AdvancedArea.notifications),
  push(AdvancedArea.notifications),
  density(AdvancedArea.look),
  messageTextSize(AdvancedArea.look),
  chatListTitle(AdvancedArea.look),
  chatListIcons(AdvancedArea.look),
  hideDeleted(AdvancedArea.look),
  emojiBubble(AdvancedArea.look),
  severalNetworks(AdvancedArea.look),
  widgetPreviews(AdvancedArea.widgets),
  widgetNames(AdvancedArea.widgets),
  widgetNetworks(AdvancedArea.widgets),
  sendWithReturn(AdvancedArea.chats),
  sendOnEnter(AdvancedArea.chats),
  loadAhead(AdvancedArea.storage),
  previewsEncrypted(AdvancedArea.previews),
  previewNetworks(AdvancedArea.previews),
  aiSources(AdvancedArea.ai),
  voiceLanguage(AdvancedArea.ai),
  voiceNetworks(AdvancedArea.ai),
  autoReply(AdvancedArea.ai),
  prompts(AdvancedArea.prompts),
  companionTools(AdvancedArea.companion),
  calendarMirror(AdvancedArea.calendar),
  calendarMirrorSubscribed(AdvancedArea.calendar);

  const AdvancedSetting(this.area);

  final AdvancedArea area;

  /// Whether it is in a folded part on this device. Elsewhere it stands in the
  /// open, or the device has no such setting.
  bool get foldedHere => switch (this) {
    sendWithReturn || sendOnEnter => composerHasSoftKeyboard,
    chatListTitle ||
    chatListIcons => kIsWeb || defaultTargetPlatform != TargetPlatform.macOS,
    // Android keeps it in the channel, where Sennit cannot read it.
    reactionSound => !canChooseChatSound,
    _ => true,
  };

  /// Whether it differs from its default in [settings].
  bool changedIn(SettingsStore settings) {
    if (!foldedHere) return false;
    NotificationPolicy policy() => NotificationPolicy.fromJson(
      settings.getJson(WeftSettings.notifyPolicy),
    );
    bool has(String key) => (settings.getString(key) ?? '').isNotEmpty;
    bool scaled(String key, double normal) =>
        (settings.getDouble(key) ?? normal) != normal;

    return switch (this) {
      syncSecrets => settings.getBool(WeftSettings.syncSecrets),
      hiddenNetworks => _listed(settings, WeftSettings.inboxHiddenFromAll),
      mentionsOnly => policy().mentionsOnly,
      mentionsBreakMute => !policy().mentionsBypassMute,
      reactions => policy().reactionMode != ReactionNotifications.everywhere,
      reactionSound => policy().reactionsMakeSound,
      quietMentions => !(policy().quietHours?.allowMentions ?? true),
      quietSilently => policy().quietHours?.deliverSilently ?? false,
      push =>
        settings.getString(WeftSettings.notifyPushMode) ==
            PushGatewayMode.custom.name,
      density => scaled(WeftSettings.density, 0),
      messageTextSize => scaled(WeftSettings.messageTextScale, 1),
      chatListTitle =>
        (settings.getString(WeftSettings.inboxTitleMode) ??
                InboxTitleMode.standard.id) !=
            InboxTitleMode.standard.id,
      chatListIcons => _shortcutsChanged(settings) || _barsChanged(settings),
      hideDeleted => settings.getBool(WeftSettings.hideDeletedMessages),
      emojiBubble => !settings.getBool(
        WeftSettings.emojiOnlyBubble,
        fallback: true,
      ),
      severalNetworks => settings.getBool(WeftSettings.railMultiSelect),
      widgetPreviews => !SnapshotSettings.fromStore(settings).includePreviews,
      widgetNames => !SnapshotSettings.fromStore(settings).includeSenderNames,
      widgetNetworks => SnapshotSettings.fromStore(
        settings,
      ).excludedNetworks.isNotEmpty,
      sendWithReturn => settings.getBool(WeftSettings.sendWithReturn),
      sendOnEnter => !settings.getBool(
        WeftSettings.sendOnEnter,
        fallback: true,
      ),
      loadAhead => mediaPrefetch(settings) != MediaPrefetch.wifi,
      previewsEncrypted => LinkPreviewSettings.fromStore(
        settings,
      ).encryptedRooms,
      previewNetworks => LinkPreviewSettings.fromStore(
        settings,
      ).excludedNetworks.isNotEmpty,
      aiSources =>
        has(WeftSettings.aiSourceChat) ||
            has(WeftSettings.aiSourceSearch) ||
            has(WeftSettings.aiSourceVoice),
      voiceLanguage => has(WeftSettings.transcriptionLanguage),
      voiceNetworks => transcriptionExcludedNetworks(settings).isNotEmpty,
      autoReply => _listed(settings, WeftSettings.autoReplyRules),
      prompts => AiPrompt.values.any(
        (prompt) => storedAiPrompt(settings.aiPrompts, prompt) != null,
      ),
      companionTools => CompanionToolSettings.fromJson(
        settings.getJson(kCompanionToolsKey),
      ).any,
      calendarMirror => settings.getBool(WeftSettings.calendarMirror),
      calendarMirrorSubscribed => settings.getBool(
        WeftSettings.calendarMirrorSubscribed,
      ),
    };
  }

  /// Whether the JSON row [key] holds a list with anything in it.
  static bool _listed(SettingsStore settings, String key) =>
      settings.getJson(key)?.values.any((v) => v is List && v.isNotEmpty) ??
      false;

  /// Whether a design's bars were arranged, in any design: the choice is
  /// synced, and there again when the design is.
  static bool _barsChanged(SettingsStore settings) => WeftDesign.values.any((
    design,
  ) {
    final bar = settings.getJson(WeftSettings.inboxBar(design.name));
    final top = bar?['top'];
    return bar?['bottom'] is List ||
        // "Reset to default" writes the default down.
        top is List && !listEquals(top, [for (final s in HomeBar.header) s.id]);
  });

  static bool _shortcutsChanged(SettingsStore settings) {
    final ids = settings.getJson(WeftSettings.inboxShortcuts)?['ids'];
    if (ids is! List) return false;
    final normal = [for (final s in kDefaultInboxShortcuts) s.id];
    return ids.length != normal.length ||
        ids.indexed.any((entry) => entry.$2 != normal[entry.$1]);
  }
}

/// The settings, or null while there is no database.
final _settingsProvider = Provider<SettingsStore?>(
  (ref) => storesOrNull(ref)?.settings,
);

/// The advanced settings the user has changed, for a widget's build.
///
/// Read there rather than kept in a provider of its own: a provider behind
/// [settingsRevisionProvider] that others are derived from is brought up to
/// date while the page that was covered builds again, which Flutter refuses.
Set<AdvancedSetting> watchChangedAdvancedSettings(WidgetRef ref) {
  ref.watch(settingsRevisionProvider);
  final settings = ref.watch(_settingsProvider);
  if (settings == null) return const {};
  return {
    for (final setting in AdvancedSetting.values)
      if (setting.changedIn(settings)) setting,
  };
}

/// Whether the folded parts are open and Tools & connections is listed.
final showAdvancedProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return false;
  return settings.getBool(
    WeftSettings.showAdvanced,
    fallback: settings.getBool(WeftSettings.advancedStart),
  );
});

void writeShowAdvanced(WidgetRef ref, {required bool on}) {
  ref
      .read(storesProvider)
      .settings
      .setBool(WeftSettings.showAdvanced, value: on);
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// Works out once what "Show advanced settings" starts as on this device: on
/// for somebody who changed an advanced setting or uses one of the tools.
/// Everybody else starts simple; who knew the settings before gets a note.
///
/// Before anything is drawn, and after nothing else: a setting changed later
/// must not turn the switch by itself.
void decideAdvancedStart(SettingsStore settings, {bool calendarLinks = false}) {
  if (settings.getString(WeftSettings.advancedStart) != null) return;
  final existing =
      settings.getBool(WeftSettings.onboardingDone) ||
      settings.getBool(WeftSettings.walkthroughDone);
  final advanced =
      existing &&
      (calendarLinks ||
          toolsSetUp(settings) ||
          AdvancedSetting.values.any((s) => s.changedIn(settings)));
  settings.setBool(WeftSettings.advancedStart, value: advanced);
  if (existing && !advanced) {
    settings.setBool(WeftSettings.advancedNote, value: true);
  }
}

/// Whether anything under Tools & connections is set up in [settings].
bool toolsSetUp(SettingsStore settings) {
  bool has(String key) => (settings.getString(key) ?? '').trim().isNotEmpty;
  return has(WeftSettings.homeAssistantUrl) ||
      has(WeftSettings.paperlessUrl) ||
      has(kSennitWebRelayUrl) ||
      _hasMcpKey(settings) ||
      AdvancedSetting._listed(settings, PairingRegistry.settingsKey);
}

/// Whether a program may still sign in to the MCP server.
bool _hasMcpKey(SettingsStore settings) {
  final keys = settings.getJson(kMcpKeysSetting)?['keys'];
  return keys is List &&
      keys.whereType<Map<Object?, Object?>>().any((k) => k['revoked'] != true);
}

/// Whether something under Tools & connections is set up, running or failing.
/// The entry is then listed whatever the switch says: what runs never hides.
final toolsInUseProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  final stores = storesOrNull(ref);
  if (stores == null) return false;
  if (toolsSetUp(stores.settings) ||
      stores.calendarLinksLost ||
      (stores.calendarIcsUrl ?? '').trim().isNotEmpty) {
    return true;
  }
  final web = ref.watch(sennitWebServerProvider);
  return web.running ||
      web.failed ||
      web.relay != RelayStatus.off ||
      ref.watch(mcpServiceProvider).boundPort != null;
});
