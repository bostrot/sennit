import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';

/// Where reading back stands.
enum HistoryState {
  /// A page is on its way.
  loading,

  /// There is more, and nothing is loading it.
  more,

  /// The last page did not come, or one of the chat's rooms gives none out.
  failed,

  /// The first message is there.
  beginning,

  /// The first message Sennit has is there. The network's own app can have
  /// older ones: a bridge brings what the network gave it when it was
  /// connected, and asking again brings no more.
  bridgedBeginning,
}

/// The top of a conversation: what is above the oldest message shown.
///
/// Older messages load by themselves as the reader nears them, so the button
/// is only for when that did not happen.
class HistoryFooter extends StatelessWidget {
  const HistoryFooter({super.key, required this.state, required this.onLoad});

  final HistoryState state;
  final VoidCallback onLoad;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.all(WeftSpace.md),
      child: Center(
        child: switch (state) {
          // A live region: the spinner replaces the button the reader just
          // pressed, and without it the button simply disappears from under
          // them with nothing said.
          HistoryState.loading => Padding(
            padding: const EdgeInsets.all(WeftSpace.xs),
            child: Semantics(
              liveRegion: true,
              label: l10n.chatLoadingOlder,
              excludeSemantics: true,
              child: const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
          HistoryState.more => TextButton.icon(
            onPressed: onLoad,
            icon: const Icon(Icons.history_rounded, size: 16),
            label: Text(l10n.chatLoadOlder),
          ),
          HistoryState.failed => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _line(context, l10n.chatOlderFailed),
              TextButton.icon(
                onPressed: onLoad,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: Text(l10n.settingsTryAgain),
              ),
            ],
          ),
          HistoryState.beginning => _line(
            context,
            l10n.chatBeginningOfConversation,
          ),
          HistoryState.bridgedBeginning => _line(
            context,
            l10n.chatBeginningBridged,
          ),
        },
      ),
    );
  }

  Widget _line(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.all(WeftSpace.xs),
    child: Semantics(
      liveRegion: true,
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: context.text.labelSmall?.copyWith(
          color: context.colors.onSurfaceVariant,
        ),
      ),
    ),
  );
}
