import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

import 'backend.dart';
import 'models.dart';

/// The part of a bridge that can change the person's own profile on the
/// remote network.
///
/// mautrix bridgev2 serves it as `POST /v3/profile` (and the `set-profile`
/// bot command), behind `profile_update` in `/v3/capabilities`. The bridge
/// only advertises it when its network connector implements
/// `ProfileUpdatingNetworkAPI`; double puppeting never carries a Matrix
/// avatar change the other way.
abstract interface class RemoteProfileEditor {
  Future<BridgeWhoami> whoami();

  /// Whether the bridge says it can change the remote profile at all.
  Future<bool> supportsProfileUpdate();

  /// Changes the profile of [loginId]. [avatar] is an `mxc://` uri, or empty
  /// to remove the picture.
  Future<void> updateProfile({
    required String loginId,
    String? avatar,
    String? name,
  });

  void dispose();
}

/// Why a network cannot take the picture, for a greyed-out row.
enum ProfilePictureBlock {
  /// The bridge runs, but cannot change the remote profile: its connector
  /// does not implement it yet, or it predates the API.
  bridgeLacksFeature,

  /// The server publishes no provisioning API for this bridge, and the bot's
  /// chat is no way to send a picture.
  noProvisioningApi,

  /// No account is signed in on this network.
  notSignedIn,
}

/// Where one network stands with the profile picture.
@immutable
sealed class NetworkPictureState {
  const NetworkPictureState();

  /// Whether a retry could change anything.
  bool get retryable => this is NetworkPictureFailed;
}

/// Not tried yet.
final class NetworkPicturePending extends NetworkPictureState {
  const NetworkPicturePending();
}

final class NetworkPictureApplying extends NetworkPictureState {
  const NetworkPictureApplying();
}

final class NetworkPictureApplied extends NetworkPictureState {
  const NetworkPictureApplied(this.avatar);

  /// The `mxc://` uri the network now shows.
  final String avatar;
}

final class NetworkPictureFailed extends NetworkPictureState {
  const NetworkPictureFailed(this.error);

  /// What went wrong. Its [BridgeException.failure], when set, is for the app
  /// to word; otherwise its message is the bridge's own sentence.
  final BridgeException error;
}

final class NetworkPictureUnsupported extends NetworkPictureState {
  const NetworkPictureUnsupported(this.reason);

  final ProfilePictureBlock reason;
}

/// The picture the person wants on each network: one for all, and any
/// network's own instead.
@immutable
class ProfilePictureChoice {
  const ProfilePictureChoice({this.avatar, this.overrides = const {}});

  /// `mxc://` uri used everywhere without an override, and on Matrix itself.
  final String? avatar;

  /// A network's own picture, by network.
  final Map<ChatNetwork, String> overrides;

  /// What [network] should show.
  String? avatarFor(ChatNetwork network) => overrides[network] ?? avatar;

  ProfilePictureChoice withAvatar(String? avatar) =>
      ProfilePictureChoice(avatar: avatar, overrides: overrides);

  /// [network] with a picture of its own, or back on the shared one when
  /// [avatar] is null.
  ProfilePictureChoice withOverride(ChatNetwork network, String? avatar) =>
      ProfilePictureChoice(
        avatar: this.avatar,
        overrides: avatar == null
            ? ({...overrides}..remove(network))
            : {...overrides, network: avatar},
      );

  Map<String, Object?> toJson() => {
    'avatar': ?avatar,
    'overrides': {
      for (final MapEntry(:key, :value) in overrides.entries) key.id: value,
    },
  };

  factory ProfilePictureChoice.fromJson(Map<String, Object?>? json) {
    if (json == null) return const ProfilePictureChoice();
    final raw = json['overrides'];
    return ProfilePictureChoice(
      avatar: json['avatar'] as String?,
      overrides: {
        if (raw is Map)
          for (final MapEntry(:key, :value) in raw.entries)
            if (key is String &&
                value is String &&
                ChatNetwork.fromId(key) != ChatNetwork.unknown)
              ChatNetwork.fromId(key): value,
      },
    );
  }
}

