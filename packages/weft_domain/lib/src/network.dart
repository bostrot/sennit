/// The chat networks Weft can surface, independent of how they are bridged.
///
/// Weft never hosts bridges. Every network here reaches the user's homeserver
/// through a bridge the user runs themselves, so this enum describes *what a
/// conversation is*, not *who operates the plumbing*.
enum ChatNetwork {
  matrix('matrix', 'Matrix', 0xFF0DBD8B),
  whatsapp('whatsapp', 'WhatsApp', 0xFF25D366),
  signal('signal', 'Signal', 0xFF3A76F0),
  telegram('telegram', 'Telegram', 0xFF2AABEE),
  instagram('instagram', 'Instagram', 0xFFE1306C),
  messenger('facebook', 'Messenger', 0xFF0084FF),
  discord('discord', 'Discord', 0xFF5865F2),
  slack('slack', 'Slack', 0xFF611F69),
  imessage('imessage', 'iMessage', 0xFF34DA50),
  linkedin('linkedin', 'LinkedIn', 0xFF0A66C2),
  googlechat('googlechat', 'Google Chat', 0xFF1A73E8),
  gmessages('gmessages', 'Google Messages', 0xFF1B72E8),
  twitter('twitter', 'X', 0xFF1D9BF0),
  bluesky('bluesky', 'Bluesky', 0xFF0085FF),
  mattermost('mattermost', 'Mattermost', 0xFF1C58D9),
  // The classifieds site's own dark green, kept clear of WhatsApp's and
  // Matrix's brighter greens.
  kleinanzeigen('kleinanzeigen', 'Kleinanzeigen', 0xFF1D4B00),
  line('line', 'LINE', 0xFF06C755),
  // SimpleX's own deep navy, darker than every other blue in the list
  // (Signal, Messenger, Bluesky, LinkedIn). Only reachable through the
  // experimental bridge on a self-hosted server; see [isExperimental].
  simplex('simplex', 'SimpleX', 0xFF062D56),
  // The slate blue of Steam's own pages. Its logo is black, which no dark
  // theme can show.
  steam('steam', 'Steam', 0xFF2A475E),
  // SMS has no brand to borrow a colour from, so this one is chosen rather
  // than copied. It used to be the same grey as [unknown], which made a chat
  // whose network could not be resolved and a chat that is genuinely SMS the
  // same swatch — the one distinction a merged conversation's per-message
  // glyphs exist to draw. Amber is the only free hue in the palette (green,
  // blue, purple, pink and teal are all taken by real brands) and it reads as
  // the caution the network deserves: SMS is the one leg of a merged chat that
  // travels in plaintext. A saturated orange rather than the earlier muted
  // amber, which the glyph-ink contrast pass darkened into brown.
  sms('sms', 'SMS', 0xFFEF6C00),
  email('email', 'Email', 0xFF8E8E93),
  unknown('unknown', 'Unknown', 0xFF7C8794);

  const ChatNetwork(this.id, this.label, this.brandColor);

  /// Stable identifier used in storage and on the wire. Matches the mautrix
  /// bridge protocol name where one exists, so [fromBridgeProtocol] is mostly
  /// an identity mapping.
  final String id;

  /// Human-facing name.
  final String label;

  /// Brand colour as 0xAARRGGBB. Held as an `int` so this package stays
  /// Flutter-free; `weft_design` converts it to a `Color`.
  final int brandColor;

  static final Map<String, ChatNetwork> _byId = {
    for (final n in ChatNetwork.values) n.id: n,
  };

  /// Extra spellings seen in the wild from bridge `m.bridge` state events and
  /// bot localparts, mapped onto the canonical value.
  static const Map<String, ChatNetwork> _aliases = {
    'whatsappgo': ChatNetwork.whatsapp,
    'signalgo': ChatNetwork.signal,
    'telegramgo': ChatNetwork.telegram,
    'meta': ChatNetwork.messenger,
    'facebookgo': ChatNetwork.messenger,
    'instagramgo': ChatNetwork.instagram,
    'discordgo': ChatNetwork.discord,
    'slackgo': ChatNetwork.slack,
    'imessagego': ChatNetwork.imessage,
    'bluebubbles': ChatNetwork.imessage,
    'googlemessages': ChatNetwork.gmessages,
    'gvoice': ChatNetwork.sms,
    'x': ChatNetwork.twitter,
    'twitterx': ChatNetwork.twitter,
    'mm': ChatNetwork.mattermost,
    'mattermostgo': ChatNetwork.mattermost,
    'ebaykleinanzeigen': ChatNetwork.kleinanzeigen,
    // The LINE bridge's own repository, `matrix-line-messenger`.
    'linemessenger': ChatNetwork.line,
    'simplexchat': ChatNetwork.simplex,
    // The Steam bridge's own repository, `matrix-steam-bridge`.
    'steambridge': ChatNetwork.steam,
  };

  /// Resolves a bridge protocol identifier to a network.
  ///
  /// Accepts the forms bridges actually emit — `whatsapp`, `mautrix-whatsapp`,
  /// `WhatsApp`, `sh.puppet.whatsapp` — and falls back to [unknown] rather than
  /// throwing, because an unrecognised bridge should still show its chats.
  static ChatNetwork fromBridgeProtocol(String? raw) {
    final key = protocolKey(raw);
    if (key.isEmpty) return ChatNetwork.unknown;
    return _byId[key] ?? _aliases[key] ?? ChatNetwork.unknown;
  }

  /// The bare name a bridge protocol identifier comes down to, `''` for none.
  ///
  /// What [fromBridgeProtocol] looks up, and what tells two bridges Weft has
  /// no network for apart: `github.com/bostrot/mautrix-kleinanzeigen` and a
  /// well-known `kleinanzeigen` key are the same bridge.
  static String protocolKey(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    var key = raw.toLowerCase().trim();
    // A repository URL — `github.com/bostrot/mautrix-mattermost` — names the
    // bridge in its last path segment; a reverse-domain id —
    // `sh.puppet.whatsapp` — in its last dot segment. Path first, so the
    // dots of a URL's host never shred the part that matters.
    if (key.contains('/')) key = key.split('/').last;
    if (key.contains('.')) key = key.split('.').last;
    key = key.replaceFirst(RegExp(r'^(mautrix|matrix)[-_]'), '');
    return key.replaceAll(RegExp(r'[-_\s]'), '');
  }

  /// Parses a stored [id] back into a network.
  static ChatNetwork fromId(String id) => _byId[id] ?? ChatNetwork.unknown;

  /// Whether a sent message can be rewritten on this network.
  ///
  /// SMS, RCS and email have no edit at all, and the bridges for the rest of
  /// the list cannot send one. An unknown bridge is given the benefit of the
  /// doubt: it is a Matrix room first, and Matrix can.
  /// Whether Sennit offers this network only as an experiment: shown with a
  /// label, and only when the user's own server runs its bridge.
  bool get isExperimental => this == simplex;

  /// Whether contacts on this network may be merged with other networks'
  /// contacts automatically. SimpleX names are chosen per profile, often
  /// pseudonyms, and the bridged profile is a separate identity on purpose;
  /// folding it into someone's WhatsApp contact would undo that. A Steam name
  /// is a nickname anybody can change to anybody else's at any time.
  bool get allowsAutoMerge => this != simplex && this != steam;

  bool get supportsEdits => switch (this) {
    sms ||
    email ||
    gmessages ||
    twitter ||
    bluesky ||
    kleinanzeigen ||
    steam => false,
    _ => true,
  };
}
