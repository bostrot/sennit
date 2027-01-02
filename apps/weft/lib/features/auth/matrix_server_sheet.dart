import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/show_more.dart';

import 'login_screen.dart' show kDefaultHomeserver;

/// Where the explainer sends someone who wants to run a server of their own.
abstract final class MatrixServerLinks {
  /// Sennit's own server, bridges included, in one Docker Compose file.
  static final sennit = Uri.parse(
    'https://github.com/bostrot/sennit/blob/main/tooling/selfhost/README.md',
  );
  static final servers = Uri.parse('https://matrix.org/ecosystem/servers/');
  static final synapse = Uri.parse(
    'https://element-hq.github.io/synapse/latest/setup/installation.html',
  );
  static final continuwuity = Uri.parse('https://continuwuity.org/');
  static final ansible = Uri.parse(
    'https://github.com/spantaleev/matrix-docker-ansible-deploy',
  );
  static final bridges = Uri.parse('https://matrix.org/ecosystem/bridges/');

  /// The terms for [kDefaultHomeserver]: free, without guarantees, and not
  /// part of any purchase.
  static final communityTerms = Uri.parse(
    'https://erictrenkel.com/apps/sennit/terms.html#community-server',
  );

  /// What [kDefaultHomeserver] and its bridges store, and who can see it.
  static final communityPrivacy = Uri.parse(
    'https://erictrenkel.com/apps/sennit/privacy.html#public-server',
  );
}

/// Whether [userId] is an account on [kDefaultHomeserver].
bool isCommunityServerUser(String? userId) =>
    userId != null &&
    userId.toLowerCase().endsWith(':${kDefaultHomeserver.toLowerCase()}');

Future<void> _openLink(BuildContext context, Uri uri) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final failed = context.l10n.chatLinkNoHandler;
  var opened = false;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Exception {
    opened = false;
  }
  if (!opened) messenger?.showSnackBar(SnackBar(content: Text(failed)));
}

/// The terms for [kDefaultHomeserver], in the browser.
Future<void> openCommunityTerms(BuildContext context) =>
    _openLink(context, MatrixServerLinks.communityTerms);

/// Who runs the server, who can read what on it and what it keeps, in full:
/// behind every place that says it in one sentence.
Future<void> showServerPrivacySheet(
  BuildContext context, {
  required bool community,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.xl,
        0,
        WeftSpace.xl,
        WeftSpace.xl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.l10n.loginPrivacy,
            style: context.text.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: WeftSpace.md),
          if (community) ...[
            const CommunityServerNote(),
            const SizedBox(height: WeftSpace.xs),
          ],
          BridgePrivacyNote(community: community),
          const SizedBox(height: WeftSpace.lg),
          Text(
            context.l10n.loginFooter,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ],
      ),
    ),
  ),
);

/// One line under [kDefaultHomeserver] wherever it is offered: it is a free
/// community server with no guarantees, and the link says the rest.
///
/// The sign-in pages stay without it by the owner's choice; there it is one
/// tap away, in the sheets behind the server's name and "Privacy".
class CommunityServerNote extends StatelessWidget {
  const CommunityServerNote({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      children: [
        Expanded(
          child: Text(
            l10n.communityServerNote(kDefaultHomeserver),
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ),
        TextButton(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            textStyle: context.text.bodySmall,
          ),
          onPressed: () => _openLink(context, MatrixServerLinks.communityTerms),
          child: Text(l10n.communityServerTerms),
        ),
      ],
    );
  }
}

/// Who can read bridged chats: a bridge decrypts what it relays, so whoever
/// runs the server it sits on could read those chats.
///
/// [community] says it about [kDefaultHomeserver], where that is us, with a
/// link to what the privacy policy says we store; otherwise it is said about
/// the user's own server. The wording stays within the privacy policy: we use
/// bridged messages only to deliver them, and never claim we cannot read them.
/// On the community server it also says that media there is not kept forever.
class BridgePrivacyNote extends StatelessWidget {
  const BridgePrivacyNote({super.key, required this.community});

