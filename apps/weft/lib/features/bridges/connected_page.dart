import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/first_start_page.dart';
import '../../app/localisation.dart';

/// The end of a sign-in: the messenger is connected, and what may follow.
class ConnectedPage extends StatelessWidget {
  const ConnectedPage({
    super.key,
    required this.network,
    required this.body,
    required this.onClose,
    this.closeLabel,
    this.onQuiet,
    this.quietLeads = false,
  });

  final ChatNetwork network;
  final String body;
  final VoidCallback onClose;

  /// "Done" when null.
  final String? closeLabel;

  /// Opens the steps that silence the messenger's own app but for its calls;
  /// null where there is nothing to silence.
  final VoidCallback? onQuiet;

  /// Whether [onQuiet] is the next thing to do rather than one more line: the
  /// first time it is offered.
  final bool quietLeads;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final close = Text(closeLabel ?? l10n.commonDone);
    return FirstStartPage(
      onBack: onClose,
      actions: [
        if (onQuiet != null && quietLeads) ...[
          FilledButton(
            onPressed: onQuiet,
            child: Text(l10n.connectQuietAction),
          ),
          TextButton(onPressed: onClose, child: close),
        ] else
          FilledButton(onPressed: onClose, child: close),
      ],
      children: [
        const SizedBox(height: WeftSpace.xl),
        // Live, because the step before it was "waiting for something you
        // cannot see", and this is that something having happened.
        Semantics(
          liveRegion: true,
          child: Column(
            children: [
              ExcludeSemantics(child: _ConnectedGlyph(network)),
              const SizedBox(height: WeftSpace.xl),
              Text(
                l10n.bridgeFlowConnected(network.label),
                style: context.text.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: WeftSpace.sm),
              Text(
                body,
                textAlign: TextAlign.center,
                style: context.text.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
        if (onQuiet case final onQuiet?) ...[
          const SizedBox(height: WeftSpace.xl),
          _QuietCard(
            title: l10n.connectQuietTitle,
            body: l10n.connectQuietBody(network.label),
            // The button below does it already.
            onTap: quietLeads ? null : onQuiet,
          ),
        ],
        const SizedBox(height: WeftSpace.sm),
      ],
    );
  }
}

class _ConnectedGlyph extends StatelessWidget {
  const _ConnectedGlyph(this.network);

  final ChatNetwork network;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      NetworkGlyph(network: network, size: 88, semanticsLabel: ''),
      PositionedDirectional(
        end: -12,
        bottom: -10,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: context.theme.scaffoldBackgroundColor,
            shape: BoxShape.circle,
          ),
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Icon(
              Icons.check_circle_rounded,
              size: 34,
              color: context.palette.online,
            ),
          ),
        ),
      ),
    ],
  );
}

class _QuietCard extends StatelessWidget {
  const _QuietCard({required this.title, required this.body, this.onTap});

  final String title;
  final String body;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      padding: const EdgeInsets.all(WeftSpace.lg),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerLow,
        borderRadius: WeftRadius.allLg,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GuideTile.icon(Icons.notifications_off_rounded),
          const SizedBox(width: WeftSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: context.text.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: WeftSpace.xxs),
                Text(
                  body,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          if (onTap != null)
            WeftMirroredIcon(
              Icons.chevron_right_rounded,
              size: 20,
              color: context.colors.onSurfaceVariant,
            ),
        ],
      ),
    );
    if (onTap == null) return MergeSemantics(child: card);
    return WeftFocusable(
      onTap: onTap,
      label: semanticsSentence([title, body]),
      borderRadius: WeftRadius.allLg,
      child: card,
    );
  }
}
