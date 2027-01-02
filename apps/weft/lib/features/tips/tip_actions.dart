import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/search_by_meaning.dart';
import '../../app/sennit_ai_search.dart';
import '../../services/tips/tip.dart';

/// The pages the tips open, out of other parts of the app.
class TipPages {
  const TipPages({
    required this.mergedChats,
    required this.widgets,
    required this.appLock,
    required this.models,
    required this.pro,
  });

  final WidgetBuilder mergedChats;
  final WidgetBuilder widgets;
  final WidgetBuilder appLock;

  /// Where a model is downloaded, for a feature that is paid for.
  final WidgetBuilder models;
  final WidgetBuilder pro;
}

/// Bound in `main.dart`.
final tipPagesProvider = Provider<TipPages>(
  (ref) => throw UnimplementedError('bound in main.dart'),
);

/// Opens the page [tip]'s feature is set up on. Nothing for one without.
void openTipPage(
  BuildContext context,
  WidgetRef ref,
  Tip tip, {
  required bool costsPro,
}) {
  // Sennit AI has the model; all that is missing is the answer to its
  // question.
  if (tip == Tip.searchByMeaning &&
      (ref.read(searchByMeaningAsksProvider) ||
          ref.read(searchByMeaningOffProvider))) {
    unawaited(askSearchByMeaning(context));
    return;
  }
  final pages = ref.read(tipPagesProvider);
  final page = switch (tip) {
    Tip.mergedChats => pages.mergedChats,
    Tip.widgets => pages.widgets,
    Tip.appLock => pages.appLock,
    Tip.voiceAsText ||
    Tip.searchByMeaning => costsPro ? pages.pro : pages.models,
    _ => null,
  };
  if (page == null) return;
  unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: page)));
}
