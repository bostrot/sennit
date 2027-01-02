import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart' show PushRuleChange;
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_core/weft_core.dart' show SettingsSection;
import 'package:weft_store/weft_store.dart';

import '../../app/advanced_settings.dart';
import '../../app/a11y.dart';
import '../../app/ai_features.dart';
import '../../app/llm_settings.dart';
import '../../app/localisation.dart';
import '../../app/notification_providers.dart';
import '../../app/providers.dart';
import '../../app/session_providers.dart';
import '../../app/settings_paths.dart';
import '../../app/stores.dart';
import '../../app/tip_providers.dart' show defaultQuietHours;
import '../../sennit_features.dart';
import '../../services/notifications/chat_sound_settings.dart';
import '../../services/notifications/notification_sounds.dart'
    show canChooseSoundFile;
import '../../services/notifications/notification_permission.dart';
import '../../services/notifications/push_registration.dart';
import '../notifications/call_apps_screen.dart';
import '../notifications/push_explanation_screen.dart';
import '../../services/notifications/unified_push.dart';
import 'muted_chats_screen.dart';
import 'notification_sound_picker.dart';
import 'settings_section.dart';
import 'siri_tile.dart';

/// What the policy says about one network, as a single choice rather than two
/// sets.
///
/// [NotificationPolicy] keeps `disabledNetworks` and `mutedNetworks` apart
/// because they behave differently in ways a user would notice: a mention
/// breaks through a mute and never through a disable, and only a disable is
/// unconditional enough to push down to the homeserver's own push rules. But
/// nobody has two switches in their head for one network — they have one
/// network and three things they might want from it, so that is what the screen
/// offers and this is the mapping between the two shapes.
enum _NetworkMode {
  on,
  muted,
  off;

  String label(AppL10n l10n) => switch (this) {
    _NetworkMode.on => l10n.notificationsModeOn,
    _NetworkMode.muted => l10n.notificationsModeMuted,
    _NetworkMode.off => l10n.notificationsModeOff,
  };
}

