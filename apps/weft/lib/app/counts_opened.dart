import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'usage_stats_providers.dart';

/// Counts the device for today when Sennit is in front, for somebody who
/// allowed it: at the start, on coming back, and right after a yes.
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
      if (consent.allowsCount) _count();
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _count();

  void _count() {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    unawaited(ref.read(dailyCountProvider)?.opened());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
