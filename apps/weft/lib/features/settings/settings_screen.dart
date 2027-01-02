import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_core/weft_core.dart' show SettingsEntry, SettingsSection;
import 'package:weft_design/weft_design.dart';

import 'package:weft_attachments/weft_attachments.dart' show MediaQuality;
import 'package:weft_store/weft_store.dart';

import 'package:weft_domain/weft_domain.dart' show ChatNetwork;

import '../../app/contacts_access.dart';
import '../../app/account_keys_setup.dart';
import '../../app/archive_settings.dart';
import 'look_screen.dart';
import '../../services/web/relay_connection.dart' show RelayStatus;
import '../../app/sennit_web_providers.dart';
import '../../app/notification_providers.dart';
import '../../app/mcp_service.dart';
import '../../app/lost_sign_in_providers.dart';
import '../../app/labels.dart';
import '../../app/advanced_settings.dart';
import '../../app/billing_providers.dart';
import '../../app/build_info.dart';
import '../../app/camera_photos.dart' show canKeepCameraPhotosProvider;
import '../../app/device_unlock_providers.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../contact/block_flow.dart';
import '../../app/praise.dart';
import '../../app/providers.dart';
import '../../app/shortcuts.dart' show composerHasSoftKeyboard;
import '../../app/reply_draft_providers.dart' show aiComposerButtonWanted;
import '../../app/session_providers.dart';
import '../../services/web/phone_connection.dart';
import '../../app/stores.dart';
import '../../app/update_providers.dart';
import '../../sennit_features.dart';
import '../bridges/bridges_screen.dart';
import '../../services/backup/backup_service.dart' show kSennitVersion;
import '../../services/account/account_deletion.dart';
import '../../services/analytics/browser_stats.dart';
import '../../services/analytics/usage_consent.dart';
import '../../services/audio/voice_earpiece.dart';
import '../../services/billing/entitlements.dart';
import '../../services/agenda/native_calendar.dart' show nativeCalendarPlatform;
import '../../services/contacts/device_contacts.dart';
import '../../services/review/review_prompt.dart' show ReviewStore;
import '../../services/status/status_feed.dart';
import '../../services/update/app_update.dart';
import '../lock/screen_shield.dart';
import '../broadcast/broadcast_lists_screen.dart';
import '../merge/merge_screen.dart';
import 'labels_screen.dart';
import '../schedule/scheduled_screen.dart';
import 'app_lock_screen.dart';
import 'ai_screen.dart';
import 'backup_screen.dart';
import 'delete_account_screen.dart';
import 'device_calendar_screen.dart';
import 'device_sync_screen.dart';
import 'integrations_screen.dart';
import 'debug_log_screen.dart';
import 'devices_screen.dart';
import 'link_previews_screen.dart';
import 'mcp_screen.dart';
import 'main_screen_settings_screen.dart' show designHasHomeBar;
import 'notifications_screen.dart';
import 'pro_screen.dart';
import 'profile_picture_screen.dart';
import 'security_screen.dart';
import 'blocked_people_screen.dart';
import 'sennit_web_screen.dart';
import 'settings_section.dart';
import 'settings_search.dart';
import 'shortcuts_sheet.dart';
import 'sms_screen.dart';
import 'storage_screen.dart';
import '../stickers/stickers_screen.dart';
import 'updates_screen.dart';

export 'main_screen_settings_screen.dart' show MainScreenSettingsScreen;

part 'settings_pages.dart';
part 'settings_rows.dart';

