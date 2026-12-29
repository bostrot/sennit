import 'dart:math';

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/design_words.dart';
import '../../app/first_start.dart';
import '../../app/first_start_page.dart';
import '../../app/localisation.dart';
import '../../app/notification_providers.dart';
import '../../app/providers.dart';
import '../../app/settings.dart';
import '../../app/stores.dart';
import '../../app/usage_question.dart';
import '../../app/usage_stats_providers.dart';
import '../../services/account/account_deletion.dart' show ownUserIdProvider;
import '../../services/analytics/daily_count.dart';
import '../../services/backup/backup_service.dart' show kSennitVersion;
import '../../services/notifications/push_registration.dart';
import 'matrix_server_sheet.dart';

enum _Page { design, messengers, notifications, statistics }

/// The pages between signing in and the chat list: the look, the messengers,
/// being told about messages, and whether this device may be counted.
///
/// Every one can be passed, and everything on them is in Settings later. An
/// account that existed before skips the messengers; those it has are there
/// already, and the empty chat list offers them otherwise. A restart goes on
/// where it was left.
class FirstStartScreen extends ConsumerStatefulWidget {
  const FirstStartScreen({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  ConsumerState<FirstStartScreen> createState() => _FirstStartScreenState();
}

class _FirstStartScreenState extends ConsumerState<FirstStartScreen> {
  late final FirstStart _start = FirstStart(ref.read(storesProvider).settings);
  late final bool _created = _start.createdHere;
  late final List<_Page> _pages = [
    _Page.design,
    if (_created) _Page.messengers,
    if (NotificationPlatform.needsPermissionPrompt) _Page.notifications,
    if (!_answered) _Page.statistics,
  ];
  late int _index = _start.page.clamp(0, _pages.length - 1);

  /// Whether Sennit may count this device has an answer already, one that came
  /// in meanwhile from another device among them.
  bool get _answered =>
      UsageConsent.answered(ref.read(storesProvider).settings);

  void _go(int index) {
    if (index >= _pages.length ||
        (_pages[index] == _Page.statistics && _answered)) {
      _start.finish(ref.read(clockProvider)());
      ref.read(settingsRevisionProvider.notifier).bump();
      widget.onDone();
      return;
    }
    _start.page = index;
    setState(() => _index = index);
  }

  @override
  Widget build(BuildContext context) {
    final place = (
      step: _index,
      steps: _pages.length,
      onBack: _index > 0 ? () => _go(_index - 1) : null,
      onNext: () => _go(_index + 1),
    );
    // Asked for from the first page on, so that it is there on the last.
    final system = ref.watch(systemLabelProvider).value;
    return AnimatedSwitcher(
      duration: context.motion.normal,
      switchInCurve: WeftMotion.enter,
      child: KeyedSubtree(
        key: ValueKey(_pages[_index]),
        child: switch (_pages[_index]) {
          _Page.design => _DesignPage(place),
          _Page.messengers => _MessengersPage(place),
          _Page.notifications => _NotificationsPage(place),
          _Page.statistics => _StatisticsPage(place, system: system),
        },
      ),
    );
  }
}

typedef _Place = ({
  int step,
  int steps,
  VoidCallback? onBack,
  VoidCallback onNext,
});

/// The four looks over the chat list drawn in the one that is picked.
class _DesignPage extends ConsumerWidget {
  const _DesignPage(this.place);

  final _Place place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final chosen = ref.watch(appearanceProvider).design;
    final designs = WeftDesign.offered;
    final corners = BorderRadius.circular(context.isMac ? 12 : 28);
    return FirstStartPage(
      step: place.step,
      steps: place.steps,
      onBack: place.onBack,
      title: l10n.firstDesignTitle,
      lead: l10n.firstDesignLead,
      actions: [
        FilledButton(onPressed: place.onNext, child: Text(l10n.commonContinue)),
      ],
      children: [
        LayoutBuilder(
          builder: (context, box) {
            const gap = WeftSpace.sm;
            // Four in a row, or two by two once the words need the room.
            final needed = _widest(context, designs);
            final columns =
                (needed + gap) * designs.length - gap <= box.maxWidth
                ? designs.length
                : 2;
            final width = (box.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final design in designs)
                  SizedBox(
                    width: width,
                    child: _DesignChip(
                      design: design,
                      selected: design == chosen,
                      onTap: () => ref
                          .read(appearanceProvider.notifier)
                          .setDesign(design),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: WeftSpace.lg),
        Center(
          child: Container(
            // A phone, or on a computer its window.
            width: context.isMac ? null : 260,
            height: context.isMac ? 288 : 392,
            clipBehavior: Clip.antiAlias,
            foregroundDecoration: BoxDecoration(
              borderRadius: corners,
              border: Border.all(
                color: context.colors.outlineVariant,
                width: context.isMac ? 1 : 5,
              ),
            ),
            decoration: BoxDecoration(borderRadius: corners),
            child: ref.watch(firstStartPartsProvider).inboxPreview(chosen),
          ),
        ),
        const SizedBox(height: WeftSpace.sm),
      ],
    );
  }
}

/// What the longest of the names takes on one line, with its chip around it.
double _widest(BuildContext context, List<WeftDesign> designs) {
  var widest = 0.0;
  for (final design in designs) {
    final painter = TextPainter(
      text: TextSpan(
        text: designWords(context.l10n, design).name,
        style: _DesignChip.style(context),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    widest = max(widest, painter.width);
    painter.dispose();
  }
  return widest.ceilToDouble() + 2 * (WeftSpace.xs + _DesignChip.border);
}

class _DesignChip extends StatelessWidget {
  const _DesignChip({
    required this.design,
    required this.selected,
    required this.onTap,
  });

  final WeftDesign design;
  final bool selected;
  final VoidCallback onTap;

  static const double border = 2;

  static TextStyle? style(BuildContext context) =>
      context.text.labelLarge?.copyWith(fontWeight: FontWeight.w700);

  @override
  Widget build(BuildContext context) {
    final words = designWords(context.l10n, design);
    return WeftFocusable(
      selected: selected,
      label: semanticsSentence([words.name, words.hint]),
      onTap: onTap,
      borderRadius: WeftRadius.allMd,
      child: AnimatedContainer(
        duration: context.motion.fast,
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.xs,
          vertical: WeftSpace.sm,
        ),
        decoration: BoxDecoration(
          color: selected
              ? context.colors.primary
              : context.colors.surfaceContainerLow,
          borderRadius: WeftRadius.allMd,
          border: Border.all(
            width: border,
            color: selected
                ? context.colors.primary
                : context.colors.outlineVariant,
          ),
        ),
        child: Text(
          words.name,
          textAlign: TextAlign.center,
          style: style(
            context,
          )?.copyWith(color: selected ? context.colors.onPrimary : null),
        ),
      ),
    );
  }
}

/// The main thing: the other messengers, with who can read them said once.
class _MessengersPage extends ConsumerStatefulWidget {
  const _MessengersPage(this.place);

  final _Place place;

  @override
  ConsumerState<_MessengersPage> createState() => _MessengersPageState();
}

class _MessengersPageState extends ConsumerState<_MessengersPage> {
  bool _connected = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final parts = ref.watch(firstStartPartsProvider);
    final community = isCommunityServerUser(ref.watch(ownUserIdProvider));
    final place = widget.place;
    return FirstStartPage(
      step: place.step,
      steps: place.steps,
      onBack: place.onBack,
      title: l10n.firstMessengersTitle,
      lead: l10n.firstMessengersLead,
      actions: [
        if (_connected)
          FilledButton(
            onPressed: place.onNext,
            child: Text(l10n.commonContinue),
          )
        else
          TextButton(onPressed: place.onNext, child: Text(l10n.unlockLater)),
      ],
      children: [
        parts.messengers(() {
          if (!_connected) setState(() => _connected = true);
        }),
        const SizedBox(height: WeftSpace.lg),
        if (_connected)
          FirstStartNote(
            icon: Icons.phone_in_talk_outlined,
            text: l10n.tourCallsBody,
            link: l10n.tourCallsAction,
            onLink: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: parts.callApps)),
          )
        else
          FirstStartNote(
            icon: Icons.info_outline_rounded,
            text: community
                ? l10n.firstMessengersPrivacyCommunity
                : l10n.firstMessengersPrivacyOwn,
            link: l10n.bridgePrivacyLearnMore,
            onLink: () => showServerPrivacySheet(context, community: community),
          ),
      ],
    );
  }
}

/// Being told about messages: the reason, what the signal carries and to whom,
/// and the one question of the system.
class _NotificationsPage extends ConsumerStatefulWidget {
  const _NotificationsPage(this.place);

  final _Place place;

  @override
  ConsumerState<_NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends ConsumerState<_NotificationsPage> {
  static const _syncChannel = MethodChannel('com.bostrot.weft/sync_control');

  bool _busy = false;

  SettingsStore get _settings => ref.read(storesProvider).settings;

  /// Whether this build wakes the device through Sennit's gateway, unless the
  /// user has picked another way.
  bool _gateway(PushTransport? transport) =>
      transport != null &&
      ref.watch(offerSennitPushProvider) &&
      switch (ref.watch(pushModeProvider)) {
        null || PushGatewayMode.sennit => true,
        _ => false,
      };

  /// Android without a gateway: Sennit holds a connection of its own.
  bool _connection(PushTransport? transport) =>
      NotificationPlatform.isAndroid &&
      !_gateway(transport) &&
      ref.watch(pushGatewayProvider) == null;

  Future<void> _turnOn({
    required bool gateway,
    required bool connection,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    // What the page has just explained is what is agreed to, so it is not
    // explained again after the start.
    if (gateway && ref.read(pushModeProvider) == null) {
      _settings.setString(
        WeftSettings.notifyPushMode,
        PushGatewayMode.sennit.name,
      );
      ref.read(settingsRevisionProvider.notifier).bump();
    }
    if (gateway && NotificationPlatform.isAndroid) {
      _settings.setBool(WeftSettings.notifyConnectionReliesOnPush, value: true);
    }
    markNotificationPermissionAsked(_settings);
    try {
      final service = await ref.read(notificationServiceProvider.future);
      await service?.requestPermission();
      if (connection) {
        await _syncChannel.invokeMethod<void>('setEnabled', {'enabled': true});
        // The page is the explanation; the system's own question follows it.
        await _syncChannel.invokeMethod<void>('requestBatteryExemption');
      }
    } on Object catch (error) {
      debugPrint('weft: could not turn notifications on: $error');
    }
    if (!mounted) return;
    widget.place.onNext();
  }

  void _notNow() {
    // An answer too: the question does not come again after the last page.
    markNotificationPermissionAsked(_settings);
    widget.place.onNext();
  }

  Future<void> _details() async {
    final parts = ref.read(firstStartPartsProvider);
    final useSennit = await parts.explainPush(context);
    if (useSennit == null || !mounted) return;
    final mode = useSennit ? PushGatewayMode.sennit : PushGatewayMode.off;
    _settings.setString(WeftSettings.notifyPushMode, mode.name);
    ref.read(settingsRevisionProvider.notifier).bump();
    if (useSennit) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: parts.notificationSettings));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final transport = ref.watch(pushTransportProvider).value;
    final gateway = _gateway(transport);
    final connection = _connection(transport);
    final place = widget.place;
    return FirstStartPage(
      step: place.step,
      steps: place.steps,
      onBack: _busy ? null : place.onBack,
      title: l10n.firstNotifyTitle,
      lead: l10n.firstNotifyLead,
      actions: [
        FilledButton(
          onPressed: _busy
              ? null
              : () => unawaited(
                  _turnOn(gateway: gateway, connection: connection),
                ),
          child: BusyLabel(l10n.firstNotifyAction, busy: _busy),
        ),
        TextButton(
          onPressed: _busy ? null : _notNow,
          child: Text(l10n.commonNotNow),
        ),
      ],
      children: [
        if (gateway) ...[
          _Fact(
            icon: Icons.bolt_rounded,
            title: l10n.firstNotifyHowTitle,
            body: NotificationPlatform.isIOS
                ? l10n.firstNotifyHowApple
                : l10n.firstNotifyHowGoogle,
          ),
          _Fact(
            icon: Icons.outbox_outlined,
            title: l10n.pushIntroSentTitle,
            body: l10n.firstNotifySent,
          ),
          _Fact(
            icon: Icons.lock_outline_rounded,
            title: l10n.firstNotifyNeverTitle,
            body: l10n.firstNotifyNever,
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FirstStartLink(
              l10n.firstNotifyDetails,
              onPressed: _busy ? null : () => unawaited(_details()),
            ),
          ),
        ] else if (connection)
          _Fact(
            icon: Icons.sync_rounded,
            title: l10n.setupConnectionTitle,
            body: l10n.setupConnectionBody,
          ),
      ],
    );
  }
}

/// Whether Sennit may count this device: the last page, and the only time a
/// new install is asked. Going on without an answer is a no.
class _StatisticsPage extends ConsumerWidget {
  const _StatisticsPage(this.place, {required this.system});

  final _Place place;

  /// This system with its main version number, null while that is not known.
  final String? system;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.read(storesProvider).settings;
    void goOn({required bool allowed}) {
      answerUsageStats(settings, allowed: allowed);
      place.onNext();
    }

    return FirstStartPage(
      step: place.step,
      steps: place.steps,
      onBack: place.onBack,
      // Not over an answer that came in from another device meanwhile.
      onSkip: () => UsageConsent.answered(settings)
          ? place.onNext()
          : goOn(allowed: false),
      title: l10n.usageStatsConsentTitle,
      lead: l10n.usageStatsConsentBody(
        kSennitVersion,
        system ?? systemLabel(defaultTargetPlatform, null),
      ),
      actions: [UsageAnswers(margins: 2 * WeftSpace.xl, onAnswer: goOn)],
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FirstStartLink(
            l10n.usageStatsConsentPolicy,
            onPressed: openUsageStatsPolicy,
          ),
        ),
      ],
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.title, required this.body});

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: WeftSpace.lg),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: context.colors.primary),
        const SizedBox(width: WeftSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: context.text.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: WeftSpace.xxs),
              Text(
                body,
                style: context.text.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