/// When to interrupt, and about what.
///
/// Every control here writes straight through [NotificationPolicyNotifier],
/// which persists as it goes — there is no Save button, because a notification
/// setting that only takes effect when you remember to confirm it is a setting
/// you will believe you changed and did not. The one exception is the push
/// gateway, which is free text and so has to be committed deliberately.
///
/// Two things are kept in step from here rather than left to drift. Changing
/// the policy re-runs [reconcilePushRules], because the homeserver's rules stop
/// the *push* while the policy stops the *display* and the doc comment on
/// `NotificationPolicy` puts the responsibility for their agreeing on this
/// screen. And lapsed timed mutes are pruned on open, so the muted-chat list
/// can promise "muted now" rather than "muted at some point".
class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  late final TextEditingController _gateway = TextEditingController(
    text: _settings?.getString(WeftSettings.notifyPushGateway) ?? '',
  );

  /// The outcome of the last test, or null if none has been run this visit.
  ({NotificationDecision decision, ChatNetwork network})? _test;
  bool _testing = false;

  /// Whether the built-in connection and UnifiedPush were on when the page
  /// was opened: what runs stands above the fold. Decided once, so that a row
  /// does not move away under the finger that switched it.
  bool _connectionOn = false;
  late final bool _unifiedPushOn =
      NotificationPlatform.isAndroid &&
      ref.read(unifiedPushServiceProvider).isConfigured;

  Future<void> _askConnection() async {
    var on = false;
    if (NotificationPlatform.isAndroid) {
      try {
        final status = await _BuiltInConnectionSectionState._channel
            .invokeMethod<Map<Object?, Object?>>('status');
        on = status?['enabled'] == true;
      } on Object {
        // No native side: nothing is running.
      }
    }
    if (mounted) setState(() => _connectionOn = on);
  }

  SettingsStore? get _settings {
    try {
      return ref.read(storesProvider).settings;
    } on StateError {
      // A widget test pumping this screen without bootstrapping the stores.
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_askConnection());
    // After the first frame, not during it: this writes a provider, and doing
    // that while the tree that reads it is building is the classic way to get a
    // rebuild-during-build assertion out of an otherwise harmless tidy-up.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(notificationPolicyProvider.notifier).pruneLapsed();
    });
  }

  @override
  void dispose() {
    _gateway.dispose();
    super.dispose();
  }

  /// Applies [change] to the policy as it is *now*, persists the result, and
  /// brings the homeserver's push rules in line with it.
  ///
  /// [change] is a function rather than a finished value, because the
  /// alternative is every callback closing over the policy its frame was built
  /// from. Two writes between one pair of frames would then each start from
  /// that same stale value and the second would silently undo the first — a
  /// class of bug that is invisible in use, since a rebuild almost always lands
  /// in between, and which this shape cannot express at all.
  ///
  /// Reconciliation is fire-and-forget on purpose: it is a network round trip
  /// per changed room, and a switch that spun for two seconds before moving
  /// would be a worse lie than a rule that lands a moment late. A refused write
  /// is retried on the next pass, because the plan is recomputed from server
  /// state rather than remembered.
  void _update(NotificationPolicy Function(NotificationPolicy) change) {
    final next = change(ref.read(notificationPolicyProvider));
    ref.read(notificationPolicyProvider.notifier).update(next);
    unawaited(
      reconcilePushRules(
        session: ref.read(matrixSessionProvider),
        policy: next,
        chats: ref.read(chatsProvider).value ?? const [],
      ).catchError((Object error) {
        debugPrint('weft: could not reconcile push rules: $error');
        return const <PushRuleChange>[];
      }),
    );
  }

  void _setNetworkMode(ChatNetwork network, _NetworkMode mode) {
    _update(
      (policy) => policy.copyWith(
        disabledNetworks: {
          ...policy.disabledNetworks.where((n) => n != network),
          if (mode == _NetworkMode.off) network,
        },
        mutedNetworks: {
          ...policy.mutedNetworks.where((n) => n != network),
          if (mode == _NetworkMode.muted) network,
        },
      ),
    );
  }

  Future<void> _pickQuietHour({required bool start}) async {
    final current = ref.read(notificationPolicyProvider).quietHours;
    final from = current ?? defaultQuietHours();
    final minute = start ? from.startMinute : from.endMinute;

    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
    );
    if (picked == null || !mounted) return;

    final chosen = picked.hour * 60 + picked.minute;
    _update(
      (policy) => policy.copyWith(
        quietHours: (policy.quietHours ?? from).copyWith(
          startMinute: start ? chosen : null,
          endMinute: start ? null : chosen,
          // Re-stamped on every edit rather than only on creation. The window
          // is a time of day and the offset is how a background isolate — which
          // has no reason to share this isolate's timezone — reaches the same
          // verdict; a user who set 22:00 at home and then flew somewhere would
          // otherwise keep last month's offset.
          offsetMinutes: clock.now().timeZoneOffset.inMinutes,
        ),
      ),
    );
  }

  Future<void> _sendTest() async {
    setState(() {
      _testing = true;
      _test = null;
    });
    try {
      final service = await ref.read(notificationServiceProvider.future);
      final network =
          ref.read(chatRepositoryProvider).availableNetworks.firstOrNull ??
          ChatNetwork.matrix;
      final decision = await service?.sendTestNotification(network: network);
      if (!mounted || decision == null) return;
      setState(() => _test = (decision: decision, network: network));
    } on Object catch (error) {
      debugPrint('weft: test notification failed: $error');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _setPushMode(PushGatewayMode? mode) {
    if (mode == null) return;
    _settings?.setString(WeftSettings.notifyPushMode, mode.name);
    ref.read(settingsRevisionProvider.notifier).bump();
    ref.invalidate(pushRegistrationProvider);
  }

  /// The system has just let Sennit notify: the push token exists only now,
  /// and a store build explains its gateway before it uses it.
  Future<void> _allowed() async {
    if (ref.read(pushModeProvider) == null) {
      final PushTransport? transport;
      try {
        transport = await ref.read(pushTransportProvider.future);
      } on Object {
        return;
      }
      if (transport == null || !mounted) return;
      final useSennit = await showPushExplanation(context);
      if (useSennit == null || !mounted) return;
      _setPushMode(useSennit ? PushGatewayMode.sennit : PushGatewayMode.off);
      return;
    }
    ref.invalidate(pushRegistrationProvider);
  }

  void _saveGateway() {
    _settings?.setString(WeftSettings.notifyPushGateway, _gateway.text.trim());
    _settings?.setString(
      WeftSettings.notifyPushMode,
      PushGatewayMode.custom.name,
    );
    ref.read(settingsRevisionProvider.notifier).bump();
    // The pusher is registered from the gateway URL, so a new one has to be
    // registered afresh. Invalidating is the whole retry button.
    ref.invalidate(pushRegistrationProvider);
  }

  @override
  Widget build(BuildContext context) {
    final policy = ref.watch(notificationPolicyProvider);
    final networks = ref.watch(chatRepositoryProvider).availableNetworks;
    final quiet = policy.quietHours;
    final pushMode = ref.watch(pushModeProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(context.l10n.notificationsTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            _NotAllowedNotice(onAllowed: _allowed),
            const _PushProblem(),
            if (_connectionOn) const _BuiltInConnectionSection(),
            if (_unifiedPushOn) const _UnifiedPushSection(),
            SwitchListTile(
              title: Text(context.l10n.notificationsTitle),
              subtitle: Text(context.l10n.notificationsMasterSubtitle),
              value: policy.enabled,
              onChanged: (v) => _update((p) => p.copyWith(enabled: v)),
              contentPadding: EdgeInsets.zero,
            ),

            if (policy.enabled) ...[
              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: context.l10n.settingsNetworksSectionTitle,
                subtitle: context.l10n.notificationsNetworksSubtitle,
              ),
              for (final network in networks)
                _NetworkRow(
                  network: network,
                  mode: _modeFor(policy, network),
                  onChanged: (mode) => _setNetworkMode(network, mode),
                ),
              if (networks.isEmpty)
                Text(
                  context.l10n.notificationsNoBridges,
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              // For whoever skipped it in the first start: the other
              // apps keep their calls, Sennit takes their messages.
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.l10n.callAppsTitle),
                subtitle: Text(context.l10n.callAppsSubtitle),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const CallAppsScreen(),
                  ),
                ),
              ),
              if (NotificationPlatform.isIOS) const SiriTile(),

              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: context.l10n.notificationsWhatGetsThroughTitle,
                subtitle: context.l10n.notificationsWhatGetsThroughSubtitle,
              ),
              if (canChooseSoundFile) const NotificationSoundTile(),
              SwitchListTile(
                title: Text(context.l10n.notificationsShowPreviewsTitle),
                subtitle: Text(context.l10n.notificationsShowPreviewsSubtitle),
                value: policy.showPreviews,
                onChanged: (v) => _update((p) => p.copyWith(showPreviews: v)),
                contentPadding: EdgeInsets.zero,
              ),
              const _SmartRepliesTile(),
              // Reply reminders and greetings, each drawing its own row.
              for (final entry
                  in ref
                      .read(featureRegistryProvider)
                      .settingsEntries(
                        featureContext(ref.read),
                        section: SettingsSection.notifications,
                      ))
                if (entry.tile case final tile?) tile(context),

              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: context.l10n.notificationsQuietHoursTitle,
                subtitle: context.l10n.notificationsQuietHoursSubtitle,
              ),
              SwitchListTile(
                title: Text(context.l10n.notificationsQuietHoursTitle),
                value: quiet != null,
                onChanged: (v) => _update(
                  (p) => p.copyWith(quietHours: v ? defaultQuietHours() : null),
                ),
                contentPadding: EdgeInsets.zero,
              ),
              if (quiet != null) ...[
                // A time is a *value*, and "From 22:00" read as a label is a
                // statement rather than something a reader knows they can change.
                // The hint is what makes the row an editable setting instead of a
                // fact about the screen.
                _QuietHourTile(
                  icon: Icons.bedtime_outlined,
                  label: context.l10n.notificationsQuietStartLabel,
                  value: _formatMinute(context, quiet.startMinute),
                  title: context.l10n.notificationsQuietFrom,
                  onTap: () => _pickQuietHour(start: true),
                ),
                _QuietHourTile(
                  icon: Icons.wb_sunny_outlined,
                  label: context.l10n.notificationsQuietEndLabel,
                  value: _formatMinute(context, quiet.endMinute),
                  title: context.l10n.notificationsQuietUntil,
                  onTap: () => _pickQuietHour(start: false),
                ),
              ],

              const Divider(height: WeftSpace.xl),
              // A row, not the list: people mute dozens of chats, and inline
              // they pushed push and every setting after it out of reach.
              const MutedChatsRow(),
            ],

            SettingsAdvanced(
              area: AdvancedArea.notifications,
              summary: context.l10n.settingsAdvancedNotificationsSummary,
              inset: true,
              children: [
                if (policy.enabled) ...[
                  SwitchListTile(
                    title: Text(context.l10n.notificationsMentionsOnlyTitle),
                    subtitle: Text(
                      context.l10n.notificationsMentionsOnlySubtitle,
                    ),
                    value: policy.mentionsOnly,
                    onChanged: (v) =>
                        _update((p) => p.copyWith(mentionsOnly: v)),
                    contentPadding: EdgeInsets.zero,
                  ),
                  SwitchListTile(
                    title: Text(context.l10n.notificationsMentionsBypassTitle),
                    subtitle: Text(
                      context.l10n.notificationsMentionsBypassSubtitle,
                    ),
                    value: policy.mentionsBypassMute,
                    onChanged: (v) =>
                        _update((p) => p.copyWith(mentionsBypassMute: v)),
                    contentPadding: EdgeInsets.zero,
                  ),
                  _ReactionsRow(
                    mode: policy.reactionMode,
                    onChanged: (mode) =>
                        _update((p) => p.copyWith(reactionMode: mode)),
                  ),
                  if (policy.reactionMode != ReactionNotifications.off)
                    canChooseChatSound
                        // Android: the channel owns the sound, and only the user
                        // can make a channel louder than it was created.
                        ? ListTile(
                            title: Text(
                              context.l10n.notificationsReactionsSoundTitle,
                            ),
                            subtitle: Text(
                              context.l10n.notificationsReactionsSoundAndroid,
                            ),
                            trailing: const Icon(Icons.open_in_new_rounded),
                            onTap: () =>
                                unawaited(openReactionChannelSettings()),
                            contentPadding: EdgeInsets.zero,
                          )
                        : SwitchListTile(
                            title: Text(
                              context.l10n.notificationsReactionsSoundTitle,
                            ),
                            subtitle: Text(
                              context.l10n.notificationsReactionsSoundSubtitle,
                            ),
                            value: policy.reactionsMakeSound,
                            onChanged: (v) => _update(
                              (p) => p.copyWith(reactionsMakeSound: v),
                            ),
                            contentPadding: EdgeInsets.zero,
                          ),
                  if (quiet != null) ...[
                    const Divider(height: WeftSpace.xl),
                    SettingsSectionHeader(
                      title: context.l10n.notificationsQuietHoursTitle,
                      subtitle: context.l10n.notificationsQuietHoursSubtitle,
                    ),
                    SwitchListTile(
                      title: Text(context.l10n.notificationsLetMentionsThrough),
                      value: quiet.allowMentions,
                      onChanged: (v) => _update(
                        (p) => p.copyWith(
                          quietHours: (p.quietHours ?? quiet).copyWith(
                            allowMentions: v,
                          ),
                        ),
                      ),
                      contentPadding: EdgeInsets.zero,
                    ),
                    SwitchListTile(
                      title: Text(
                        context.l10n.notificationsDeliverSilentlyTitle,
                      ),
                      subtitle: Text(
                        context.l10n.notificationsDeliverSilentlySubtitle,
                      ),
                      value: quiet.deliverSilently,
                      onChanged: (v) => _update(
                        (p) => p.copyWith(
                          quietHours: (p.quietHours ?? quiet).copyWith(
                            deliverSilently: v,
                          ),
                        ),
                      ),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ],
                  const Divider(height: WeftSpace.xl),
                ],
                if (!_connectionOn) const _BuiltInConnectionSection(),
                if (!_unifiedPushOn) const _UnifiedPushSection(),
                SettingsSectionHeader(
                  title: context.l10n.notificationsPushTitle,
                  subtitle: context.l10n.notificationsPushSubtitle,
                ),
                if (!_pushFailing(ref)) const _PushStatus(),
                RadioGroup<PushGatewayMode>(
                  groupValue: pushMode,
                  onChanged: _setPushMode,
                  child: Column(
                    children: [
                      RadioListTile<PushGatewayMode>(
                        value: PushGatewayMode.sennit,
                        title: Text(context.l10n.notificationsPushModeSennit),
                        subtitle: Text(
                          context.l10n.notificationsPushModeSennitDetail,
                        ),
                        contentPadding: EdgeInsets.zero,
                      ),
                      RadioListTile<PushGatewayMode>(
                        value: PushGatewayMode.custom,
                        title: Text(context.l10n.notificationsPushModeCustom),
                        subtitle: Text(
                          context.l10n.notificationsPushModeCustomDetail,
                        ),
                        contentPadding: EdgeInsets.zero,
                      ),
                      RadioListTile<PushGatewayMode>(
                        value: PushGatewayMode.off,
                        title: Text(context.l10n.notificationsPushModeOff),
                        subtitle: Text(
                          context.l10n.notificationsPushModeOffDetail,
                        ),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ],
                  ),
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: () => showPushExplanation(context, ask: false),
                    child: Text(context.l10n.notificationsPushWhatIsSent),
                  ),
                ),
                if (pushMode == PushGatewayMode.custom) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: WeftSpace.md),
                    child: TextField(
                      controller: _gateway,
                      inputFormatters: const [TabMovesFocusFormatter()],
                      autocorrect: false,
                      keyboardType: TextInputType.url,
                      decoration: InputDecoration(
                        labelText: context.l10n.notificationsGatewayField,
                        hintText:
                            'https://sygnal.example.org/_matrix/push/v1/notify',
                      ),
                      onSubmitted: (_) => _saveGateway(),
                    ),
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FilledButton.tonal(
                      onPressed: _saveGateway,
                      child: Text(context.l10n.notificationsSaveGateway),
                    ),
                  ),
                ],

                const Divider(height: WeftSpace.xl),
                SettingsSectionHeader(
                  title: context.l10n.notificationsTestTitle,
                  subtitle: context.l10n.notificationsTestSubtitle,
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilledButton.icon(
                    onPressed: _testing ? null : () => unawaited(_sendTest()),
                    icon: const Icon(
                      Icons.notifications_active_outlined,
                      size: 18,
                    ),
                    label: Text(context.l10n.notificationsSendTest),
                  ),
                ),
                if (_test case final result?) ...[
                  const SizedBox(height: WeftSpace.md),
                  _TestResult(
                    decision: result.decision,
                    network: result.network,
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One end of the quiet-hours window, as a value a reader can act on.
class _QuietHourTile extends StatelessWidget {
  const _QuietHourTile({
    required this.icon,
    required this.label,
    required this.value,
    required this.title,
    required this.onTap,
  });

  final IconData icon;

  /// The accessible name. "From" is only meaningful next to "Until", which is
  /// exactly the relationship a reader landing on one row does not have.
  final String label;
  final String value;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      label: label,
      value: value,
      hint: context.l10n.notificationsChangeTimeHint,
      excludeSemantics: true,
      // Restated because excluding the subtree excludes the `ListTile`'s own
      // tap action with it.
      onTap: onTap,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        title: Text(title),
        trailing: Text(value, style: context.text.titleMedium),
        onTap: onTap,
      ),
    );
  }
}

