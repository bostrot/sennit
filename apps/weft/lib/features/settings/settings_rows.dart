part of 'settings_screen.dart';

/// The read-receipts switch.
///
/// Off keeps the *private* receipt — this account's own devices still clear
/// their badges — and withholds the public one, which is what bridges relay
/// to the remote network as its native read marker.
class _ReadReceiptsToggle extends ConsumerWidget {
  const _ReadReceiptsToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    return MoreTile(
      leading: const Icon(Icons.done_all_rounded),
      title: Text(context.l10n.settingsReadReceiptsTitle),
      text: context.l10n.settingsReadReceiptsSubtitle,
      more: context.l10n.settingsReadReceiptsMore,
      value: stores.settings.getBool(
        WeftSettings.sendReadReceipts,
        fallback: true,
      ),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.sendReadReceipts, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether archived chats stay put when a message arrives. Off, they come
/// back to the inbox; see [keepArchivedProvider].
class _KeepArchivedToggle extends ConsumerWidget {
  const _KeepArchivedToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SettingsStore settings;
    try {
      settings = ref.watch(storesProvider).settings;
    } on Object {
      return const SizedBox.shrink();
    }
    return SwitchListTile(
      key: const ValueKey('settings-keep-archived'),
      secondary: const Icon(Icons.archive_outlined),
      title: Text(context.l10n.settingsKeepArchivedTitle),
      subtitle: Text(context.l10n.settingsKeepArchivedSubtitle),
      value: ref.watch(keepArchivedProvider),
      onChanged: (value) {
        settings.setBool(WeftSettings.keepArchived, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// The online-status switch. Off shows the user offline always; on, the
/// status still turns to away while Sennit is in the background (see
/// [ownPresenceProvider]).
class _SharePresenceToggle extends ConsumerWidget {
  const _SharePresenceToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    return SwitchListTile(
      secondary: const Icon(Icons.circle_outlined),
      title: Text(context.l10n.settingsSharePresenceTitle),
      subtitle: Text(context.l10n.settingsSharePresenceSubtitle),
      value: stores.settings.getBool(
        WeftSettings.sharePresence,
        fallback: true,
      ),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.sharePresence, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// iOS lets screenshots through whatever an app does, so its subtitle says
/// what the switch can do there instead. macOS may ignore the request.
String _screenShieldSubtitle(AppL10n l10n) => switch (defaultTargetPlatform) {
  TargetPlatform.iOS => l10n.settingsScreenShieldSubtitleIos,
  TargetPlatform.macOS => l10n.settingsScreenShieldSubtitleMac,
  _ => l10n.settingsScreenShieldSubtitle,
};

/// What stays hidden with the switch off, behind "More".
String _screenShieldMore(AppL10n l10n) => switch (defaultTargetPlatform) {
  TargetPlatform.iOS => l10n.settingsScreenShieldMoreIos,
  TargetPlatform.macOS => l10n.settingsScreenShieldMoreMac,
  _ => l10n.settingsScreenShieldMore,
};

/// Whether the window is kept out of screenshots, screen sharing and the
/// assistants that read the screen. `ScreenShieldGate` applies it.
class _ScreenShieldToggle extends ConsumerWidget {
  const _ScreenShieldToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    return MoreTile(
      leading: const Icon(Icons.visibility_off_outlined),
      title: Text(context.l10n.settingsScreenShieldTitle),
      text: _screenShieldSubtitle(context.l10n),
      more: _screenShieldMore(context.l10n),
      value: screenShieldEnabled(stores.settings),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.screenShield, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether anonymous usage statistics go to Sennit's Plausible server.
///
/// Read at every event, so flipping it stops or starts the very next one. In
/// Sennit Web it can only take this browser out of what the phone allows.
class _UsageStatsToggle extends ConsumerWidget {
  const _UsageStatsToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    final l10n = context.l10n;
    final settings = stores.settings;
    final consent = UsageConsent.of(settings);
    if (kRemoteClient && consent != UsageConsent.earlier) {
      return const SizedBox.shrink();
    }
    final allowed = consent != UsageConsent.none;
    return SwitchListTile(
      secondary: const Icon(Icons.insights_outlined),
      title: Text(l10n.settingsUsageStatsTitle),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            consent == UsageConsent.earlier
                ? l10n.settingsUsageStatsEarlierYes
                : l10n.usageStatsConsentBody,
          ),
          if (consent == UsageConsent.earlier && !kRemoteClient)
            Padding(
              padding: const EdgeInsets.only(top: WeftSpace.sm),
              child: Text(l10n.settingsUsageStatsEarlierNote),
            ),
        ],
      ),
      value: allowed && !(kRemoteClient && browserStatsOff),
      onChanged: (value) {
        if (kRemoteClient) {
          browserStatsOff = !value;
        } else {
          // Answered here, so the question never comes.
          answerUsageStats(settings, allowed: value);
        }
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Per-network "keep out of All" switches.
///
/// A work bridge that should not mingle with private conversations: its
/// chats leave the combined view and the network's spot in the rail becomes
/// the one door to them. Unread badges on the rail still count them — hidden
/// is not muted.
class _HiddenNetworksSection extends ConsumerWidget {
  const _HiddenNetworksSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<ChatNetwork> networks;
    try {
      networks = ref.watch(chatRepositoryProvider).availableNetworks;
    } on Object {
      return const SizedBox.shrink();
    }
    if (networks.isEmpty) return const SizedBox.shrink();
    final hidden = ref.watch(hiddenFromAllProvider);
    final l10n = context.l10n;

    return ExpansionTile(
      leading: const Icon(Icons.visibility_off_outlined),
      title: Text(l10n.settingsHiddenNetworksTitle),
      subtitle: Text(
        hidden.isEmpty
            ? l10n.settingsHiddenNetworksNone
            : l10n.settingsHiddenNetworksSome(
                hidden.map((n) => n.label).join(l10n.listSeparator),
              ),
      ),
      children: [
        for (final network in networks)
          SwitchListTile(
            dense: true,
            title: Text(l10n.settingsShowNetworkInAll(network.label)),
            value: !hidden.contains(network),
            onChanged: (_) =>
                ref.read(hiddenFromAllProvider.notifier).toggle(network),
          ),
      ],
    );
  }
}

/// The address-book-names switch.
///
/// Turning it on asks for the contacts permission there and then; a refusal
/// flips the switch straight back rather than leaving it on and doing
/// nothing. Matching runs entirely on the device.
class _ContactNamesToggle extends ConsumerWidget {
  const _ContactNamesToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    return SwitchListTile(
      secondary: const Icon(Icons.person_pin_rounded),
      title: Text(context.l10n.settingsContactNamesTitle),
      subtitle: Text(context.l10n.settingsContactNamesSubtitle),
      value: stores.settings.getBool(WeftSettings.useDeviceContactNames),
      onChanged: (value) async {
        if (value) {
          // The permission prompt belongs to the tap, not to a later sync.
          final access = await enableDeviceContacts(
            stores.settings,
            onChanged: ref.read(settingsRevisionProvider.notifier).bump,
          );
          if (context.mounted) showContactsAccessResult(context, access);
          return;
        }
        stores.settings.setBool(
          WeftSettings.useDeviceContactNames,
          value: value,
        );
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// The appointment-detection switch.
///
/// What the Return key does in the composer.
///
/// On by default, as in every desktop messenger. Off is for whoever writes
/// paragraphs in this five-line composer and would rather a stray Return broke
/// the line than sent half a message.
class _SendOnEnterToggle extends ConsumerWidget {
  const _SendOnEnterToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on StateError {
      return const SizedBox.shrink();
    }

    final on = ref.watch(sendOnEnterProvider);
    return SwitchListTile(
      secondary: Icon(
        composerHasSoftKeyboard
            ? Icons.keyboard_alt_outlined
            : Icons.keyboard_return_rounded,
      ),
      title: Text(
        composerHasSoftKeyboard
            ? context.l10n.settingsSendOnEnterHardwareTitle
            : context.l10n.settingsSendOnEnterTitle,
      ),
      subtitle: Text(
        on
            ? context.l10n.settingsSendOnEnterSubtitleOn
            : context.l10n.settingsSendOnEnterSubtitleOff,
      ),
      value: on,
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.sendOnEnter, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// What the on-screen keyboard's Return key does, on a phone or tablet.
///
/// Off by default: Return breaks the line and the Send button sends. On, the
/// keyboard shows a send key. A hardware keyboard follows
/// [_SendOnEnterToggle] instead.
class _SendWithReturnToggle extends ConsumerWidget {
  const _SendWithReturnToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on StateError {
      return const SizedBox.shrink();
    }

    final on = ref.watch(sendWithReturnProvider);
    return SwitchListTile(
      secondary: const Icon(Icons.keyboard_return_rounded),
      title: Text(context.l10n.settingsSendWithReturnTitle),
      subtitle: Text(
        on
            ? context.l10n.settingsSendWithReturnSubtitleOn
            : context.l10n.settingsSendWithReturnSubtitleOff,
      ),
      value: on,
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.sendWithReturn, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether the chat composer shows the AI reply button and the reply chips.
///
/// Here rather than behind the AI screen's Pro gate: someone without Pro is
/// shown the button too, badged, and must be able to put it away.
class _AiComposerButtonToggle extends ConsumerWidget {
  const _AiComposerButtonToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on StateError {
      return const SizedBox.shrink();
    }

    return SwitchListTile(
      secondary: const Icon(Icons.auto_awesome_rounded),
      title: Text(context.l10n.aiComposerButtonTitle),
      subtitle: Text(context.l10n.aiComposerButtonSubtitle),
      value: aiComposerButtonWanted(stores.settings),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.aiComposerButton, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// How large the photos the user sends go out.
///
/// A sheet of three rather than a switch: the middle choice is the one most
/// people want, and a switch has no middle.
class _MediaQualityTile extends ConsumerWidget {
  const _MediaQualityTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final current = MediaQuality.fromId(
      stores.settings.getString(WeftSettings.mediaQuality),
    );

    Future<void> choose() async {
      final picked = await showModalBottomSheet<MediaQuality>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final quality in MediaQuality.values)
                ListTile(
                  title: Text(l10n.mediaQualityLabel(quality)),
                  subtitle: Text(l10n.mediaQualityHint(quality)),
                  trailing: quality == current
                      ? const Icon(Icons.check_rounded)
                      : null,
                  selected: quality == current,
                  onTap: () => Navigator.of(context).pop(quality),
                ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  WeftSpace.lg,
                  WeftSpace.xs,
                  WeftSpace.lg,
                  WeftSpace.lg,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    l10n.mediaQualityLocationNote,
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      if (picked == null || picked == current) return;
      stores.settings.setString(WeftSettings.mediaQuality, picked.id);
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return ListTile(
      leading: const Icon(Icons.photo_size_select_large_rounded),
      title: Text(l10n.settingsMediaQualityTitle),
      subtitle: Text(l10n.mediaQualityLabel(current)),
      onTap: choose,
    );
  }
}

/// Its own widget because it is the one row on this screen with state. Fully
/// on-device — rules plus, when installed, the local embedding model — which
/// is why it defaults on where the remote-endpoint gates default off.
class _AgendaToggle extends ConsumerWidget {
  const _AgendaToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      // Settings opened before bootstrap finished; the row simply waits.
      return const SizedBox.shrink();
    }

    return MoreTile(
      leading: const Icon(Icons.event_available_rounded),
      title: Text(context.l10n.settingsAgendaTitle),
      text: context.l10n.settingsAgendaSubtitle,
      more: context.l10n.settingsAgendaMore,
      value: stores.settings.getBool(WeftSettings.agendaDetect, fallback: true),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.agendaDetect, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// How statuses appear: rings, the plain group, or nowhere at all — plus
/// the way back for people hidden with a long-press on their ring.
class _StatusRingsToggle extends ConsumerWidget {
  const _StatusRingsToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }
    final mode = ref.watch(statusModeProvider);
    final hidden = ref.watch(hiddenStatusSendersProvider);
    final l10n = context.l10n;

    void setMode(StatusMode next) {
      stores.settings.setString(WeftSettings.statusMode, switch (next) {
        StatusMode.rings => 'rings',
        StatusMode.group => 'group',
        StatusMode.off => 'off',
      });
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          leading: const Icon(Icons.donut_large_rounded),
          title: Text(l10n.settingsStatusesTitle),
          subtitle: Text(switch (mode) {
            StatusMode.rings => l10n.settingsStatusesSubtitleRings,
            StatusMode.group => l10n.settingsStatusesSubtitleGroup,
            StatusMode.off => l10n.settingsStatusesSubtitleOff,
          }),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: WeftSpace.xl + WeftSpace.xl,
            end: WeftSpace.lg,
            bottom: WeftSpace.sm,
          ),
          child: Wrap(
            spacing: WeftSpace.sm,
            children: [
              for (final (value, label) in [
                (StatusMode.rings, l10n.settingsStatusModeRings),
                (StatusMode.group, l10n.settingsStatusModeGroup),
                (StatusMode.off, l10n.settingsStatusModeOff),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: mode == value,
                  onSelected: (_) => setMode(value),
                ),
              if (hidden.isNotEmpty)
                ActionChip(
                  avatar: const Icon(Icons.visibility_rounded, size: 16),
                  label: Text(l10n.settingsUnhideStatusSenders(hidden.length)),
                  onPressed: () =>
                      ref.read(hiddenStatusSendersProvider.notifier).reset(),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
