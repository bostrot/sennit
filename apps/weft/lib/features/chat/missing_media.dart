/// What stands in for a picture or file the server no longer has.
library;

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/media_recovery.dart';

/// What happened, in one short line.
String missingMediaText(
  AppL10n l10n,
  MediaRecoveryPhase phase,
  ChatNetwork network,
) => switch (phase) {
  MediaRecoveryPhase.checking ||
  MediaRecoveryPhase.ready => l10n.attachmentLoading,
  MediaRecoveryPhase.offered ||
  MediaRecoveryPhase.unavailable => l10n.attachmentMissing,
  MediaRecoveryPhase.loading => l10n.attachmentLoadingFrom(network.label),
  MediaRecoveryPhase.later => l10n.attachmentRecoverLater,
  MediaRecoveryPhase.noAnswer => l10n.attachmentPhoneNoAnswer,
  MediaRecoveryPhase.failed => l10n.attachmentRecoverFailed(network.label),
  MediaRecoveryPhase.gone => l10n.attachmentGoneFrom(network.label),
};

/// What a tap does, or null when it does nothing.
String? missingMediaAction(
  AppL10n l10n,
  MediaRecoveryPhase phase,
  ChatNetwork network,
) => !phase.canLoad
    ? null
    : phase == MediaRecoveryPhase.offered
    ? l10n.attachmentLoadFrom(network.label)
    : l10n.commonRetry;

/// The calm stand-in inside a picture's box.
///
/// Draws only; the box around it is the tap target and says the same words to
/// a screen reader.
class MissingMediaView extends StatelessWidget {
  const MissingMediaView({
    super.key,
    required this.phase,
    required this.network,
    this.compact = false,
  });

  final MediaRecoveryPhase phase;
  final ChatNetwork network;

  /// Only a symbol, for a tile too small for words.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final muted = context.colors.onSurfaceVariant;
    final action = missingMediaAction(context.l10n, phase, network);
    final Widget symbol = phase.busy || phase == MediaRecoveryPhase.ready
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            phase.canLoad
                ? Icons.cloud_download_outlined
                : Icons.image_not_supported_outlined,
            color: muted,
          );
    if (compact ||
        phase == MediaRecoveryPhase.checking ||
        phase == MediaRecoveryPhase.ready) {
      return symbol;
    }
    // Shrinks rather than overflows: the box keeps the picture's shape, which
    // can be a flat one, and the words get longer with the text size.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Container(
        width: 204,
        padding: const EdgeInsets.all(WeftSpace.xs),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            symbol,
            const SizedBox(height: WeftSpace.xs),
            Text(
              missingMediaText(context.l10n, phase, network),
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(color: muted),
            ),
            if (action != null) ...[
              const SizedBox(height: WeftSpace.xxs),
              Text(
                action,
                textAlign: TextAlign.center,
                style: context.text.labelLarge?.copyWith(
                  color: context.colors.primary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