/// One network, and the three things the policy can say about it.
class _NetworkRow extends StatelessWidget {
  const _NetworkRow({
    required this.network,
    required this.mode,
    required this.onChanged,
  });

  final ChatNetwork network;
  final _NetworkMode mode;
  final ValueChanged<_NetworkMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      // The title beside it is the network's name; a labelled glyph is that
      // name a second time.
      leading: NetworkGlyph(network: network, size: 28, semanticsLabel: ''),
      title: Text(network.label),
      // The control sits in the subtitle rather than the trailing slot so it
      // gets the tile's full width: three segments plus a network name does not
      // fit on one line of a narrow phone, and an overflowing settings row is
      // an unusable one.
      subtitle: Padding(
        padding: const EdgeInsets.only(top: WeftSpace.xs),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: SegmentedButton<_NetworkMode>(
            showSelectedIcon: false,
            // No compact density. It took 8dp off each axis of the segments'
            // tap targets, leaving three 40dp buttons — three adjacent choices
            // where the neighbour of "Muted" is "Off", and a miss silences a
            // network rather than quieting it.
            segments: [
              for (final option in _NetworkMode.values)
                ButtonSegment(
                  value: option,
                  // Each segment names its network. A tile announcing
                  // "WhatsApp" and then three loose buttons reading "On",
                  // "Muted", "Off" leaves a reader on a screen of nine
                  // identical words and no way to tell which three belong to
                  // the row they are in.
                  label: Semantics(
                    label: context.l10n.notificationsNetworkMode(
                      network.label,
                      option.label(context.l10n),
                    ),
                    excludeSemantics: true,
                    child: Text(option.label(context.l10n)),
                  ),
                ),
            ],
            selected: {mode},
            onSelectionChanged: (s) => onChanged(s.first),
          ),
        ),
      ),
    );
  }
}

