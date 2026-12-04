import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';

/// Says, above the composer, that the network this chat sends on is signed
/// out, with the one thing that fixes it.
///
/// A signed-out bridge still lets messages onto the server, and they go no
/// further; without this the conversation looks fine and every reply quietly
/// goes nowhere. Renders nothing when [network] is null.
class NetworkDisconnectedBanner extends StatelessWidget {
  const NetworkDisconnectedBanner({
    super.key,
    required this.network,
    required this.onReconnect,
  });

  /// The network's name, or null while it is connected.
  final String? network;

  /// Opens the bridge's sign-in for the account it lost.
  final VoidCallback onReconnect;

  @override
  Widget build(BuildContext context) {
    final network = this.network;
    if (network == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final message = l10n.chatNetworkDisconnected(network);
    final foreground = context.colors.onErrorContainer;
    // A live region: the strip appearing is the news, and someone already in
    // the composer gets no other sign their replies have stopped arriving.
    return Semantics(
      liveRegion: true,
      container: true,
      explicitChildNodes: true,
      label: message,
      child: Material(
        color: context.colors.errorContainer,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(
            start: WeftSpace.lg,
            end: WeftSpace.sm,
            top: WeftSpace.xs,
            bottom: WeftSpace.xs,
          ),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.link_off_rounded,
                  size: 20,
                  color: foreground,
                ),
              ),
              const SizedBox(width: WeftSpace.md),
              Expanded(
                child: ExcludeSemantics(
                  child: Text(
                    message,
                    style: context.text.bodySmall?.copyWith(color: foreground),
                  ),
                ),
              ),
              const SizedBox(width: WeftSpace.sm),
              // "Reconnect" alone has no object once read out of the strip.
              Semantics(
                label: l10n.chatNetworkReconnect(network),
                button: true,
                excludeSemantics: true,
                onTap: onReconnect,
                child: TextButton(
                  onPressed: onReconnect,
                  style: TextButton.styleFrom(foregroundColor: foreground),
                  child: Text(l10n.bridgesReconnect),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
