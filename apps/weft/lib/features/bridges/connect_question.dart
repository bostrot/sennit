import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart' show announce;
import '../../app/attention_providers.dart';
import '../../app/first_steps.dart' show runsOnPhone;
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../app/usage_stats_providers.dart';
import '../../services/analytics/usage_stats.dart';
import '../../services/tips/connect_question_log.dart';
import 'bridge_guides.dart';
import 'sign_in_way_screen.dart';

/// Whether to ask now what stopped the person from connecting [network], who
/// has just come back without a connection. Takes the turn when it says yes.
///
/// Only for somebody with an earlier yes to usage statistics: for anybody else nothing is
/// asked and nothing is written down.
bool takeConnectQuestion(
  BuildContext context,
  WidgetRef ref,
  ChatNetwork network, {
  required bool connected,
}) {
  if (connected ||
      network == ChatNetwork.unknown ||
      !ref.read(usageStatsProvider).asksWhatStopped ||
      ref.read(connectedNetworksProvider).contains(network) ||
      // They have gone on to something else.
      !(ModalRoute.isCurrentOf(context) ?? true)) {
    return false;
  }
  final log = ConnectQuestionLog(
    ref.read(storesProvider).settings,
    ref.read(clockProvider),
  );
  if (!log.free(network)) return false;
  log.asked(network);
  // The tips wait after it, as after any other question.
  ref.read(attentionLogProvider)?.touch();
  return true;
}

/// "What stopped you?", under the messenger that was not connected: four
/// answers and "Skip". Once answered, the answer stays with the way on that
/// goes with it, where there is one.
class ConnectQuestion extends ConsumerStatefulWidget {
  const ConnectQuestion({
    super.key,
    required this.network,
    required this.onRetry,
    required this.onPrivacy,
    required this.onClose,
  });

  final ChatNetwork network;

  /// Opens the sign-in again.
  final VoidCallback onRetry;

  /// Says who can read the chats.
  final VoidCallback onPrivacy;

  /// Skipped, or done with.
  final VoidCallback onClose;

  @override
  ConsumerState<ConnectQuestion> createState() => _ConnectQuestionState();
}

class _ConnectQuestionState extends ConsumerState<ConnectQuestion> {
  ConnectObstacle? _answer;

  /// Under the last row of the screen it would be asked out of sight.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final edge in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        unawaited(Scrollable.ensureVisible(context, alignmentPolicy: edge));
      }
    });
  }

  void _pick(ConnectObstacle answer) {
    ref.read(usageStatsProvider).connectStopped(widget.network, answer);
    announce(context, context.l10n.connectStoppedThanks);
    setState(() => _answer = answer);
  }

  String _label(ConnectObstacle answer) => switch (answer) {
    ConnectObstacle.missing => context.l10n.connectStoppedMissing,
    ConnectObstacle.code => context.l10n.connectStoppedCode,
    ConnectObstacle.error => context.l10n.connectStoppedError,
    ConnectObstacle.trust => context.l10n.connectStoppedTrust,
  };

  /// The pictures of where to tap in the messenger's own app, where there are
  /// any for the way in that leads here.
  VoidCallback? get _showWay {
    final type = leadingDisplayType(widget.network, onPhone: runsOnPhone);
    if (type == null) return null;
    final iphone =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS;
    if (signInWay(context.l10n, widget.network, type, iphone: iphone) == null) {
      return null;
    }
    return () => unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SignInWayScreen(
            network: widget.network,
            displayType: type,
            iphone: iphone,
          ),
        ),
      ),
    );
  }

  (String, VoidCallback)? _help(ConnectObstacle answer) {
    final l10n = context.l10n;
    final way = switch (_showWay) {
      final open? => (l10n.connectShowWay, open),
      null => null,
    };
    final again = (l10n.settingsTryAgain, widget.onRetry);
    return switch (answer) {
      ConnectObstacle.missing => way,
      ConnectObstacle.code => way ?? again,
      ConnectObstacle.error => again,
      ConnectObstacle.trust => (l10n.bridgePrivacyLearnMore, widget.onPrivacy),
    };
  }

  @override
  Widget build(BuildContext context) {
    // Switched off meanwhile: then there is nobody to answer to.
    if (!ref.watch(asksWhatStoppedProvider)) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.symmetric(
        horizontal: WeftSpace.md,
        vertical: WeftSpace.sm,
      ),
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.md,
        WeftSpace.md,
        WeftSpace.md,
        WeftSpace.xs,
      ),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerHigh,
        borderRadius: WeftRadius.allMd,
      ),
      child: switch (_answer) {
        null => _question(context),
        final answer => _answered(context, answer),
      },
    );
  }

  Widget _title(BuildContext context, String text) => Text(
    text,
    style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
  );

  Widget _question(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          liveRegion: true,
          child: _title(context, l10n.connectStoppedTitle),
        ),
        const SizedBox(height: WeftSpace.sm),
        for (final answer in ConnectObstacle.values)
          Padding(
            padding: const EdgeInsets.only(bottom: WeftSpace.sm),
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, kMinInteractiveDimension),
                padding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.md,
                  vertical: WeftSpace.sm,
                ),
                alignment: AlignmentDirectional.centerStart,
                shape: const RoundedRectangleBorder(
                  borderRadius: WeftRadius.allMd,
                ),
              ),
              onPressed: () => _pick(answer),
              child: Text(_label(answer), textAlign: TextAlign.start),
            ),
          ),
        Text(
          l10n.connectStoppedNote(widget.network.label),
          style: context.text.bodySmall?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            onPressed: widget.onClose,
            child: Text(l10n.commonSkip),
          ),
        ),
      ],
    );
  }

  Widget _answered(BuildContext context, ConnectObstacle answer) {
    final help = _help(answer);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _title(context, context.l10n.connectStoppedThanks),
              const SizedBox(height: WeftSpace.xs),
              Text(_label(answer), style: context.text.bodyMedium),
              if (help case (final label, final open))
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsetsDirectional.only(
                      end: WeftSpace.md,
                    ),
                    alignment: AlignmentDirectional.centerStart,
                  ),
                  onPressed: open,
                  child: Text(label),
                ),
            ],
          ),
        ),
        IconButton(
          onPressed: widget.onClose,
          tooltip: context.l10n.commonClose,
          color: context.colors.onSurfaceVariant,
          icon: const Icon(Icons.close_rounded, size: 20),
        ),
      ],
    );
  }
}