/// Where a reaction to the user's message notifies: everywhere, only in direct
/// chats, or nowhere. One choice with three answers rather than two switches,
/// because "groups but not direct chats" is not something anyone asks for.
class _ReactionsRow extends StatelessWidget {
  const _ReactionsRow({required this.mode, required this.onChanged});

  final ReactionNotifications mode;
  final ValueChanged<ReactionNotifications> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    String label(ReactionNotifications option) => switch (option) {
      ReactionNotifications.everywhere => l10n.notificationsReactionsEverywhere,
      ReactionNotifications.directChats =>
        l10n.notificationsReactionsDirectOnly,
      ReactionNotifications.off => l10n.notificationsModeOff,
    };
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(l10n.notificationsReactionsTitle),
      // The control under the title, as for a network: three segments beside
      // a title do not fit on a narrow phone.
      subtitle: Padding(
        padding: const EdgeInsets.only(top: WeftSpace.xs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.notificationsReactionsSubtitle),
            const SizedBox(height: WeftSpace.xs),
            SegmentedButton<ReactionNotifications>(
              showSelectedIcon: false,
              segments: [
                for (final option in ReactionNotifications.values)
                  ButtonSegment(
                    value: option,
                    label: Semantics(
                      label: l10n.notificationsReactionsMode(label(option)),
                      excludeSemantics: true,
                      child: Text(label(option)),
                    ),
                  ),
              ],
              selected: {mode},
              onSelectionChanged: (s) => onChanged(s.first),
            ),
          ],
        ),
      ),
    );
  }
}

