part of 'settings_screen.dart';

/// The entries of the settings start page, in order.
enum SettingsPage {
  account(Icons.person_rounded),
  messengers(Icons.forum_rounded),
  notifications(Icons.notifications_rounded),
  look(Icons.palette_rounded),
  chats(Icons.chat_bubble_rounded),
  privacy(Icons.lock_rounded),
  ai(Icons.auto_awesome_rounded),
  tools(Icons.extension_rounded),
  help(Icons.help_rounded);

  const SettingsPage(this.icon);

  final IconData icon;

  String title(AppL10n l10n) => switch (this) {
    SettingsPage.account => l10n.settingsSectionAccount,
    SettingsPage.messengers => l10n.settingsBridgesTitle,
    SettingsPage.notifications => l10n.settingsNotificationsTitle,
    SettingsPage.look => l10n.settingsLookTitle,
    SettingsPage.chats => l10n.settingsSectionChats,
    SettingsPage.privacy => l10n.settingsSectionPrivacyAndSecurity,
    SettingsPage.ai => l10n.settingsAiTitle,
    SettingsPage.tools => l10n.settingsToolsTitle,
    SettingsPage.help => l10n.settingsHelpTitle,
  };

  /// What is on it, in a few words.
  String summary(AppL10n l10n) => switch (this) {
    SettingsPage.account => l10n.settingsAccountSummary,
    SettingsPage.messengers => l10n.settingsBridgesSubtitle,
    SettingsPage.notifications => l10n.settingsNotificationsSubtitle,
    SettingsPage.look => l10n.settingsLookSummary,
    SettingsPage.chats => l10n.settingsChatsSummary,
    SettingsPage.privacy => l10n.settingsPrivacySummary,
    SettingsPage.ai => l10n.settingsAiSubtitle,
    SettingsPage.tools => l10n.settingsToolsSummary,
    SettingsPage.help => l10n.settingsHelpSummary,
  };

  Widget get screen => switch (this) {
    SettingsPage.notifications => const NotificationsScreen(),
    SettingsPage.look => const LookScreen(),
    SettingsPage.ai => const AiSettingsScreen(),
    _ => SettingsPageScreen(page: this),
  };
}

/// What a page made of plain rows shows: its groups, and what is folded away.
///
/// Rows are [SettingsSearchEntry]s rather than bare widgets, so search reads
/// the same list the page draws: a row added here is found without a second
/// list to remember.
typedef _PageRows = ({
  List<List<SettingsSearchEntry>> groups,
  ({AdvancedArea area, String summary, List<SettingsSearchEntry> rows})?
  advanced,
});

/// Account, Messengers, Chats, Privacy & security, Tools & connections and
/// Help & about. The other entries have a screen of their own.
class SettingsPageScreen extends ConsumerWidget {
  const SettingsPageScreen({super.key, required this.page});

  final SettingsPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = _rowsOf(page, context, ref);
    final advanced = rows.advanced;
    return Scaffold(
      appBar: WeftAppBar(title: Text(page.title(context.l10n))),
      body: WeftReadingPane(
        child: SettingsList(
          padding: EdgeInsets.only(
            bottom: WeftSpace.xxl + MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            for (final group in rows.groups)
              if (group.isNotEmpty) ...[
                const SettingsGroupBreak(),
                for (final row in group) row.child!,
              ],
            if (advanced != null && advanced.rows.isNotEmpty)
              SettingsAdvanced(
                area: advanced.area,
                summary: advanced.summary,
                children: [for (final row in advanced.rows) row.child!],
              ),
          ],
        ),
      ),
    );
  }
}

