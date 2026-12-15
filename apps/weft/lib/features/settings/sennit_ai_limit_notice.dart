import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

import '../../app/a11y.dart';
import '../../app/billing_providers.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../services/ai/sennit_ai.dart';
import 'pro_screen.dart' show ProScreen;

/// Says once, in plain words, when Sennit AI stopped answering because of a
/// limit: this month's allowance used up, or too many requests at once.
///
/// Most AI features fail quietly — a reply chip that does not appear is no
/// emergency — so without this a subscriber would only see the features go
/// still. Each kind is said at most once per [quiet], however many features
/// hit it.
///
/// When this month's free requests run out, it offers the 7-day trial
/// instead: a bar at the bottom with a button and a close icon, never a
/// dialog in the way of the chat, and at most once a day (the day is kept,
/// so a restart does not offer it again).
class SennitAiLimitNotice extends ConsumerStatefulWidget {
  const SennitAiLimitNotice({
    super.key,
    required this.child,
    this.navigatorKey,
    this.quiet = const Duration(hours: 6),
  });

  final Widget child;

  /// Where the trial's button opens the Pro screen: this widget sits above
  /// the app's navigator.
  final GlobalKey<NavigatorState>? navigatorKey;
  final Duration quiet;

  @override
  ConsumerState<SennitAiLimitNotice> createState() =>
      _SennitAiLimitNoticeState();
}

/// Whether the trial may be offered on [now]'s day: not yet that day, by
/// what [settings] kept. Marks the day when it may.
bool takeSennitAiTrialOffer(SettingsStore settings, DateTime now) {
  final day =
      '${now.year.toString().padLeft(4, '0')}-'
      '${now.month.toString().padLeft(2, '0')}-'
      '${now.day.toString().padLeft(2, '0')}';
  if (settings.getString(WeftSettings.sennitAiTrialOffered) == day) {
    return false;
  }
  settings.setString(WeftSettings.sennitAiTrialOffered, day);
  return true;
}

class _SennitAiLimitNoticeState extends ConsumerState<SennitAiLimitNotice> {
  final Map<SennitAiLimit, DateTime> _said = {};

  @override
  void initState() {
    super.initState();
    sennitAiLimitHit.addListener(_onLimit);
  }

  @override
  void dispose() {
    sennitAiLimitHit.removeListener(_onLimit);
    super.dispose();
  }

  void _onLimit() {
    final hit = sennitAiLimitHit.value;
    if (hit == null || !mounted) return;
    if (hit.limit == SennitAiLimit.free) {
      _offerTrial(hit.at);
      return;
    }
    final last = _said[hit.limit];
    if (last != null && hit.at.difference(last) < widget.quiet) return;
    _said[hit.limit] = hit.at;
    // After the frame: the answer can arrive mid-build of the screen that
    // asked.
    scheduleMicrotask(() {
      if (!mounted) return;
      final l10n = context.l10n;
      showWeftMessage(context, switch (hit.limit) {
        SennitAiLimit.monthly => l10n.sennitAiLimitMonthly,
        SennitAiLimit.busy => l10n.sennitAiLimitBusy,
        SennitAiLimit.free => l10n.sennitAiFreeUsedUp,
      });
    });
  }

  void _offerTrial(DateTime at) {
    final status = ref.read(proControllerProvider);
    SettingsStore? settings;
    try {
      settings = ref.read(storesProvider).settings;
    } on Object {
      settings = null;
    }
    // A build that sells nothing has no trial to offer.
    if (settings == null || !(status.sellsInStore || status.sellsByLicense)) {
      return;
    }
    if (!takeSennitAiTrialOffer(settings, at)) return;
    scheduleMicrotask(() {
      if (!mounted) return;
      final l10n = context.l10n;
      showWeftMessage(
        context,
        l10n.sennitAiFreeUsedUpTrial,
        duration: const Duration(seconds: 12),
        showCloseIcon: true,
        action: SnackBarAction(
          label: l10n.sennitAiTryTrial,
          onPressed: () => widget.navigatorKey?.currentState?.push(
            MaterialPageRoute<void>(
              builder: (_) => const ProScreen(preferYearly: true),
            ),
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
