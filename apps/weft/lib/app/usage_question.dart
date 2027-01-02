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

/// The two answers to whether Sennit may count its use, in the first start
/// and in the dialog over the chat list. Of equal weight, so neither looks
/// like the one expected: of one size, side by side, or one above the other
/// where a word would not fit.
///
/// They take no tap until they have been there for a moment. A second tap
/// meant for what was in their place before would answer a question nobody has
/// read.
class UsageAnswers extends StatefulWidget {
  const UsageAnswers({super.key, required this.onAnswer});

  final void Function({required bool allowed}) onAnswer;

  /// How long that is: half a second, once the page or the dialog has faded
  /// in.
  static const Duration rest = Duration(milliseconds: 800);

  @override
  State<UsageAnswers> createState() => _UsageAnswersState();
}

class _UsageAnswersState extends State<UsageAnswers> {
  /// Left and right of a button's words.
  static const double _padding = 24;

  bool _resting = true;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(UsageAnswers.rest, () => setState(() => _resting = false));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  bool _fits(BuildContext context, List<String> labels, double room) {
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
    return 2 * (widest + 2 * _padding) + WeftSpace.sm <= room;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final labels = [l10n.usageStatsConsentDecline, l10n.usageStatsConsentAllow];
    Widget answer(String label, {required bool allowed}) => Expanded(
      child: FilledButton.tonal(
        onPressed: () => widget.onAnswer(allowed: allowed),
        child: Text(label, textAlign: TextAlign.center),
      ),
    );
    return IgnorePointer(
      ignoring: _resting,
      child: LayoutBuilder(
        builder: (context, box) {
          final beside = _fits(context, labels, box.maxWidth);
          // Both as high as the higher of the two.
          return IntrinsicHeight(
            child: Flex(
              direction: beside ? Axis.horizontal : Axis.vertical,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                answer(labels.first, allowed: false),
                const SizedBox.square(dimension: WeftSpace.sm),
                answer(labels.last, allowed: true),
              ],
            ),
          );
        },
      ),
    );
  }
}
