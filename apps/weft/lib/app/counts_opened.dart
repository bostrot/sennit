import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/analytics/usage_consent.dart';
import 'session_providers.dart';
import 'usage_stats_providers.dart';

/// Counts the device for today when Sennit is in front, for somebody who
/// allowed it: at the start, on coming back, and right after a yes. Also tells
/// of each start, once the chats show.
///
/// Only in front: a push also starts the app, and nobody opened it then.
class CountsOpened extends ConsumerStatefulWidget {
  const CountsOpened({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<CountsOpened> createState() => _CountsOpenedState();
}

class _CountsOpenedState extends ConsumerState<CountsOpened>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Off until the stores are open, so this is also the start.
    ref.listenManual(usageConsentProvider, (_, consent) {
      if (consent != UsageConsent.none) _count();
    }, fireImmediately: true);
    ref.listenManual(
      signInStepsDoneProvider,
      (_, _) => _tellStart(),
      fireImmediately: true,
    );
  }

  bool _toldStart = false;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _count();
    _tellStart();
  }

  bool get _inFront =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _count() {
    if (!_inFront) return;
    unawaited(ref.read(dailyCountProvider)?.opened());
  }

  void _tellStart() {
    if (_toldStart || !_inFront || !ref.read(signInStepsDoneProvider)) return;
    _toldStart = true;
    ref.read(usageStatsProvider).started();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
