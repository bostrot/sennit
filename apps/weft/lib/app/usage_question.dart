import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';

import 'localisation.dart';

/// Where the privacy policy says what usage statistics contain.
final Uri kUsageStatsPolicy = Uri.parse(
  'https://erictrenkel.com/apps/sennit/privacy.html#analytics',
);

/// Opens [kUsageStatsPolicy].
void openUsageStatsPolicy() => unawaited(
  launchUrl(kUsageStatsPolicy, mode: LaunchMode.externalApplication),
);

/// The two answers to whether Sennit may count this device, in the first start
/// and in the dialog over the chat list. Of equal weight, so neither looks
/// like the one expected: side by side, or one above the other where a word
/// would not fit.
class UsageAnswers extends StatelessWidget {
  const UsageAnswers({
    super.key,
    required this.margins,
    required this.onAnswer,
  });

  /// What the window's width loses on the way to the buttons.
  final double margins;

  final void Function({required bool allowed}) onAnswer;

  /// Left and right of a button's words.
  static const double _padding = 24;

  bool _fits(BuildContext context, List<String> labels) {
    var widest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: context.text.labelLarge),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      widest = max(widest, painter.width);
      painter.dispose();
    }
    return 2 * (widest + 2 * _padding) + WeftSpace.sm <=
        MediaQuery.sizeOf(context).width - margins;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget answer(String label, {required bool allowed}) => FilledButton.tonal(
      onPressed: () => onAnswer(allowed: allowed),
      child: Text(label, textAlign: TextAlign.center),
    );
    final no = answer(l10n.usageStatsConsentDecline, allowed: false);
    final yes = answer(l10n.usageStatsConsentAllow, allowed: true);
    return _fits(context, [
          l10n.usageStatsConsentDecline,
          l10n.usageStatsConsentAllow,
        ])
        ? Row(
            children: [
              Expanded(child: no),
              const SizedBox(width: WeftSpace.sm),
              Expanded(child: yes),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              no,
              const SizedBox(height: WeftSpace.sm),
              yes,
            ],
          );
  }
}