/// Every setting there is, for search: folded or not, whatever the switch for
/// advanced settings says.
List<SettingsSearchEntry> allSettings(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  if (kRemoteClient) return _browserEntries(context, ref);
  final pro = ref.watch(proControllerProvider);
  void push(BuildContext context, Widget screen) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => screen));

  final entries = <SettingsSearchEntry>[];
  for (final page in SettingsPage.values) {
    final title = page.title(l10n);
    // The page itself, under its own name and the names it had.
    entries.add(
      SettingsSearchEntry(
        title: title,
        subtitle: page.summary(l10n),
        icon: page.icon,
        keywords: _oldNames(l10n, page),
        open: (context) =>
            page == SettingsPage.ai && !pro.unlocks(ProFeature.aiReplies)
            ? pushProScreen(context)
            : push(context, page.screen),
      ),
    );
    if (page.screen is! SettingsPageScreen) continue;
    final rows = _rowsOf(page, context, ref);
    SettingsSearchEntry found(
      SettingsSearchEntry row, {
      bool advanced = false,
    }) => row.under(
      [title, if (advanced) l10n.settingsAdvancedTitle],
      icon: page.icon,
      // A switch is shown where it lives; a door is gone through.
      open: (context) => push(
        context,
        SettingsTarget(
          titles: [row.title],
          advanced: advanced,
          child: page.screen,
        ),
      ),
    );
    for (final group in rows.groups) {
      entries.addAll(group.map(found));
    }
    for (final row in rows.advanced?.rows ?? const <SettingsSearchEntry>[]) {
      entries.add(found(row, advanced: true));
    }
  }

  // What features add to the start page: Discover.
  for (final entry in _startEntries(ref)) {
    entries.add(
      SettingsSearchEntry(
        title: entry.title(context),
        icon: entry.icon,
        open: (context) => push(context, entry.page(context)),
      ),
    );
  }

  final android = defaultTargetPlatform == TargetPlatform.android;
  return [
    ...entries,
    ...nestedSettingsEntries(
      l10n,
      android: android,
      showSms: !kDemoMode && smsPlatformAvailable(defaultTargetPlatform),
      showSennitWeb: !kDemoMode && !kIsWeb,
      showSennitAi: ref.watch(sennitAiEnabledProvider),
      showRaiseToListen:
          ref.watch(raiseToListenSupportedProvider).value ?? false,
      showKeepPhotos: ref.watch(canKeepCameraPhotosProvider).value ?? false,
      homeBar: designHasHomeBar(ref),
      push: push,
      locked: (feature) => !pro.unlocks(feature),
      openPro: pushProScreen,
      context: context,
      features: ref
          .read(featureRegistryProvider)
          .settingsEntries(featureContext(ref.read)),
    ),
    // Not settings, and in the ⋮ menu and "New chat" rather than here; who
    // looks for them where they used to be still gets there.
    SettingsSearchEntry(
      title: l10n.broadcastListsTitle,
      subtitle: l10n.broadcastListsSubtitle,
      icon: Icons.campaign_outlined,
      open: (context) => push(context, const BroadcastListsScreen()),
    ),
    SettingsSearchEntry(
      title: l10n.settingsScheduledTitle,
      subtitle: l10n.settingsScheduledSubtitle,
      icon: Icons.schedule_send_outlined,
      open: (context) => push(context, const ScheduledScreen()),
    ),
  ];
}

/// The features with an entry of their own on the start page.
List<SettingsEntry> _startEntries(WidgetRef ref) => ref
    .read(featureRegistryProvider)
    .settingsEntries(featureContext(ref.read), section: SettingsSection.start)
    .toList();

/// What a page or its contents were called before, so that what somebody
/// remembers or read in an old guide still leads there. The English words are
/// ones the app no longer shows in any language.
List<String> _oldNames(AppL10n l10n, SettingsPage page) => switch (page) {
  SettingsPage.messengers => const ['bridges', 'networks'],
  SettingsPage.look => [
    l10n.settingsAppearanceTitle,
    l10n.settingsSectionLookAndFeel,
  ],
  SettingsPage.ai => [
    l10n.settingsSectionSearchAndIntelligence,
    l10n.settingsEndpointsTitle,
    'endpoints',
  ],
  SettingsPage.tools => [l10n.settingsSectionConnections],
  SettingsPage.help => [l10n.settingsSectionAbout],
  _ => const [],
};