/// The one place every setting lives: a search field, eight entries, and the
/// switch that opens what few people need.
///
/// An entry's page holds its common settings in the open and the rest in a
/// folded part ([SettingsAdvanced]). Tools & connections is for people who
/// run their own servers: it is listed with the switch on, or as soon as
/// something in it is set up, running or failing.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  /// Desktops, and tablets: an iPad or Android tablet is often typed on with a
  /// keyboard case, and the composer's Return and ⌘/Ctrl+Return work there
  /// exactly as on a desktop. A phone is left out — its sheet would list keys
  /// almost nobody has.
  static bool _hasKeyboard(BuildContext context) =>
      switch (defaultTargetPlatform) {
        TargetPlatform.macOS ||
        TargetPlatform.windows ||
        TargetPlatform.linux => true,
        _ => MediaQuery.sizeOf(context).shortestSide >= 600,
      };

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();

  /// Flutter's About dialog, which carries the licence page with it.
  ///
  /// A test build adds its commit and build date under the version, so a bug
  /// report can name the exact build; see [BuildInfo.summary].
  static void _showAbout(BuildContext context) {
    final build = BuildInfo.current.summary;
    showAboutDialog(
      context: context,
      applicationName: 'Sennit',
      applicationVersion: kSennitVersion,
      children: [if (build != null) SelectableText(build)],
    );
  }
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _search = TextEditingController();
  String _query = '';

  /// Whether to say, this once, that the settings were rearranged.
  late bool _note;

  @override
  void initState() {
    super.initState();
    SettingsStore? settings;
    try {
      settings = ref.read(storesProvider).settings;
    } on Object {
      // No database yet: nobody to tell.
    }
    _note =
        !kRemoteClient &&
        (settings?.getBool(WeftSettings.advancedNote) ?? false);
    // Shown is told: it does not come back next time.
    if (_note) settings?.remove(WeftSettings.advancedNote);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final searching = _query.trim().isNotEmpty;
    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.settingsTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: EdgeInsets.only(
            bottom: WeftSpace.xxl + MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.sm,
                WeftSpace.lg,
                WeftSpace.sm,
              ),
              child: SettingsSearchField(
                controller: _search,
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            if (searching)
              ..._results()
            else if (kRemoteClient)
              ..._browserRows(context, ref)
            else ...[
              if (_note)
                _TidyNote(onClose: () => setState(() => _note = false)),
              ..._entries(),
              const SettingsGroupBreak(),
              const _ShowAdvancedToggle(),
            ],
          ],
        ),
      ),
    );
  }

  /// Opens a page and looks again when it closes: the MCP server says nothing
  /// by itself when it starts or stops.
  Future<void> _open(Widget screen) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));
    if (mounted) ref.invalidate(toolsInUseProvider);
  }

  List<Widget> _entries() {
    final l10n = context.l10n;
    final pro = ref.watch(proControllerProvider);
    final aiLocked = !pro.unlocks(ProFeature.aiReplies);
    final status = _SettingsStatus.of(context, ref);
    final advanced = ref.watch(showAdvancedProvider);
    Widget page(SettingsPage page, _EntryStatus status) => _EntryTile(
      key: ValueKey('settings-entry-${page.name}'),
      icon: page.icon,
      title: page.title(l10n),
      status: status,
      onTap: () => _open(page.screen),
    );
    return [
      const SettingsGroupBreak(),
      page(SettingsPage.account, status.account),
      const SettingsGroupBreak(),
      page(SettingsPage.messengers, status.messengers),
      page(SettingsPage.notifications, status.notifications),
      page(SettingsPage.look, (text: l10n.settingsLookSummary, bad: false)),
      const SettingsGroupBreak(),
      page(SettingsPage.chats, (text: l10n.settingsChatsSummary, bad: false)),
      page(SettingsPage.privacy, status.privacy),
      // Leads to the Pro screen until it is unlocked, rather than into
      // settings that would do nothing.
      _EntryTile(
        key: const ValueKey('settings-entry-ai'),
        icon: SettingsPage.ai.icon,
        title: SettingsPage.ai.title(l10n),
        status: status.ai,
        trailing: aiLocked ? const ProBadge() : null,
        onTap: aiLocked
            ? () => pushProScreen(context)
            : () => _open(SettingsPage.ai.screen),
      ),
      const SettingsGroupBreak(),
      if (advanced || ref.watch(toolsInUseProvider)) ...[
        _EntryTile(
          key: const ValueKey('settings-entry-tools'),
          icon: SettingsPage.tools.icon,
          title: SettingsPage.tools.title(l10n),
          status: status.tools,
          trailing: const _Badge(),
          onTap: () => _open(SettingsPage.tools.screen),
        ),
        const SettingsGroupBreak(),
      ],
      // Discover.
      for (final entry in _startEntries(ref))
        _EntryTile(
          key: ValueKey('settings-entry-${entry.id}'),
          icon: entry.icon,
          title: entry.title(context),
          subtitle: entry.summary?.call(context),
          onTap: () => _open(entry.page(context)),
        ),
      page(SettingsPage.help, status.help),
    ];
  }

  List<Widget> _results() {
    final l10n = context.l10n;
    final hits = searchSettings(allSettings(context, ref), _query);
    if (hits.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: Text(
            l10n.settingsSearchNoResults,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ),
      ];
    }
    final changed = watchChangedAdvancedSettings(ref);
    return [
      for (final hit in hits)
        SettingsSearchResult(
          entry: hit,
          changed: changed.contains(hit.setting),
        ),
    ];
  }
}

/// What an entry on the start page says under its title, and whether that is
/// something that needs the user.
typedef _EntryStatus = ({String text, bool bad});

/// How things stand on the pages behind the start page. What is broken is
/// said here, before anybody has to open a page to find it.
class _SettingsStatus {
  const _SettingsStatus({
    required this.account,
    required this.messengers,
    required this.notifications,
    required this.privacy,
    required this.ai,
    required this.tools,
    required this.help,
  });

