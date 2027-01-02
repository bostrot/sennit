import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../components/qr_card.dart';

/// The bridged SimpleX profile's address, to hand out.
///
/// SimpleX has no user names or numbers: the only way anyone reaches the
/// profile the bridge created is this link (or its QR code). The bridge
/// reports it as the login's username, and this is where it is shown again
/// after sign-in.
Future<void> showSimplexAddressSheet(BuildContext context, String address) {
  return showWeftPanel<void>(
    context: context,
    showDragHandle: true,
    width: 420,
    builder: (sheet) => SimplexAddressView(address: address),
  );
}

class SimplexAddressView extends StatelessWidget {
  const SimplexAddressView({super.key, required this.address});

  final String address;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.lg,
          WeftSpace.sm,
          WeftSpace.lg,
          WeftSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                l10n.simplexAddressTitle,
                textAlign: TextAlign.center,
                style: context.text.titleMedium,
              ),
            ),
            const SizedBox(height: WeftSpace.sm),
            Text(
              l10n.simplexAddressBody,
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: WeftSpace.lg),
            Center(
              child: QrCard.data(
                address,
                size: 220,
                semanticsLabel: l10n.simplexAddressQrLabel,
                secret: false,
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            SelectableText(
              address,
              textAlign: TextAlign.center,
              maxLines: 3,
              style: context.text.bodySmall?.copyWith(
                fontFamily: 'monospace',
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: WeftSpace.sm,
              children: [
                OutlinedButton.icon(
                  onPressed: () {
                    unawaited(Clipboard.setData(ClipboardData(text: address)));
                    showWeftMessage(context, l10n.simplexAddressCopied);
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: Text(l10n.commonCopy),
                ),
                Builder(
                  builder: (button) => FilledButton.tonalIcon(
                    onPressed: () => unawaited(_share(button, address)),
                    icon: const Icon(Icons.ios_share_rounded, size: 18),
                    label: Text(l10n.commonShare),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static Future<void> _share(BuildContext context, String address) async {
    final box = context.findRenderObject() as RenderBox?;
    final origin = box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    await SharePlus.instance.share(
      ShareParams(text: address, sharePositionOrigin: origin),
    );
  }
}

/// "Experimental" next to a network's name.
class ExperimentalTag extends StatelessWidget {
  const ExperimentalTag({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: context.colors.tertiaryContainer,
        borderRadius: WeftRadius.allSm,
      ),
      child: Text(
        context.l10n.networkExperimental,
        style: context.text.labelSmall?.copyWith(
          color: context.colors.onTertiaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
