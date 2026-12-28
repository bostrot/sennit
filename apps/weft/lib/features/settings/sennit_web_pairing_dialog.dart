import 'dart:async';

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_remote/weft_remote.dart' show NumberPairing;

import '../../app/localisation.dart';
import '../../services/web/sennit_web_server.dart' show PairingPrompt;
import '../../app/secret_on_screen.dart';

/// Asks whether to connect a browser that pressed "Connect" on this
/// device's Sennit Web page: the user picks the number that browser shows.
///
/// Closes by itself when the browser leaves or the time is up.
Future<void> showSennitWebPairingDialog(
  BuildContext context,
  PairingPrompt prompt,
) async {
  final chosen = await showDialog<int>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (_) => SennitWebPairingDialog(prompt: prompt),
  );
  prompt.choose(chosen);
}

class SennitWebPairingDialog extends StatefulWidget {
  const SennitWebPairingDialog({super.key, required this.prompt});

  final PairingPrompt prompt;

  /// Not one of the codes: what "None of these" answers.
  static const int none = -1;

  /// The numbers cannot be selected at first: the dialog comes up by itself,
  /// maybe under a finger that was about to tap something else.
  static const Duration settling = Duration(milliseconds: 700);

  @override
  State<SennitWebPairingDialog> createState() => _SennitWebPairingDialogState();
}

class _SennitWebPairingDialogState extends State<SennitWebPairingDialog> {
  bool _isSettled = false;
  late final Timer _settling;

  @override
  void dispose() {
    _settling.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _settling = Timer(SennitWebPairingDialog.settling, () {
      setState(() => _isSettled = true);
    });
    // The browser left or the time ran out: nothing left to answer.
    unawaited(
      widget.prompt.gone.then((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route == null || !route.isActive) return;
        if (route.isCurrent) {
          Navigator.of(context).pop();
        } else {
          Navigator.of(context).removeRoute(route);
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prompt = widget.prompt;
    const none = SennitWebPairingDialog.none;
    final l10n = context.l10n;
    final name = prompt.browserName.isEmpty
        ? l10n.sennitWebPairPromptUnknown
        : prompt.browserName;
    return SecretOnScreen(
      child: AlertDialog(
        icon: const Icon(Icons.phonelink_lock_rounded),
        title: Text(l10n.sennitWebPairPromptTitle),
        content: SizedBox(
          width: 320,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.sennitWebPairPromptBody(name)),
                if (prompt.address case final address?) ...[
                  const SizedBox(height: WeftSpace.xs),
                  Text(
                    address,
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: WeftSpace.lg),
                for (final code in prompt.choices) ...[
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                    onPressed: _isSettled
                        ? () => Navigator.of(context).pop(code)
                        : null,
                    child: Text(
                      NumberPairing.format(code),
                      style: context.text.titleLarge?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        letterSpacing: 2,
                      ),
                    ),
                  ),
                  const SizedBox(height: WeftSpace.sm),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(none),
            child: Text(l10n.sennitWebPairPromptNone),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.sennitWebPairPromptDecline),
          ),
        ],
      ),
    );
  }
}
