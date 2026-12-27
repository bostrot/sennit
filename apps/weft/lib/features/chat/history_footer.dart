import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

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
  const HistoryFooter({
    super.key,
    required this.state,
    required this.onLoad,
    this.retrying = false,
  });

  final HistoryState state;

  /// Whether what loads is what failed before. The top then keeps its height,
  /// and the messages under it their place.
  final bool retrying;
  final VoidCallback onLoad;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.all(WeftSpace.md),
      child: Center(
        child: switch (state) {
          HistoryState.loading when retrying => _TryAgain(
            l10n.chatOlderFailed,
            loading: true,
            onLoad: onLoad,
          ),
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
          HistoryState.failed => _TryAgain(
            l10n.chatOlderFailed,
            onLoad: onLoad,
          ),
          HistoryState.beginning => _HistoryLine(
            l10n.chatBeginningOfConversation,
          ),
          HistoryState.bridgedBeginning => _HistoryLine(
            l10n.chatBeginningBridged,
          ),
        },
      ),
    );
  }
}

/// Where messages of one network are missing between the others: the server
/// would not give them, and asking again a few times did not help.
class HistoryHoleLine extends StatelessWidget {
  const HistoryHoleLine({
    super.key,
    required this.network,
    required this.loading,
    required this.onLoad,
  });

  final ChatNetwork network;

  /// Whether they are being asked for.
  final bool loading;
  final VoidCallback onLoad;

  /// The holes of [holes] between [message] and [older], the next one up. One
  /// further up than everything shown is what the top of the chat says.
  static Iterable<TimelineHole> between(
    List<TimelineHole> holes,
    WeftMessage message,
    WeftMessage? older,
  ) => holes.where((hole) {
    final at = hole.at;
    return at != null &&
        older != null &&
        !message.timestamp.isBefore(at) &&
        older.timestamp.isBefore(at);
  });

  /// Those of [holes] under [newest], the last message of the chat.
  static Iterable<TimelineHole> below(
    List<TimelineHole> holes,
    WeftMessage newest,
  ) => holes.where((hole) => hole.at?.isAfter(newest.timestamp) ?? true);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: WeftSpace.xs),
        child: _TryAgain(
          l10n.chatMessagesMissing(network.label),
          loading: loading,
          onLoad: onLoad,
        ),
      ),
    );
  }
}

/// What is wrong, over the button that tries again.
class _TryAgain extends StatelessWidget {
  const _TryAgain(this.text, {required this.onLoad, this.loading = false});

  final String text;
  final bool loading;
  final VoidCallback onLoad;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _HistoryLine(text),
        // The same button, so that nothing moves while it works, but said as
        // what it is then.
        Semantics(
          liveRegion: loading,
          label: loading ? l10n.chatLoadingOlder : null,
          excludeSemantics: loading,
          child: TextButton.icon(
            onPressed: loading ? null : onLoad,
            icon: loading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded, size: 16),
            label: Text(l10n.settingsTryAgain),
          ),
        ),
      ],
    );
  }
}

class _HistoryLine extends StatelessWidget {
  const _HistoryLine(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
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