_PageRows _rowsOf(SettingsPage page, BuildContext context, WidgetRef ref) =>
    switch (page) {
      SettingsPage.account => _accountRows(context, ref),
      SettingsPage.messengers => _messengerRows(context, ref),
      SettingsPage.chats => _chatRows(context, ref),
      SettingsPage.privacy => _privacyRows(context, ref),
      SettingsPage.tools => _toolRows(context, ref),
      SettingsPage.help => _helpRows(context, ref),
      _ => (groups: const [], advanced: null),
    };

/// A row that opens a screen. One for a paid feature leads to the Pro screen
/// until it is unlocked, rather than into a screen whose settings would do
/// nothing.
SettingsSearchEntry _door(
  BuildContext context, {
  required IconData icon,
  required String title,
  required String subtitle,
  required void Function(BuildContext context) open,
  _EntryStatus? status,
  bool locked = false,
  bool danger = false,
  List<String> keywords = const [],
}) {
  final go = locked ? pushProScreen : open;
  final color = danger ? context.colors.error : null;
  return SettingsSearchEntry(
    title: title,
    subtitle: subtitle,
    keywords: keywords,
    open: go,
    child: ListTile(
      leading: Icon(icon, color: color),
      title: Text(title, style: danger ? TextStyle(color: color) : null),
      subtitle: Text(
        status?.text ?? subtitle,
        style: status?.bad ?? false
            ? TextStyle(color: context.colors.error)
            : null,
      ),
      trailing: locked
          ? const ProBadge()
          : const Icon(Icons.chevron_right_rounded),
      onTap: () => go(context),
    ),
  );
}

void Function(BuildContext) _to(Widget screen) =>
    (context) => unawaited(
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => screen)),
    );

/// A row with state of its own, found by its fixed title and description.
SettingsSearchEntry _switch(
  Widget child,
  String title, [
  String? subtitle,
  AdvancedSetting? setting,
  String? more,
]) => SettingsSearchEntry(
  title: title,
  subtitle: subtitle,
  more: more,
  setting: setting,
  child: child,
);

_PageRows _accountRows(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  final pro = ref.watch(proControllerProvider);
  final userId = ref.watch(ownUserIdProvider);
  final sync = watchDeviceSyncReport(context, ref);
  final keyComing = ref.watch(unlockWaitingProvider);
  return (
    groups: [
      [
        if (userId != null && !kDemoMode)
          _door(
            context,
            icon: Icons.account_circle_outlined,
            title: l10n.profilePictureTitle,
            subtitle: l10n.profilePictureSettingsSubtitle,
            open: _to(const ProfilePictureScreen()),
          ),
        if (pro.charges)
          _door(
            context,
            icon: Icons.workspace_premium_outlined,
            title: l10n.proTitle,
            subtitle: pro.owned() || pro.subscribed()
                ? l10n.proSettingsSubtitleOwned
                : l10n.proSettingsSubtitle,
            open: pushProScreen,
          ),
      ],
      [
        _door(
          context,
          icon: Icons.devices_rounded,
          title: l10n.settingsDevicesTitle,
          subtitle: l10n.settingsDevicesSubtitle,
          open: _to(const DevicesScreen()),
        ),
        if (!kDemoMode)
          _door(
            context,
            icon: Icons.sync_rounded,
            title: l10n.settingsDeviceSyncTitle,
            subtitle: l10n.settingsDeviceSyncSubtitle,
            status: sync != null && (sync.failing || keyComing)
                ? (text: sync.text, bad: sync.failing)
                : null,
            open: _to(const DeviceSyncScreen()),
          ),
        // Here for everybody; its settings are also one of the tools.
        if (!kDemoMode && !kIsWeb) _sennitWebRow(context, ref),
      ],
      [
        if (userId != null)
          _door(
            context,
            icon: Icons.person_remove_outlined,
            title: l10n.settingsDeleteAccountTitle,
            subtitle: l10n.settingsDeleteAccountSubtitle(
              serverOfUserId(userId),
            ),
            danger: true,
            open: _to(const DeleteAccountScreen()),
          ),
      ],
    ],
    advanced: null,
  );
}

