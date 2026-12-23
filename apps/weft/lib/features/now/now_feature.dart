import 'package:flutter/material.dart';
import 'package:weft_core/weft_core.dart';

import '../../app/localisation.dart';
import 'now_screen.dart';

/// The start tab "Now": who is waiting for an answer, one at a time.
///
/// It does nothing until a design's inbox layout asks for its place. See
/// `docs/decisions/adr-009-now.md`.
class NowFeature extends SennitFeature {
  const NowFeature();

  @override
  String get id => 'now';

  @override
  List<HomePlace> homePlaces(FeatureContext c) => [
    HomePlace(
      id: 'now',
      icon: Icons.wb_sunny_outlined,
      label: (context) => context.l10n.nowTitle,
      page: (_) => const NowScreen(),
    ),
  ];
}
