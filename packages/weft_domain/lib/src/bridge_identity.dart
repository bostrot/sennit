import 'package:meta/meta.dart';

import 'network.dart';

/// A bridge Weft has no [ChatNetwork] for, as it introduces itself.
///
/// Every bridge stamps its rooms with `m.bridge` state naming its protocol,
/// and most add a display name and an avatar. A bridge nobody taught Weft
/// about is still a messenger the user set up on purpose, so its chats get
/// its own name and picture rather than being filed under Matrix or a
/// question mark.
@immutable
class BridgeIdentity {
  const BridgeIdentity({required this.id, required this.name, this.avatarUrl});

  /// From a protocol identifier alone — a well-known key, an `m.bridge`
  /// protocol without a display name. Null when [raw] names nothing.
  static BridgeIdentity? fromProtocol(
    String? raw, {
    String? displayName,
    String? avatarUrl,
  }) {
    final id = ChatNetwork.protocolKey(raw);
    if (id.isEmpty) return null;
    var name = _plain(displayName);
    if (name.isEmpty) name = _plain(id[0].toUpperCase() + id.substring(1));
    if (name.isEmpty) return null;
    return BridgeIdentity(id: id, name: name, avatarUrl: avatarUrl);
  }

  /// The longest name kept, so that a bridge cannot push the member count or
  /// the last-seen time off the line naming it.
  static const int maxNameLength = 24;

  /// Line breaks and tabs, which a name on one line has as a space.
  static final RegExp _breaks = RegExp(r'[\t-\r\x85\u2028\u2029]');

  /// Control characters, the ones that turn the writing direction and the
  /// invisible ones. The joiners some scripts and emoji need stay.
  static final RegExp _hidden = RegExp(
    r'[\x00-\x1f\x7f-\x9f\xad\u061c\u180e\u200b\u200e\u200f'
    r'\u202a-\u202e\u2060-\u206f\ufeff\ufff9-\ufffb]',
  );

  /// [raw] as one harmless line: a bridge's name is text from outside.
  static String _plain(String? raw) {
    final name = (raw ?? '')
        .replaceAll(_breaks, ' ')
        .replaceAll(_hidden, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final runes = name.runes;
    if (runes.length <= maxNameLength) return name;
    final cut = String.fromCharCodes(runes.take(maxNameLength - 1));
    return '${cut.trimRight()}…';
  }

  /// The protocol, as [ChatNetwork.protocolKey] reads it; what tells two
  /// bridges apart.
  final String id;

  /// What the bridge calls its network, e.g. "Kleinanzeigen".
  final String name;

  /// The bridge's picture, ready to fetch, or null for the generic glyph.
  final String? avatarUrl;

  @override
  bool operator ==(Object other) =>
      other is BridgeIdentity &&
      other.id == id &&
      other.name == name &&
      other.avatarUrl == avatarUrl;

  @override
  int get hashCode => Object.hash(id, name, avatarUrl);

  @override
  String toString() => 'BridgeIdentity($id, $name)';
}

/// One entry of the inbox's network rail: a network Weft knows, or a bridge
/// it does not.
///
/// Equal by what the entry *is* — the network, or the bridge's [id] — so a
/// selection survives the bridge renaming itself or changing its picture.
@immutable
class InboxNetwork {
  const InboxNetwork(this.network) : bridge = null;

  const InboxNetwork.bridge(BridgeIdentity this.bridge)
    : network = ChatNetwork.unknown;

  /// [ChatNetwork.unknown] for a [bridge] entry.
  final ChatNetwork network;

  final BridgeIdentity? bridge;

  String get label => bridge?.name ?? network.label;

  @override
  bool operator ==(Object other) =>
      other is InboxNetwork &&
      other.network == network &&
      other.bridge?.id == bridge?.id;

  @override
  int get hashCode => Object.hash(network, bridge?.id);

  @override
  String toString() => 'InboxNetwork(${bridge?.id ?? network.id})';
}
