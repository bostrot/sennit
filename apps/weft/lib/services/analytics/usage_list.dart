import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;

import 'usage_stats.dart';

/// All that may go out after a yes to the question asked now. Whatever is not
/// in here is not sent: the question, the switch and PRIVACY.md name what is,
/// so a new line needs new words there, and a new question to who said yes.
///
/// Per event the fields it may carry, and what each may say; null for a
/// version number.
final Map<String, Map<String, Set<String>?>> kUsageList = {
  // A page of [UsagePage].
  kPageEvent: _always,
  kAppOpenedEvent: {..._always, 'system_version': null},
  'Bridge connected': {
    ..._always,
    'network': {for (final network in ChatNetwork.values) network.id},
  },
  'AI used': {
    ..._always,
    'feature': {for (final feature in AiUsage.values) feature.name},
  },
  'Device sync on': _always,
};

final Map<String, Set<String>?> _always = {
  'app_version': null,
  // Not a browser: Sennit Web is only a window to the phone.
  'platform': {for (final platform in TargetPlatform.values) platform.name},
};

final _version = RegExp(r'^\d+(\.\d+)*$');

/// Whether [kUsageList] has all of this event.
bool onUsageList({
  required String name,
  required String page,
  required Map<String, String> props,
}) {
  final fields = kUsageList[name];
  if (fields == null) return false;
  final pages = name == kPageEvent
      ? {for (final page in UsagePage.values) page.path}
      : const {'/'};
  return pages.contains(page) &&
      props.entries.every(
        (field) =>
            fields.containsKey(field.key) &&
            (fields[field.key]?.contains(field.value) ??
                _version.hasMatch(field.value)),
      );
}

/// The kinds of page that are counted, each with the screens that are one, by
/// the names `usageScreenName` gives them. A screen that is in none of them is
/// not counted.
enum UsagePage {
  /// Told once per start, when it first shows; see `CountsOpened`.
  chatList('/', {}),
  chat('/chat', {'chat'}),
  chatInfo('/chat-info', {
    'contact-profile',
    'group-members',
    'shared-media',
    'shared-links',
    'avatar-viewer',
    'merge',
  }),
  media('/media', {'media-viewer'}),
  search('/search', {'search'}),
  newChat('/new-chat', {'new-chat'}),
  requests('/requests', {'requests'}),
  threads('/threads', {'unread-threads'}),
  saved('/saved-messages', {'saved-messages'}),
  scheduled('/scheduled', {'scheduled'}),
  broadcasts('/broadcasts', {'broadcast-lists', 'broadcast-list-editor'}),
  status('/status', {'status-viewer'}),
  call('/call', {'call'}),
  calendar('/calendar', {'calendar', 'device-calendar'}),
  todo('/todo', {'todo', 'todo-stats'}),
  companion('/ai-companion', {'companion-chat'}),
  messengers('/messengers', {
    'bridges',
    'bridge-login-flow',
    'bridge-browser-sign-in',
    'sign-in-way',
  }),
  discover('/discover', {'discover'}),
  settings('/settings', {
    'settings',
    'main-screen-settings',
    'labels',
    'stickers',
    'storage',
    'surfaces',
    'updates',
    'integrations',
    'mcp',
    'profile-picture',
  }),
  aiSettings('/settings/ai', {
    'ai-settings',
    'ai-features',
    'ai-advanced',
    'ai-privacy',
    'ai-prompt',
    'models',
    'endpoints',
    'companion',
    'companion-memory',
    'companion-server',
  }),
  notificationSettings('/settings/notifications', {
    'notifications',
    'reply-reminders',
  }),
  securitySettings('/settings/security', {
    'security',
    'app-lock-settings',
    'devices',
    'verification',
    'link-previews',
  }),
  backup('/settings/backup', {'backup'}),
  deviceSync('/settings/device-sync', {'device-sync'}),
  sennitWeb('/settings/sennit-web', {'sennit-web'}),
  pro('/settings/pro', {'pro'});

  const UsagePage(this.path, this.screens);

  final String path;
  final Set<String> screens;

  /// The kind [screen] is, as `usageScreenName` tells it; null for none.
  static UsagePage? of(String screen) {
    for (final page in values) {
      if (page.screens.contains(screen.replaceFirst('/', ''))) return page;
    }
    return null;
  }
}