/// The messengers somebody is signed in on, and which of them lost it.
List<({ChatNetwork network, bool signedOut})> _messengerStates(WidgetRef ref) {
  var available = const <ChatNetwork>[];
  try {
    available = ref.watch(chatRepositoryProvider).availableNetworks;
  } on Object {
    // No session yet.
  }
  ref.watch(signInNoteProvider);
  final lost = {
    for (final loss in ref.watch(lostSignInsProvider)?.all ?? const [])
      if (loss.confirmed) loss.network,
  };
  final networks = {
    ...available,
    ...ref.watch(connectedNetworksProvider),
    ...lost,
  }..removeAll(const {ChatNetwork.matrix, ChatNetwork.unknown});
  return [
    for (final network
        in networks.toList()..sort((a, b) => a.index.compareTo(b.index)))
      (network: network, signedOut: lost.contains(network)),
  ];
}

_PageRows _messengerRows(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  return (
    groups: [
      [
        for (final (:network, :signedOut) in _messengerStates(ref))
          SettingsSearchEntry(
            title: network.label,
            open: _to(const BridgesScreen()),
            child: ListTile(
              key: ValueKey('settings-messenger-${network.id}'),
              leading: NetworkGlyph(
                network: network,
                size: 28,
                semanticsLabel: '',
              ),
              title: Text(network.label),
              subtitle: Text(
                signedOut
                    ? l10n.settingsMessengerStateSignedOut
                    : l10n.settingsMessengerStateConnected,
                style: signedOut
                    ? TextStyle(color: context.colors.error)
                    : null,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _to(const BridgesScreen())(context),
            ),
          ),
      ],
      [
        _door(
          context,
          icon: Icons.hub_outlined,
          title: l10n.settingsMessengersManageTitle,
          subtitle: l10n.settingsBridgesSubtitle,
          keywords: const ['bridges'],
          open: _to(const BridgesScreen()),
        ),
        if (!kDemoMode && smsPlatformAvailable(defaultTargetPlatform))
          _door(
            context,
            icon: Icons.sms_outlined,
            title: l10n.settingsSmsTitle,
            subtitle: l10n.settingsSmsSubtitle,
            open: _to(const SmsScreen()),
          ),
      ],
    ],
    advanced: (
      area: AdvancedArea.messengers,
      summary: l10n.settingsAdvancedMessengersSummary,
      rows: [
        _switch(
          const _HiddenNetworksSection(),
          l10n.settingsHiddenNetworksTitle,
          l10n.settingsHiddenNetworksNone,
          AdvancedSetting.hiddenNetworks,
        ),
      ],
    ),
  );
}

_PageRows _chatRows(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  ref.watch(chatLabelsProvider);
  final labels = _door(
    context,
    icon: Icons.label_outline_rounded,
    title: l10n.labelsTitle,
    subtitle: l10n.labelsSettingsSubtitle,
    open: _to(const LabelsScreen()),
  );
  final hasLabels = ref.read(chatLabelsProvider.notifier).all.isNotEmpty;
  // A phone has two Returns: the on-screen keyboard's, which gets its own
  // plain switch, and a hardware keyboard's, which keeps the desktop rules
  // and says so.
  final hardwareReturn = _switch(
    const _SendOnEnterToggle(),
    composerHasSoftKeyboard
        ? l10n.settingsSendOnEnterHardwareTitle
        : l10n.settingsSendOnEnterTitle,
    l10n.settingsSendOnEnterSubtitleOff,
    AdvancedSetting.sendOnEnter,
  );
  return (
    groups: [
      [
        _switch(const _MediaQualityTile(), l10n.settingsMediaQualityTitle),
        if (!composerHasSoftKeyboard) hardwareReturn,
        _switch(
          const _AiComposerButtonToggle(),
          l10n.aiComposerButtonTitle,
          l10n.aiComposerButtonSubtitle,
        ),
        _door(
          context,
          icon: Icons.sd_storage_outlined,
          title: l10n.settingsStorageTitle,
          subtitle: l10n.settingsStorageSubtitle,
          open: _to(const StorageScreen()),
        ),
      ],
      [
        _switch(
          const _StatusRingsToggle(),
          l10n.settingsStatusesTitle,
          l10n.settingsStatusesSubtitleRings,
        ),
        _door(
          context,
          icon: Icons.call_merge_rounded,
          title: l10n.settingsMergedChatsTitle,
          subtitle: l10n.settingsMergedChatsSubtitle,
          open: _to(const MergeScreen()),
        ),
        _switch(
          const _KeepArchivedToggle(),
          l10n.settingsKeepArchivedTitle,
          l10n.settingsKeepArchivedSubtitle,
        ),
        if (hasLabels) labels,
      ],
      [
        // Phones only: desktop and the web have no calendar store, and
        // keep to shared calendars and .ics files (calendar.md).
        if (nativeCalendarPlatform)
          _door(
            context,
            icon: Icons.event_outlined,
            title: l10n.deviceCalendarTitle,
            subtitle: l10n.deviceCalendarSubtitle,
            open: _to(const DeviceCalendarScreen()),
          ),
        _switch(
          const _AgendaToggle(),
          l10n.settingsAgendaTitle,
          l10n.settingsAgendaSubtitle,
        ),
      ],
    ],
    advanced: (
      area: AdvancedArea.chats,
      summary: l10n.settingsAdvancedChatsSummary,
      rows: [
        if (composerHasSoftKeyboard) ...[
          _switch(
            const _SendWithReturnToggle(),
            l10n.settingsSendWithReturnTitle,
            l10n.settingsSendWithReturnSubtitleOff,
            AdvancedSetting.sendWithReturn,
          ),
          hardwareReturn,
        ],
        _door(
          context,
          icon: Icons.sticky_note_2_outlined,
          title: l10n.settingsStickersTitle,
          subtitle: l10n.settingsStickersSubtitle,
          open: _to(const StickersScreen()),
        ),
        if (!hasLabels) labels,
      ],
    ),
  );
}

_PageRows _privacyRows(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  final keyUnsaved = ref.watch(keptRecoveryKeyProvider).value != null;
  return (
    groups: [
      [
        if (!kDemoMode)
          _door(
            context,
            icon: Icons.pin_outlined,
            title: l10n.settingsAppLockTitle,
            subtitle: l10n.settingsAppLockSubtitle,
            open: _to(const AppLockSettingsScreen()),
          ),
        if (screenShieldSupported)
          _switch(
            const _ScreenShieldToggle(),
            l10n.settingsScreenShieldTitle,
            _screenShieldSubtitle(l10n),
            null,
            _screenShieldMore(l10n),
          ),
        // System AI reads notifications as well as the screen; the switch
        // for that lives with the other notification settings.
        if (screenShieldSupported)
          _door(
            context,
            icon: Icons.notifications_paused_outlined,
            title: l10n.settingsScreenShieldNotificationsTitle,
            subtitle: l10n.settingsScreenShieldNotificationsSubtitle,
            open: _to(const NotificationsScreen()),
          ),
        _door(
          context,
          icon: Icons.key_rounded,
          title: l10n.settingsRecoveryKeyTitle,
          subtitle: l10n.settingsRecoveryKeySubtitle,
          status: keyUnsaved
              ? (text: l10n.settingsEncryptionKeyUnsaved, bad: true)
              : null,
          keywords: [
            l10n.settingsEncryptionTitle,
            l10n.settingsEncryptionSubtitle,
          ],
          open: _to(const SecurityScreen()),
        ),
        _door(
          context,
          icon: Icons.archive_outlined,
          title: l10n.settingsBackupTitle,
          subtitle: l10n.settingsBackupSubtitle,
          open: _to(const BackupScreen()),
        ),
      ],
      [
        _switch(
          const _ReadReceiptsToggle(),
          l10n.settingsReadReceiptsTitle,
          l10n.settingsReadReceiptsSubtitle,
          null,
          l10n.settingsReadReceiptsMore,
        ),
        if (!kNoMatrix)
          _switch(
            const _SharePresenceToggle(),
            l10n.settingsSharePresenceTitle,
            l10n.settingsSharePresenceSubtitle,
          ),
        _switch(
          const _ContactNamesToggle(),
          l10n.settingsContactNamesTitle,
          l10n.settingsContactNamesSubtitle,
        ),
        _door(
          context,
          icon: Icons.link_rounded,
          title: l10n.settingsLinkPreviewsTitle,
          subtitle: l10n.settingsLinkPreviewsSubtitle,
          open: _to(const LinkPreviewsScreen()),
        ),
        if (ref.watch(personBlockerProvider) != null)
          _door(
            context,
            icon: Icons.block_rounded,
            title: l10n.blockedPeopleTitle,
            subtitle: l10n.blockedPeopleSubtitle,
            open: _to(const BlockedPeopleScreen()),
          ),
      ],
      [
        if (!kDemoMode)
          _switch(
            const _UsageStatsToggle(),
            l10n.settingsUsageStatsTitle,
            l10n.usageStatsConsentBody,
          ),
      ],
    ],
    advanced: null,
  );
}

/// How Sennit Web is doing, or null while it is off.
_EntryStatus? _sennitWebStatus(AppL10n l10n, SennitWebServing web) {
  if (web.failed) {
    return (text: l10n.sennitWebServeFailed(kSennitWebPort), bad: true);
  }
  if (web.twoPlaces) {
    return (text: l10n.sennitWebTwoPlacesStatus, bad: true);
  }
  return switch (web.relay) {
    RelayStatus.refused => (text: l10n.sennitWebRelayRefused, bad: true),
    RelayStatus.unreachable => (
      text: l10n.sennitWebRelayUnreachable,
      bad: true,
    ),
    RelayStatus.connecting ||
    RelayStatus.connected => (text: l10n.sennitWebServingBanner, bad: false),
    RelayStatus.off =>
      web.running ? (text: l10n.sennitWebServingBanner, bad: false) : null,
  };
}

SettingsSearchEntry _sennitWebRow(BuildContext context, WidgetRef ref) => _door(
  context,
  icon: Icons.language_rounded,
  title: context.l10n.settingsSennitWebTitle,
  subtitle: context.l10n.settingsSennitWebSubtitle,
  status: _sennitWebStatus(context.l10n, ref.watch(sennitWebServerProvider)),
  open: _to(const SennitWebScreen()),
);

_EntryStatus? _integrationsStatus(AppL10n l10n, WidgetRef ref) {
  ref.watch(settingsRevisionProvider);
  try {
    if (ref.watch(storesProvider).calendarLinksLost) {
      return (text: l10n.integrationsCalendarLinksLost, bad: true);
    }
  } on Object {
    // No database yet.
  }
  return null;
}

/// Under Tools & connections on the start page: what is broken, else what
/// runs, else what is in there.
_EntryStatus _toolsStatus(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  final states = [
    ?_sennitWebStatus(l10n, ref.watch(sennitWebServerProvider)),
    ?_integrationsStatus(l10n, ref),
  ];
  for (final state in states) {
    if (state.bad) return state;
  }
  return states.firstOrNull ?? (text: l10n.settingsToolsSummary, bad: false);
}

_PageRows _toolRows(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  final pro = ref.watch(proControllerProvider);
  // Looked at again when a page opened from here closes.
  ref.watch(toolsInUseProvider);
  final port = ref.watch(mcpServiceProvider).boundPort;
  return (
    groups: [
      [
        // The browser build is the client; it does not serve itself.
        if (!kDemoMode && !kIsWeb) _sennitWebRow(context, ref),
        _door(
          context,
          icon: Icons.home_outlined,
          title: l10n.settingsIntegrationsTitle,
          subtitle: l10n.settingsIntegrationsSubtitle,
          status: _integrationsStatus(l10n, ref),
          locked: !pro.unlocks(ProFeature.integrations),
          open: _to(const IntegrationsScreen()),
        ),
        _door(
          context,
          icon: Icons.terminal_rounded,
          title: l10n.settingsMcpTitle,
          subtitle: l10n.settingsMcpSubtitle,
          status: port == null
              ? null
              : (text: l10n.mcpListeningOn(port), bad: false),
          locked: !pro.unlocks(ProFeature.mcpServer),
          open: (context) => unawaited(
            Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: (_) => const McpScreen()))
            // The server says nothing by itself when it starts or stops.
            .then((_) {
              if (context.mounted) ref.invalidate(toolsInUseProvider);
            }),
          ),
        ),
      ],
    ],
    advanced: null,
  );
}

