import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../services/ai/sennit_ai.dart';

/// Says once, in plain words, when Sennit AI stopped answering because of a
/// limit: this month's allowance used up, or too many requests at once.
///
/// Most AI features fail quietly — a reply chip that does not appear is no
/// emergency — so without this a subscriber would only see the features go
/// still. Each kind is said at most once per [quiet], however many features
/// hit it.
class SennitAiLimitNotice extends StatefulWidget {
  const SennitAiLimitNotice({
    super.key,
    required this.child,
    this.quiet = const Duration(hours: 6),
  });

  final Widget child;
  final Duration quiet;

  @override
  State<SennitAiLimitNotice> createState() => _SennitAiLimitNoticeState();
}

class _SennitAiLimitNoticeState extends State<SennitAiLimitNotice> {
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
      });
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