/// Whether push is set up, in one sentence the user can act on.
class _PushStatus extends ConsumerWidget {
  const _PushStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final outcome = ref.watch(pushRegistrationProvider);

    // `AsyncLoading` first, because a reload that keeps its previous value
    // would otherwise match the data arm and show a stale status as settled.
    // `PushRegistrationOutcome` is non-nullable, so the `value?` arm covers
    // every remaining case and there is no fallback to write.
    final (icon, text) = switch (outcome) {
      AsyncLoading() => (Icons.hourglass_empty_rounded, 'Checking…'),
      AsyncError(:final error) => (Icons.error_outline, '$error'),
      AsyncValue(:final value?) => (
        value.isRegistered
            ? Icons.check_circle_outline
            : Icons.info_outline_rounded,
        value.message ?? _pushStatusLabel(context.l10n, value.status),
      ),
    };

    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: ExcludeSemantics(child: Icon(icon)),
      // Live: this line is the answer to "did Retry do anything?", and Retry
      // leaves the button, the row and the glyph looking exactly as they were
      // apart from the sentence.
      title: Semantics(liveRegion: true, child: Text(text)),
      trailing: TextButton(
        onPressed: () => ref.invalidate(pushRegistrationProvider),
        child: Text(context.l10n.commonRetry),
      ),
    );
  }
}