/// The new version, when one was found: the row says so, as a banner.
String? _newVersion(UpdateState update) => switch (update) {
  UpdateAvailable(:final release) ||
  UpdateDownloading(:final release) ||
  UpdateReady(:final release) => '${release.version}',
  UpdateInAppStore(:final version) => '$version',
  _ => null,
};

SettingsSearchEntry _aboutRow(BuildContext context) => _door(
  context,
  icon: Icons.info_outline_rounded,
  title: context.l10n.settingsAboutTitle,
  subtitle: context.l10n.settingsAboutSubtitle,
  open: SettingsScreen._showAbout,
);

/// A star for a copy from GitHub, a rating for one out of a store.
SettingsSearchEntry _praiseRow(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  final star = ref.watch(praiseStoreProvider) == ReviewStore.none;
  return _door(
    context,
    icon: Icons.star_outline_rounded,
    title: star ? l10n.settingsStarTitle : l10n.settingsRateTitle,
    subtitle: star ? l10n.settingsStarSubtitle : l10n.settingsRateSubtitle,
    open: (context) => unawaited(openPraisePage(context, ref)),
  );
}

SettingsSearchEntry _shortcutsRow(BuildContext context) => _door(
  context,
  icon: Icons.keyboard_outlined,
  title: context.l10n.settingsShortcutsTitle,
  subtitle: context.l10n.settingsShortcutsSubtitle,
  open: showShortcutsSheet,
);

