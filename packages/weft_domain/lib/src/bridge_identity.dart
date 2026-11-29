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
    final name = displayName?.trim() ?? '';
    return BridgeIdentity(
      id: id,
      name: name.isNotEmpty ? name : id[0].toUpperCase() + id.substring(1),
      avatarUrl: avatarUrl,
    );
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