bool _pushFailing(WidgetRef ref) {
  final outcome = ref.watch(pushRegistrationProvider);
  return outcome.hasError ||
      outcome.value?.status == PushRegistrationStatus.failed;
}

/// Says above the fold that push does not work: its settings are folded away,
/// a failure is not.
class _PushProblem extends ConsumerWidget {
  const _PushProblem();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!_pushFailing(ref)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSectionHeader(
            title: context.l10n.notificationsPushTitle,
            subtitle: context.l10n.notificationsPushSubtitle,
          ),
          const _PushStatus(),
        ],
      ),
    );
  }
}

/// What the test notification decided, in the user's terms.
class _TestResult extends StatelessWidget {
  const _TestResult({required this.decision, required this.network});

  final NotificationDecision decision;
  final ChatNetwork network;

  @override
  Widget build(BuildContext context) {
    final delivered = decision.delivers;
    final text = switch (decision) {
      NotifyDecision() => context.l10n.notificationsTestPosted(network.label),
      SilentDecision() => context.l10n.notificationsTestSilent,
      SuppressedDecision(:final reason) =>
        context.l10n.notificationsTestSuppressed(
          _suppressionLabel(context.l10n, reason),
        ),
    };

    // This box is the whole result of pressing "Send test notification", and it
    // appears below the fold on a phone. Live, and the delivered/blocked state
    // is said in words rather than left to a green tick and a red panel — the
    // two differ only in colour otherwise.
    return Semantics(
      liveRegion: true,
      container: true,
      label: delivered
          ? context.l10n.notificationsTestDelivered(text)
          : context.l10n.notificationsTestBlocked(text),
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(WeftSpace.md),
        decoration: BoxDecoration(
          color: delivered
              ? context.colors.surfaceContainerHigh
              : context.colors.errorContainer.withValues(alpha: 0.5),
          borderRadius: WeftRadius.allMd,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              delivered ? Icons.check_circle_outline : Icons.block_outlined,
              size: 20,
              color: delivered
                  ? context.palette.online
                  : context.colors.onErrorContainer,
            ),
            const SizedBox(width: WeftSpace.md),
            Expanded(child: Text(text, style: context.text.bodySmall)),
          ],
        ),
      ),
    );
  }
}

_NetworkMode _modeFor(NotificationPolicy policy, ChatNetwork network) {
  if (!policy.isNetworkEnabled(network)) return _NetworkMode.off;
  if (policy.isNetworkMuted(network)) return _NetworkMode.muted;
  return _NetworkMode.on;
}

String _formatMinute(BuildContext context, int minute) =>
    TimeOfDay(hour: minute ~/ 60, minute: minute % 60).format(context);

String _pushStatusLabel(AppL10n l10n, PushRegistrationStatus status) =>
    switch (status) {
      PushRegistrationStatus.registered ||
      PushRegistrationStatus.unchanged => l10n.pushStatusRegistered,
      PushRegistrationStatus.unsupportedPlatform => l10n.pushStatusUnsupported,
      PushRegistrationStatus.notConfigured => l10n.pushStatusNotConfigured,
      PushRegistrationStatus.off => l10n.pushStatusOff,
      PushRegistrationStatus.undecided => l10n.pushStatusUndecided,
      PushRegistrationStatus.noToken => l10n.pushStatusNoToken,
      PushRegistrationStatus.failed => l10n.pushStatusFailed,
    };

/// The rule that fired, named as the setting the user would go and change.
///
/// `evaluateNotification` reports the *first* rule that matched rather than all
/// of them, which is what makes this a single actionable sentence instead of a
/// list of everything currently silencing a message.
String _suppressionLabel(
  AppL10n l10n,
  NotificationSuppression reason,
) => switch (reason) {
  NotificationSuppression.globallyDisabled => l10n.suppressionGloballyDisabled,
  NotificationSuppression.networkDisabled => l10n.suppressionNetworkDisabled,
  NotificationSuppression.networkMuted => l10n.suppressionNetworkMuted,
  NotificationSuppression.chatMuted => l10n.suppressionChatMuted,
  NotificationSuppression.sourceMuted => l10n.suppressionSourceMuted,
  NotificationSuppression.mentionsOnly => l10n.suppressionMentionsOnly,
  NotificationSuppression.quietHours => l10n.suppressionQuietHours,
  NotificationSuppression.labelOffHours => l10n.suppressionLabelOffHours,
  // The remaining reasons cannot fire for a synthetic message — it is not
  // yours, not redacted, not a state event, has no read marker and is not
  // deduped — so there is nothing for the user to act on if one ever does.
  _ => l10n.suppressionUnexpected(reason.name),
};