/// Whether [editor]'s network can take a picture, asked before anything is
/// sent so the screen can grey out the ones that cannot.
///
/// [NetworkPicturePending] when it can, with the accounts to send it to.
Future<(NetworkPictureState, List<BridgeLogin>)> probeNetworkPicture(
  RemoteProfileEditor? editor,
) async {
  if (editor == null) {
    return (
      const NetworkPictureUnsupported(ProfilePictureBlock.noProvisioningApi),
      const <BridgeLogin>[],
    );
  }
  try {
    if (!await editor.supportsProfileUpdate()) {
      return (
        const NetworkPictureUnsupported(ProfilePictureBlock.bridgeLacksFeature),
        const <BridgeLogin>[],
      );
    }
    final logins = [
      for (final login in (await editor.whoami()).logins)
        if (login.isActive) login,
    ];
    if (logins.isEmpty) {
      return (
        const NetworkPictureUnsupported(ProfilePictureBlock.notSignedIn),
        logins,
      );
    }
    return (const NetworkPicturePending(), logins);
  } on Object catch (e) {
    return (_failure(e), const <BridgeLogin>[]);
  }
}

/// Puts the person's picture on one network's remote account.
///
/// Every account signed in on that network gets it: someone with two WhatsApp
/// numbers wants their face on both. One failure fails the network, so a
/// retry sends it to all of them again — setting the same picture twice is
/// harmless.
Future<NetworkPictureState> applyNetworkPicture(
  RemoteProfileEditor? editor, {
  required String avatar,
}) async {
  final (probed, logins) = await probeNetworkPicture(editor);
  if (probed is! NetworkPicturePending) return probed;
  try {
    for (final login in logins) {
      await editor!.updateProfile(loginId: login.id, avatar: avatar);
    }
    return NetworkPictureApplied(avatar);
  } on Object catch (e) {
    return _failure(e);
  }
}

NetworkPictureState _failure(Object error) {
  if (error is! BridgeException) {
    return NetworkPictureFailed(BridgeException('$error'));
  }
  // A bridge that advertised the feature can still have a connector that
  // turns it down, which bridgev2 answers with M_UNRECOGNIZED.
  if (error.errorCode == 'M_UNRECOGNIZED' || error.statusCode == 501) {
    return const NetworkPictureUnsupported(
      ProfilePictureBlock.bridgeLacksFeature,
    );
  }
  return NetworkPictureFailed(error);
}

/// Puts the chosen picture on every network in [editors], one at a time,
/// reporting each network's state as it changes.
///
/// [editors] maps a network to the way in to its bridge, or null when there
/// is none. Networks without a picture in [choice] are skipped. With [only],
/// just those networks are tried — a retry of the failed ones.
Future<Map<ChatNetwork, NetworkPictureState>> applyProfilePicture(
  Map<ChatNetwork, RemoteProfileEditor?> editors, {
  required ProfilePictureChoice choice,
  Set<ChatNetwork>? only,
  void Function(ChatNetwork network, NetworkPictureState state)? onChange,
}) async {
  final results = <ChatNetwork, NetworkPictureState>{};
  for (final MapEntry(key: network, value: editor) in editors.entries) {
    if (only != null && !only.contains(network)) continue;
    final avatar = choice.avatarFor(network);
    if (avatar == null) continue;
    onChange?.call(network, const NetworkPictureApplying());
    final state = await applyNetworkPicture(editor, avatar: avatar);
    results[network] = state;
    onChange?.call(network, state);
  }
  return results;
}

/// The networks in [states] worth retrying.
Set<ChatNetwork> retryableNetworks(
  Map<ChatNetwork, NetworkPictureState> states,
) => {
  for (final MapEntry(:key, :value) in states.entries)
    if (value.retryable) key,
};
