import 'package:flutter/material.dart';
import 'package:simple_icons/simple_icons.dart';
import 'package:weft_domain/weft_domain.dart';

import '../theme.dart';
import '../tokens.dart';
import 'brand_marks.dart';
import 'weft_avatar.dart' show weftAvatarImage;

/// A network's mark: a rounded-square chip carrying its logo.
///
/// Logos come from Simple Icons, whose glyphs are CC0, so the rail is scannable
/// at a glance without vendoring anyone's trademarked art files. A network with
/// no icon in the set falls back to a lettermark rather than a blank chip.
///
/// A [bridge] Weft has no network for shows the bridge's own picture, or a
/// generic bridge glyph when it has none, under the bridge's own name.
class NetworkGlyph extends StatelessWidget {
  const NetworkGlyph({
    super.key,
    required this.network,
    this.size = 24,
    this.selected = false,
    this.showLabel = false,
    this.semanticsLabel,
    this.bridge,
    this.imageHeaders,
  });

  /// From one rail entry: its network, or the bridge it stands for.
  NetworkGlyph.entry(
    InboxNetwork entry, {
    Key? key,
    double size = 24,
    bool selected = false,
    String? semanticsLabel,
    Map<String, String>? imageHeaders,
  }) : this(
         key: key,
         network: entry.network,
         bridge: entry.bridge,
         size: size,
         selected: selected,
         semanticsLabel: semanticsLabel,
         imageHeaders: imageHeaders,
       );

  final ChatNetwork network;

  /// The bridge this chip stands for when Weft has no network for it.
  final BridgeIdentity? bridge;

  /// Sent with the request for [bridge]'s picture.
  final Map<String, String>? imageHeaders;
  final double size;
  final bool selected;
  final bool showLabel;

  /// Overrides what a reader hears, or silences the glyph when it is `''`.
  ///
  /// A glyph inside something that already names its network — a send chip
  /// saying "Send via WhatsApp", a bubble whose merged node lists the leg — is
  /// decoration, and repeating the name is noise rather than information.
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final color = palette.networkColor(network);
    // White on a harmonised brand colour is 1.9:1 for half the set on a light
    // theme; the ink that reads on this particular chip comes from the token
    // layer, which computed it against both ends of the gradient below.
    final ink = palette.networkInk;
    final radius = size * 0.32;
    final label = bridge?.name ?? network.label;
    final avatar = bridge?.avatarUrl;