/// Background push over UnifiedPush — the self-hosted answer to "messages
/// while the app is closed". Android only; a build without a distributor
/// installed gets the sentence saying which app to install.
/// The gate for AI answer chips on message notifications.
///
/// Disabled with the reason spelled out until an LLM endpoint exists —
/// flipping a switch that silently does nothing is the failure this avoids.
class _SmartRepliesTile extends ConsumerWidget {
  const _SmartRepliesTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    SettingsStore? found;
    try {
      found = ref.watch(storesProvider).settings;
    } on Object {
      found = null;
    }
    final settings = found;
    final endpoint = settings == null ? null : llmEndpointOf(settings);
    final configured =
        endpoint != null &&
        endpoint.baseUrl.isNotEmpty &&
        endpoint.model.isNotEmpty;
    final enabled =
        settings != null &&
        aiFeatureOn(
          settings,
          AiFeatureSwitch.replySuggestions,
          AiAbilities(chat: configured),
        );

    return SwitchListTile(
      title: Text(context.l10n.notificationsSmartRepliesTitle),
      subtitle: Text(
        configured
            ? context.l10n.notificationsSmartRepliesSubtitle
            : context.l10n.notificationsSmartRepliesDisabled(
                SettingsPaths.ai(context.l10n),
              ),
      ),
      value: enabled && configured,
      onChanged: !configured || settings == null
          ? null
          : (v) {
              AiFeatureSwitch.replySuggestions.write(settings, on: v);
              ref.read(settingsRevisionProvider.notifier).bump();
            },
      contentPadding: EdgeInsets.zero,
    );
  }
}

/// Says that the system keeps Sennit's notifications back, with the way to
/// change it. For whoever answered "Not now" at the start: an iPhone lists no
/// app in its own settings that has never asked.
class _NotAllowedNotice extends ConsumerStatefulWidget {
  const _NotAllowedNotice({required this.onAllowed});

  final Future<void> Function() onAllowed;

  @override
  ConsumerState<_NotAllowedNotice> createState() => _NotAllowedNoticeState();
}

class _NotAllowedNoticeState extends ConsumerState<_NotAllowedNotice> {
  late final AppLifecycleListener _resumed = AppLifecycleListener(
    onResume: () => ref.invalidate(notificationsAllowedProvider),
  );

  @override
  void initState() {
    super.initState();
    _resumed;
  }

  @override
  void dispose() {
    _resumed.dispose();
    super.dispose();
  }

  Future<void> _allow() async {
    try {
      markNotificationPermissionAsked(ref.read(storesProvider).settings);
      final service = await ref.read(notificationServiceProvider.future);
      final granted = await service?.requestPermission() ?? false;
      if (!mounted) return;
      ref.invalidate(notificationsAllowedProvider);
      if (granted) return await widget.onAllowed();
    } on Object catch (error) {
      debugPrint('weft: could not ask for notifications: $error');
    }
    // Refused before: the system does not ask twice.
    await openNotificationSystemSettings();
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(notificationsAllowedProvider).value != false) {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.only(bottom: WeftSpace.lg),
      padding: const EdgeInsets.all(WeftSpace.lg),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerHigh,
        borderRadius: WeftRadius.allMd,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.l10n.notificationsBlockedTitle,
            style: context.text.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: WeftSpace.xs),
          Text(
            context.l10n.notificationsNotAllowedBody,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: WeftSpace.md),
          FilledButton(
            onPressed: () => unawaited(_allow()),
            child: Text(context.l10n.setupNotificationsAction),
          ),
        ],
      ),
    );
  }
}

/// The no-extra-app answer to background messages.
///
/// A switch over the native `WeftSyncService`: Sennit itself holds the one
/// connection the OS allows a reachable app (a specialUse foreground
/// service), so messages arrive with the app closed and nothing else
/// installed. The battery row appears while Doze could still cut the
/// connection's network — the exemption dialog is the system's, and refusing
/// it degrades delivery during deep sleep rather than breaking the feature.
class _BuiltInConnectionSection extends ConsumerStatefulWidget {
  const _BuiltInConnectionSection();

  @override
  ConsumerState<_BuiltInConnectionSection> createState() =>
      _BuiltInConnectionSectionState();
}