  factory _SettingsStatus.of(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    _EntryStatus fine(String text) => (text: text, bad: false);
    _EntryStatus bad(String text) => (text: text, bad: true);

    final sync = watchDeviceSyncReport(context, ref);
    final messengers = _messengerStates(ref);
    final lost = [
      for (final m in messengers)
        if (m.signedOut) m.network.label,
    ];
    final connected = messengers.length - lost.length;
    final policy = ref.watch(notificationPolicyProvider);
    final quiet = policy.quietHours;
    final newVersion = _newVersion(ref.watch(updateControllerProvider));

    return _SettingsStatus(
      account: sync != null && sync.failing
          ? bad(sync.text)
          // Said calmly: the key comes by itself.
          : ref.watch(unlockWaitingProvider)
          ? fine(l10n.unlockWaitingTitle)
          : fine(l10n.settingsAccountSummary),
      messengers: lost.isNotEmpty
          ? bad(l10n.settingsMessengersSignedOut(lost.join(l10n.listSeparator)))
          : fine(
              connected == 0
                  ? l10n.settingsBridgesSubtitle
                  : l10n.settingsMessengersConnected(connected),
            ),
      notifications: ref.watch(notificationsAllowedProvider).value == false
          ? bad(l10n.notificationsBlockedTitle)
          : fine(
              !policy.enabled
                  ? l10n.notificationsModeOff
                  : quiet == null
                  ? l10n.notificationsModeOn
                  : l10n.settingsNotificationsOnQuiet(
                      TimeOfDay(
                        hour: quiet.startMinute ~/ 60,
                        minute: quiet.startMinute % 60,
                      ).format(context),
                    ),
            ),
      privacy: ref.watch(keptRecoveryKeyProvider).value == null
          ? fine(l10n.settingsPrivacySummary)
          : bad(l10n.settingsEncryptionKeyUnsaved),
      ai: fine(aiSettingsSummary(context, ref) ?? l10n.settingsAiSubtitle),
      tools: _toolsStatus(context, ref),
      help: newVersion == null
          ? fine(l10n.settingsHelpSummary)
          : fine(l10n.updateAvailableTitle(newVersion)),
    );
  }

  final _EntryStatus account;
  final _EntryStatus messengers;
  final _EntryStatus notifications;
  final _EntryStatus privacy;
  final _EntryStatus ai;
  final _EntryStatus tools;
  final _EntryStatus help;
}

/// One of the entries: a tinted icon, the page's name and how it stands.
class _EntryTile extends StatelessWidget {
  const _EntryTile({
    super.key,
    required this.icon,
    required this.title,
    this.status,
    this.subtitle,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final _EntryStatus? status;

  /// What stands there instead of a [status].
  final Widget? subtitle;
  final VoidCallback onTap;

  /// A badge before the chevron.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    // Beside large text the badge would leave no room for a whole word.
    final badge = trailing;
    final below = MediaQuery.textScalerOf(context).scale(10) > 14;
    final text = switch (status) {
      null => subtitle,
      (:final text, :final bad) => Text(
        text,
        style: bad ? TextStyle(color: context.colors.error) : null,
      ),
    };
    return ListTile(
      leading: ExcludeSemantics(
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: context.colors.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: context.colors.primary, size: 22),
        ),
      ),
      title: Text(title),
      subtitle: badge == null || !below
          ? text
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ?text,
                const SizedBox(height: WeftSpace.xs),
                badge,
              ],
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (badge != null && !below) ...[
            badge,
            const SizedBox(width: WeftSpace.xs),
          ],
          const Icon(Icons.chevron_right_rounded),
        ],
      ),
      onTap: onTap,
    );
  }
}

/// Says that Tools & connections is one of the advanced things.
class _Badge extends StatelessWidget {
  const _Badge();

  @override
  Widget build(BuildContext context) =>
      SettingsBadge(context.l10n.settingsAdvancedTitle);
}

class _ShowAdvancedToggle extends ConsumerWidget {
  const _ShowAdvancedToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(showAdvancedProvider);
    return SwitchListTile(
      key: const ValueKey('settings-show-advanced'),
      title: Text(context.l10n.settingsShowAdvancedTitle),
      subtitle: Text(
        on
            ? context.l10n.settingsShowAdvancedOn
            : context.l10n.settingsShowAdvancedOff,
      ),
      value: on,
      onChanged: (value) => writeShowAdvanced(ref, on: value),
    );
  }
}

/// Told once to whoever knew the settings before they were rearranged and
/// starts with the simple view.
class _TidyNote extends StatelessWidget {
  const _TidyNote({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: WeftSpace.md,
      vertical: WeftSpace.xs,
    ),
    child: Material(
      key: const ValueKey('settings-tidy-note'),
      color: context.colors.secondaryContainer,
      borderRadius: context.design.section.radius,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.lg,
          WeftSpace.sm,
          WeftSpace.xs,
          WeftSpace.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: WeftSpace.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.settingsTidyTitle,
                      style: context.text.titleSmall?.copyWith(
                        color: context.colors.onSecondaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: WeftSpace.xs),
                    Text(
                      context.l10n.settingsTidyBody,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSecondaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: context.l10n.commonClose,
              color: context.colors.onSecondaryContainer,
              icon: const Icon(Icons.close_rounded, size: 20),
              onPressed: onClose,
            ),
          ],
        ),
      ),
    ),
  );
}