_PageRows _helpRows(BuildContext context, WidgetRef ref) {
  final l10n = context.l10n;
  final update = ref.watch(updateControllerProvider);
  final installSource = ref.watch(installSourceProvider).value;
  final newVersion = _newVersion(update);
  return (
    groups: [
      [
        if (SettingsScreen._hasKeyboard(context)) _shortcutsRow(context),
        _door(
          context,
          icon: Icons.notifications_active_outlined,
          title: l10n.settingsCheckNotificationsTitle,
          subtitle: l10n.settingsCheckNotificationsSubtitle,
          open: _to(
            SettingsTarget(
              titles: [l10n.notificationsTestTitle],
              advanced: true,
              child: const NotificationsScreen(),
            ),
          ),
        ),
        // The browser has no log of its own to send.
        if (!kIsWeb)
          _door(
            context,
            icon: Icons.bug_report_outlined,
            title: l10n.settingsReportTitle,
            subtitle: l10n.settingsReportSubtitle,
            keywords: [l10n.debugLogTitle, l10n.debugLogSubtitle],
            open: _to(const DebugLogScreen()),
          ),
      ],
      [
        if ((installSource != null && !installSource.storeManaged) ||
            update is UpdateInAppStore)
          SettingsSearchEntry(
            title: l10n.settingsUpdatesTitle,
            subtitle: l10n.settingsUpdatesSubtitle,
            open: _to(const UpdatesScreen()),
            child: ListTile(
              leading: Icon(
                newVersion == null
                    ? Icons.system_update_alt_rounded
                    : Icons.new_releases_rounded,
                color: newVersion == null ? null : context.colors.primary,
              ),
              title: Text(l10n.settingsUpdatesTitle),
              subtitle: Text(
                newVersion == null
                    ? l10n.settingsUpdatesSubtitle
                    : l10n.updateAvailableTitle(newVersion),
                style: newVersion == null
                    ? null
                    : TextStyle(
                        color: context.colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _to(const UpdatesScreen())(context),
            ),
          ),
        _praiseRow(context, ref),
        _aboutRow(context),
      ],
    ],
    advanced: null,
  );
}

/// Sennit Web shows what belongs to the browser; everything else is the
/// phone's, and set there.
List<Widget> _browserRows(BuildContext context, WidgetRef ref) => [
  for (final group in _browserGroups(context, ref)) ...[
    SettingsGroupTitle(group.title),
    for (final row in group.rows) row.child!,
  ],
];

List<SettingsSearchEntry> _browserEntries(
  BuildContext context,
  WidgetRef ref,
) => [
  for (final group in _browserGroups(context, ref))
    for (final row in group.rows) row.under([group.title]),
];

/// Whether this browser is counted at all: only with a yes from before the
/// question was asked as it is today.
bool _browserStatsCounted(WidgetRef ref) =>
    UsageConsent.of(ref.read(storesProvider).settings) == UsageConsent.earlier;

List<({String title, List<SettingsSearchEntry> rows})> _browserGroups(
  BuildContext context,
  WidgetRef ref,
) {
  final l10n = context.l10n;
  return [
    (
      title: l10n.settingsSectionChats,
      rows: [
        _door(
          context,
          icon: Icons.call_merge_rounded,
          title: l10n.settingsMergedChatsTitle,
          subtitle: l10n.settingsMergedChatsSubtitle,
          open: _to(const MergeScreen()),
        ),
        _door(
          context,
          icon: Icons.label_outline_rounded,
          title: l10n.labelsTitle,
          subtitle: l10n.labelsSettingsSubtitle,
          open: _to(const LabelsScreen()),
        ),
        _door(
          context,
          icon: Icons.campaign_outlined,
          title: l10n.broadcastListsTitle,
          subtitle: l10n.broadcastListsSubtitle,
          open: _to(const BroadcastListsScreen()),
        ),
        _switch(
          const _KeepArchivedToggle(),
          l10n.settingsKeepArchivedTitle,
          l10n.settingsKeepArchivedSubtitle,
        ),
      ],
    ),
    (
      title: l10n.settingsSectionThisBrowser,
      rows: [
        _door(
          context,
          icon: Icons.palette_outlined,
          title: l10n.settingsLookTitle,
          subtitle: l10n.settingsLookSummary,
          keywords: [l10n.settingsAppearanceTitle],
          open: _to(const LookScreen()),
        ),
        if (SettingsScreen._hasKeyboard(context)) _shortcutsRow(context),
        _switch(
          const _SendOnEnterToggle(),
          l10n.settingsSendOnEnterTitle,
          l10n.settingsSendOnEnterSubtitleOff,
        ),
        // With an answer of today a browser is not counted.
        if (_browserStatsCounted(ref))
          _switch(
            const _UsageStatsToggle(),
            l10n.settingsUsageStatsTitle,
            l10n.settingsUsageStatsEarlierYes,
          ),
        _door(
          context,
          icon: Icons.link_off_rounded,
          title: l10n.sennitWebUnpairTitle,
          subtitle: l10n.sennitWebUnpairSubtitle,
          // Forget the phone and start over at the connect screen.
          open: (_) => forgetPhone(),
        ),
        _switch(
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: WeftSpace.lg,
              vertical: WeftSpace.sm,
            ),
            child: Text(
              l10n.sennitWebSettingsOnPhone,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
          l10n.sennitWebSettingsOnPhone,
        ),
      ],
    ),
    (title: l10n.settingsSectionAbout, rows: [_aboutRow(context)]),
  ];
}