  final bool community;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final style = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
      height: 1.4,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          community ? l10n.bridgePrivacyCommunity : l10n.bridgePrivacyOwn,
          style: style,
        ),
        if (community)
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              textStyle: context.text.bodySmall,
            ),
            onPressed: () =>
                _openLink(context, MatrixServerLinks.communityPrivacy),
            child: Text(l10n.bridgePrivacyLearnMore),
          ),
        if (community) ...[
          const SizedBox(height: WeftSpace.sm),
          ShortText(
            l10n.communityMediaNote,
            more: l10n.communityMediaNoteMore,
            style: style,
            label: (shown) => '${l10n.communityMediaNoteTitle}. $shown',
            frame: (words) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.communityMediaNoteTitle,
                  style: style?.copyWith(fontWeight: FontWeight.w600),
                ),
                words,
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// "What is a Matrix server?" — the small way into [showMatrixServerSheet].
///
/// The server field is the first thing a new install asks for, and the word
/// "server" is where someone who has only ever used WhatsApp stops. The answer
/// sits one tap away rather than on the page, so the form stays a form.
class MatrixServerInfoButton extends StatelessWidget {
  const MatrixServerInfoButton({super.key, this.onUseDefault});

  /// Passed on to the sheet; see [showMatrixServerSheet].
  final VoidCallback? onUseDefault;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        textStyle: context.text.bodySmall,
      ),
      onPressed: () =>
          showMatrixServerSheet(context, onUseDefault: onUseDefault),
      icon: const Icon(Icons.help_outline_rounded, size: 16),
      label: Text(context.l10n.matrixInfoButton),
    );
  }
}

/// Explains what a homeserver is and the two ways to get one: ours, or one's
/// own.
///
/// [onUseDefault], when given, puts a button under [kDefaultHomeserver] that
/// picks it and closes the sheet. Where there is nothing left to pick,
/// after sign-in, it is left out and the sheet only explains.
Future<void> showMatrixServerSheet(
  BuildContext context, {
  VoidCallback? onUseDefault,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => MatrixServerSheet(onUseDefault: onUseDefault),
  );
}

class MatrixServerSheet extends StatelessWidget {
  const MatrixServerSheet({super.key, this.onUseDefault});

  final VoidCallback? onUseDefault;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final body = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
      height: 1.4,
    );
    final heading = context.text.titleSmall?.copyWith(
      fontWeight: FontWeight.w600,
    );

    Widget link(String label, Uri uri) => ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      visualDensity: VisualDensity.compact,
      leading: const Icon(Icons.open_in_new_rounded, size: 18),
      title: Text(label),
      onTap: () => _openLink(context, uri),
    );

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.xl,
          0,
          WeftSpace.xl,
          WeftSpace.xl,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.matrixInfoButton,
              style: context.text.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            ShortText(
              l10n.matrixInfoBody,
              more: l10n.matrixInfoMore,
              style: body,
              below: WeftSpace.xl,
            ),
            Text(l10n.matrixInfoPublicTitle, style: heading),
            const SizedBox(height: WeftSpace.xs),
            Text(l10n.matrixInfoPublicBody(kDefaultHomeserver), style: body),
            const SizedBox(height: WeftSpace.xs),
            const CommunityServerNote(),
            const SizedBox(height: WeftSpace.xs),
            const BridgePrivacyNote(community: true),
            if (onUseDefault case final use?) ...[
              const SizedBox(height: WeftSpace.md),
              FilledButton.tonal(
                onPressed: () {
                  Navigator.of(context).pop();
                  use();
                },
                child: Text(l10n.matrixInfoUseServer(kDefaultHomeserver)),
              ),
            ],

            const SizedBox(height: WeftSpace.xl),
            Text(l10n.matrixInfoSelfHostTitle, style: heading),
            const SizedBox(height: WeftSpace.xs),
            Text(l10n.matrixInfoSelfHostBody, style: body),
            link(l10n.matrixInfoLinkSennit, MatrixServerLinks.sennit),
            link(l10n.matrixInfoLinkServers, MatrixServerLinks.servers),
            link(l10n.matrixInfoLinkSynapse, MatrixServerLinks.synapse),
            link(
              l10n.matrixInfoLinkContinuwuity,
              MatrixServerLinks.continuwuity,
            ),
            link(l10n.matrixInfoLinkAnsible, MatrixServerLinks.ansible),
            const SizedBox(height: WeftSpace.xs),
            const BridgePrivacyNote(community: false),

            const SizedBox(height: WeftSpace.lg),
            Text(l10n.matrixInfoBridgesTitle, style: heading),
            const SizedBox(height: WeftSpace.xs),
            Text(l10n.matrixInfoBridgesBody, style: body),
            link(l10n.matrixInfoLinkBridges, MatrixServerLinks.bridges),
          ],
        ),
      ),
    );
  }
}