class _BuiltInConnectionSectionState
    extends ConsumerState<_BuiltInConnectionSection>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('com.bostrot.weft/sync_control');

  bool _enabled = false;
  bool _batteryExempt = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The battery-exemption dialog is a system activity; its answer is only
    // readable once the user comes back.
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    try {
      final status = await _channel.invokeMethod<Map<Object?, Object?>>(
        'status',
      );
      if (!mounted || status == null) return;
      setState(() {
        _enabled = status['enabled'] == true;
        _batteryExempt = status['batteryExempt'] == true;
      });
    } on Object {
      // No native side — desktop, or a test. The section stays hidden via
      // the platform check in build.
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    // A connection that cannot post is worse than none: it costs battery and
    // delivers silence. So turning it on walks the two permissions in order —
    // notifications first (spending the one OS prompt only if it is still
    // unspent), then the battery exemption, each behind a sentence saying why.
    if (enabled && !await _ensureNotificationsAllowed()) return;
    try {
      await _channel.invokeMethod<void>('setEnabled', {'enabled': enabled});
    } on Object catch (error) {
      debugPrint('weft: could not toggle the connection service: $error');
    }
    await _refresh();
    if (enabled && mounted && !_batteryExempt) await _walkBatteryExemption();
  }

  /// True when Sennit may post notifications — asking if the one prompt is
  /// still unspent, and pointing at system settings when it is not.
  Future<bool> _ensureNotificationsAllowed() async {
    final android = FlutterLocalNotificationsPlugin()
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android == null) return true;
    if (await android.areNotificationsEnabled() ?? true) return true;

    final granted = await android.requestNotificationsPermission() ?? false;
    try {
      markNotificationPermissionAsked(ref.read(storesProvider).settings);
    } on Object {
      // No stores in a test; the bookkeeping is best-effort.
    }
    if (granted || !mounted) return granted;

    final open = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.notificationsBlockedTitle),
        content: Text(context.l10n.notificationsBlockedBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonNotNow),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.notificationsOpenSettings),
          ),
        ],
      ),
    );
    if (open == true) {
      await _channel
          .invokeMethod<void>('openNotificationSettings')
          .catchError((Object e) {});
    }
    return false;
  }

  /// The one-more-step moment right after enabling: explains the battery
  /// dialog before Android shows it, so the system prompt is never the first
  /// the user hears of it. Declining costs delivery during deep sleep, and
  /// the row below the switch stays as the way back in.
  Future<void> _walkBatteryExemption() async {
    final wanted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.notificationsBatteryTitle),
        content: Text(context.l10n.notificationsBatteryBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonNotNow),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.commonContinue),
          ),
        ],
      ),
    );
    if (wanted == true) {
      await _channel
          .invokeMethod<void>('requestBatteryExemption')
          .catchError((Object e) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!NotificationPlatform.isAndroid) return const SizedBox.shrink();

    return Card(
      margin: const EdgeInsets.only(bottom: WeftSpace.lg),
      child: Column(
        children: [
          MoreTile(
            leading: Icon(
              _enabled ? Icons.sync_rounded : Icons.sync_disabled_rounded,
              color: _enabled
                  ? context.palette.online
                  : context.colors.onSurfaceVariant,
            ),
            title: Text(context.l10n.notificationsStayConnectedTitle),
            text: context.l10n.notificationsStayConnectedSubtitle,
            more: context.l10n.notificationsStayConnectedMore,
            value: _enabled,
            onChanged: (v) => unawaited(_setEnabled(v)),
          ),
          if (_enabled && !_batteryExempt)
            ListTile(
              leading: Icon(
                Icons.battery_alert_rounded,
                color: context.colors.error,
              ),
              title: Text(context.l10n.notificationsBatteryToggleTitle),
              subtitle: Text(context.l10n.notificationsBatteryToggleSubtitle),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => unawaited(
                _channel
                    .invokeMethod<void>('requestBatteryExemption')
                    .catchError((Object e) {}),
              ),
            ),
        ],
      ),
    );
  }
}

class _UnifiedPushSection extends ConsumerStatefulWidget {
  const _UnifiedPushSection();

  @override
  ConsumerState<_UnifiedPushSection> createState() =>
      _UnifiedPushSectionState();
}

class _UnifiedPushSectionState extends ConsumerState<_UnifiedPushSection> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    if (!NotificationPlatform.isAndroid) return const SizedBox.shrink();
    ref.watch(settingsRevisionProvider);
    final service = ref.read(unifiedPushServiceProvider);
    final configured = service.isConfigured;

    return Card(
      margin: const EdgeInsets.only(bottom: WeftSpace.lg),
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  configured
                      ? Icons.notifications_active_rounded
                      : Icons.notifications_paused_outlined,
                  size: 20,
                  color: configured
                      ? context.palette.online
                      : context.colors.onSurfaceVariant,
                ),
                const SizedBox(width: WeftSpace.sm),
                Expanded(
                  child: Text(
                    context.l10n.notificationsUnifiedPushTitle,
                    style: context.text.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.xs),
            Text(
              configured
                  ? context.l10n.notificationsUnifiedPushOn
                  : context.l10n.notificationsUnifiedPushOff,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : configured
                  ? OutlinedButton(
                      onPressed: () async {
                        setState(() => _busy = true);
                        await service.unregister();
                        ref.read(settingsRevisionProvider.notifier).bump();
                        if (mounted) setState(() => _busy = false);
                      },
                      child: Text(context.l10n.notificationsTurnOff),
                    )
                  : FilledButton.tonal(
                      onPressed: () async {
                        setState(() => _busy = true);
                        final problem = await service.register();
                        ref.read(settingsRevisionProvider.notifier).bump();
                        if (!context.mounted) return;
                        setState(() => _busy = false);
                        if (problem != null) {
                          showWeftMessage(context, problem);
                        } else {
                          showWeftMessage(
                            context,
                            context.l10n.notificationsRegistering,
                          );
                        }
                      },
                      child: Text(context.l10n.notificationsSetUp),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