    final chip = AnimatedContainer(
      duration: context.motion.fast,
      curve: context.motion.standard,
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [color, Color.lerp(color, Colors.black, 0.22)!],
        ),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: selected ? WeftShadow.glow(color) : null,
      ),
      alignment: Alignment.center,
      clipBehavior: avatar == null ? Clip.none : Clip.antiAlias,
      child: avatar != null
          // The bridge's own picture fills the chip; the generic glyph shows
          // while it loads and stays if it never does.
          ? Image(
              image: weftAvatarImage(avatar, headers: imageHeaders),
              width: size,
              height: size,
              fit: BoxFit.cover,
              frameBuilder: (context, child, frame, sync) =>
                  frame == null && !sync ? _genericBridge(ink) : child,
              errorBuilder: (context, error, stack) => _genericBridge(ink),
            )
          : network == ChatNetwork.kleinanzeigen
          ? KleinanzeigenMark(size: size * 0.58, color: ink)
          : network == ChatNetwork.linkedin
          // The square mark fills more of the chip than the open glyphs do.
          ? LinkedInMark(size: size * 0.5, color: ink)
          : network == ChatNetwork.slack
          ? SlackMark(size: size * 0.58, color: ink)
          : bridge != null
          ? _genericBridge(ink)
          : _brandIcon == null
          // A lettermark is a logo standing in for a logo, sized from the chip
          // that holds it — so like the avatar's initials it opts out of text
          // scaling rather than overflowing a container that cannot grow. The
          // network's name reaches a reader from the label, not from "Gc".
          ? MediaQuery.withNoTextScaling(
              child: Text(
                _initial,
                style: TextStyle(
                  // Two-character marks shrink to stay inside the chip.
                  fontSize: size * (_initial.length > 1 ? 0.36 : 0.5),
                  height: 1,
                  fontWeight: FontWeight.w700,
                  color: ink,
                  letterSpacing: -0.5,
                ),
              ),
            )
          : Icon(_brandIcon, size: size * 0.58, color: ink),
    );

    // The lettermark is the visible version of the problem this fixes: with no
    // semantics at all, a reader announced "Sm", "iM", "Gc" and "Mx" literally,
    // one character at a time. The network's *name* has always existed on the
    // enum — it was simply never reachable except through [showLabel], which
    // nothing in the app passes.
    if (!showLabel) {
      return Semantics(
        label: semanticsLabel ?? label,
        excludeSemantics: true,
        child: chip,
      );
    }

    return Semantics(
      label: semanticsLabel ?? label,
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          chip,
          const SizedBox(height: WeftSpace.xs),
          Text(
            label,
            style: context.text.labelSmall,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  /// What stands for a bridge without a picture: a radio mast for MeshCore,
  /// whose messages go over the air.
  Widget _genericBridge(Color ink) => Icon(
    bridge?.id == 'meshcore' ? Icons.cell_tower_rounded : _brandIcon,
    size: size * 0.58,
    color: ink,
  );

  /// The brand glyph, or null when Simple Icons has none for this network.
  IconData? get _brandIcon => switch (network) {
    ChatNetwork.whatsapp => SimpleIcons.whatsapp,
    ChatNetwork.signal => SimpleIcons.signal,
    ChatNetwork.telegram => SimpleIcons.telegram,
    ChatNetwork.instagram => SimpleIcons.instagram,
    ChatNetwork.messenger => SimpleIcons.messenger,
    ChatNetwork.discord => SimpleIcons.discord,
    ChatNetwork.imessage => SimpleIcons.imessage,
    ChatNetwork.googlechat => SimpleIcons.googlechat,
    ChatNetwork.gmessages => SimpleIcons.googlemessages,
    ChatNetwork.twitter => SimpleIcons.x,
    ChatNetwork.bluesky => SimpleIcons.bluesky,
    ChatNetwork.line => SimpleIcons.line,
    ChatNetwork.matrix => SimpleIcons.matrix,
    ChatNetwork.mattermost => SimpleIcons.mattermost,
    ChatNetwork.simplex => SimpleIcons.simplex,
    ChatNetwork.steam => SimpleIcons.steam,
    // SMS is no brand, so no brand glyph: the message bubble every phone's
    // texting app is drawn as. The lettermark "Sm" read as a typo.
    ChatNetwork.sms => Icons.sms_rounded,
    // A bridge Weft has no network for: generic, since the bridge could be
    // anything, and a bridge rather than a question mark, since it is one.
    ChatNetwork.unknown => Icons.hub_rounded,
    // Slack and LinkedIn asked to be removed from Simple Icons over trademark
    // policy: both draw the glyph Simple Icons used to ship, see [SlackMark]
    // and [LinkedInMark]. Kleinanzeigen has no glyph there either and draws
    // its own, see [KleinanzeigenMark].
    ChatNetwork.slack ||
    ChatNetwork.kleinanzeigen ||
    ChatNetwork.linkedin ||
    ChatNetwork.email => null,
  };

  /// Single letters read best at rail size, but several networks share a first
  /// letter — Signal/Slack, Instagram/iMessage, Telegram/Twitter — so those get
  /// a disambiguating second character rather than relying on colour alone.
  String get _initial => switch (network) {
    ChatNetwork.signal => 'S',
    ChatNetwork.slack => 'Sl',
    ChatNetwork.sms => 'Sm',
    ChatNetwork.instagram => 'Ig',
    ChatNetwork.imessage => 'iM',
    ChatNetwork.telegram => 'T',
    ChatNetwork.twitter => 'X',
    ChatNetwork.googlechat => 'Gc',
    ChatNetwork.gmessages => 'Gm',
    ChatNetwork.messenger => 'M',
    ChatNetwork.matrix => 'Mx',
    ChatNetwork.mattermost => 'Mm',
    ChatNetwork.kleinanzeigen => 'Ka',
    ChatNetwork.simplex => 'Sx',
    ChatNetwork.steam => 'St',
    ChatNetwork.whatsapp => 'W',
    ChatNetwork.discord => 'D',
    ChatNetwork.bluesky => 'B',
    ChatNetwork.line => 'L',
    ChatNetwork.linkedin => 'In',
    ChatNetwork.email => 'E',
    ChatNetwork.unknown => '?',
  };
}
