import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/own_picture.dart';
import '../../app/session_providers.dart';
import '../../app/stores.dart';
import '../bridges/bridges_screen.dart';
import '../../services/account/account_deletion.dart' show ownUserIdProvider;
import '../contact/nickname_dialog.dart'
    show avatarDataUri, pickAvatarPhoto, squareAvatarPng;

/// Edge the profile picture is uploaded at: big enough for every network's
/// largest profile view, small enough that WhatsApp and Signal take it as is.
const int kProfilePictureSize = 640;

/// The account side of the profile picture: storing a picture on the
/// homeserver, and putting one on the Matrix profile.
abstract interface class ProfilePictureAccount {
  /// Uploads a PNG and returns its `mxc://` uri.
  Future<String> upload(Uint8List png);

  /// Sets the Matrix profile's own picture.
  Future<void> setMatrixAvatar(String mxc);
}

class _MatrixProfilePictureAccount implements ProfilePictureAccount {
  _MatrixProfilePictureAccount(this._ref);

  final Ref _ref;

  @override
  Future<String> upload(Uint8List png) async {
    final client = _ref.read(matrixSessionProvider).client;
    final uri = await client.uploadContent(
      png,
      filename: 'profile.png',
      contentType: 'image/png',
    );
    return uri.toString();
  }

  @override
  Future<void> setMatrixAvatar(String mxc) async {
    final client = _ref.read(matrixSessionProvider).client;
    await client.setProfileField(client.userID!, 'avatar_url', {
      'avatar_url': mxc,
    });
  }
}

/// A provider so tests can hand the screen an account of their own.
final profilePictureAccountProvider = Provider<ProfilePictureAccount>(
  _MatrixProfilePictureAccount.new,
);

/// Picks a picture and returns its bytes, or null when the person backed out.
final profilePicturePickerProvider = Provider<Future<Uint8List?> Function()>(
  (ref) =>
      () => pickAvatarPhoto(maxSize: kProfilePictureSize),
);

/// One picture for the Matrix account and every connected messenger.
///
/// Chosen once, cropped to a square, and sent to each network whose bridge can
/// change the remote profile — mautrix bridgev2's `POST /v3/profile`. A network
/// can keep a picture of its own instead. Networks whose bridge cannot do it
/// stay listed, greyed out with the reason, so nobody wonders why WhatsApp
/// still shows the old face.
class ProfilePictureScreen extends ConsumerStatefulWidget {
  const ProfilePictureScreen({super.key});

  @override
  ConsumerState<ProfilePictureScreen> createState() =>
      _ProfilePictureScreenState();
}

class _ProfilePictureScreenState extends ConsumerState<ProfilePictureScreen> {
  ProfilePictureChoice _choice = const ProfilePictureChoice();
  Map<String, String> _previews = const {};

  /// The networks with a bridge on this server, in the order they are shown.
  List<ChatNetwork> _networks = const [];
  final Map<ChatNetwork, RemoteProfileEditor?> _editors = {};
  final Map<ChatNetwork, NetworkPictureState> _states = {};
  NetworkPictureState _matrix = const NetworkPicturePending();

  /// A picture chosen but not applied yet, as an `mxc://` uri.
  String? _staged;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(storesProvider).settings;
    _choice = ProfilePictureChoice.fromJson(
      settings.getJson(kProfilePictureKey),
    );
    _previews = {
      for (final MapEntry(:key, :value)
          in (settings.getJson(kProfilePicturePreviewsKey) ?? const {}).entries)
        if (value is String) key: value,
    };
    if (_choice.avatar != null) {
      _matrix = NetworkPictureApplied(_choice.avatar!);
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final editor in _editors.values) {
      editor?.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final endpoints = await ref
        .read(bridgeEndpointsProvider.future)
        .catchError((Object _) => const <String, Uri>{});
    final urls = {
      for (final MapEntry(:key, :value) in endpoints.entries)
        ChatNetwork.fromBridgeProtocol(key): value,
    };
    final networks =
        <ChatNetwork>{
          for (final found in ref.read(detectedBridgesProvider)) found.network,
          ...urls.keys,
        }..removeWhere(
          (n) =>
              n == ChatNetwork.unknown ||
              n == ChatNetwork.matrix ||
              n == ChatNetwork.sms ||
              n == ChatNetwork.email,
        );
    final factory = ref.read(bridgeBackendFactoryProvider);
    for (final network in networks) {
      // Only the bridge's own API can carry a picture; a bot chat cannot.
      final backend = urls[network] == null
          ? null
          : factory(network, provisioningUrl: urls[network]);
      if (backend is RemoteProfileEditor) {
        _editors[network] = backend as RemoteProfileEditor;
      } else {
        backend?.dispose();
        _editors[network] = null;
      }
    }
    if (!mounted) return;
    setState(() => _networks = networks.toList()..sort(_byLabel));
    await Future.wait([for (final network in _networks) _probe(network)]);
  }

  static int _byLabel(ChatNetwork a, ChatNetwork b) =>
      a.label.toLowerCase().compareTo(b.label.toLowerCase());

  Future<void> _probe(ChatNetwork network) async {
    final (state, _) = await probeNetworkPicture(_editors[network]);
    if (!mounted) return;
    // Something applied already keeps its tick; the probe only greys out.
    if (state is NetworkPicturePending && _states.containsKey(network)) return;
    setState(() => _states[network] = state);
  }

  void _save() {
    final settings = ref.read(storesProvider).settings;
    settings.setJson(kProfilePictureKey, _choice.toJson());
    // Keep the previews of pictures still in use, and nothing else.
    final used = {?_choice.avatar, ?_staged, ..._choice.overrides.values};
    _previews = {
      for (final MapEntry(:key, :value) in _previews.entries)
        if (used.contains(key)) key: value,
    };
    settings.setJson(kProfilePicturePreviewsKey, _previews);
  }

  /// Picks, crops and uploads a picture; its `mxc://` uri, or null.
  Future<String?> _pickAndUpload() async {
    final l10n = context.l10n;
    final bytes = await ref.read(profilePicturePickerProvider)();
    if (bytes == null || !mounted) return null;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final png = await squareAvatarPng(bytes, size: kProfilePictureSize);
      if (png == null) {
        setState(() => _error = l10n.profilePictureNotAnImage);
        return null;
      }
      final preview = await avatarDataUri(png);
      final mxc = await ref.read(profilePictureAccountProvider).upload(png);
      if (preview != null) _previews = {..._previews, mxc: preview};
      return mxc;
    } on Object catch (e) {
      debugPrint('weft: profile picture upload failed: $e');
      if (mounted) setState(() => _error = l10n.profilePictureUploadFailed);
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose() async {
    final mxc = await _pickAndUpload();
    if (mxc == null || !mounted) return;
    setState(() => _staged = mxc);
    _save();
  }

  /// Puts the shared picture on Matrix and every network without one of its
  /// own; with [only], just on those networks.
  Future<void> _apply({Set<ChatNetwork>? only, bool matrix = true}) async {
    final avatar = _staged ?? _choice.avatar;
    if (avatar == null) return;
    setState(() {
      _busy = true;
      _choice = _choice.withAvatar(avatar);
      _staged = null;
      if (matrix) _matrix = const NetworkPictureApplying();
    });
    _save();
    if (matrix) await _applyMatrix(avatar);
    await applyProfilePicture(
      {
        for (final network in _networks)
          if (_states[network] is! NetworkPictureUnsupported)
            network: _editors[network],
      },
      choice: _choice,
      only: only,
      onChange: (network, state) {
        if (mounted) setState(() => _states[network] = state);
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _applyMatrix(String avatar) async {
    try {
      await ref.read(profilePictureAccountProvider).setMatrixAvatar(avatar);
      if (mounted) setState(() => _matrix = NetworkPictureApplied(avatar));
    } on Object catch (e) {
      if (mounted) {
        setState(() => _matrix = NetworkPictureFailed(BridgeException('$e')));
      }
    }
  }

  Future<void> _useDifferent(ChatNetwork network) async {
    final mxc = await _pickAndUpload();
    if (mxc == null || !mounted) return;
    setState(() => _choice = _choice.withOverride(network, mxc));
    _save();
    await _apply(only: {network}, matrix: false);
  }

  Future<void> _useShared(ChatNetwork network) async {
    setState(() => _choice = _choice.withOverride(network, null));
    _save();
    if (_choice.avatar != null) await _apply(only: {network}, matrix: false);
  }

  Future<void> _retry(ChatNetwork? network) async {
    if (network == null) {
      final avatar = _choice.avatar;
      if (avatar == null) return;
      setState(() => _matrix = const NetworkPictureApplying());
      await _applyMatrix(avatar);
      return;
    }
    await _apply(only: {network}, matrix: false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final shown = _staged ?? _choice.avatar;
    final failed = {
      for (final MapEntry(:key, :value) in _states.entries)
        if (value.retryable) key,
    };

    return Scaffold(
      appBar: AppBar(title: Text(l10n.profilePictureTitle)),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
          Center(
            child: WeftAvatar(
              label: ref.watch(ownUserIdProvider) ?? '',
              imageUrl: shown == null ? null : _previews[shown],
              size: 112,
              showNetworkBadge: false,
              semanticsLabel: l10n.profilePictureTitle,
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(24, 16, 24, 0),
            child: Text(
              l10n.profilePictureIntro,
              textAlign: TextAlign.center,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(24, 16, 24, 0),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : _choose,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: Text(
                    shown == null
                        ? l10n.profilePictureChoose
                        : l10n.profilePictureChange,
                  ),
                ),
                FilledButton.icon(
                  onPressed: _busy || shown == null ? null : _apply,
                  icon: const Icon(Icons.done_all_rounded),
                  label: Text(l10n.profilePictureUseEverywhere),
                ),
              ],
            ),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsetsDirectional.fromSTEB(24, 16, 24, 0),
              child: LinearProgressIndicator(),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(24, 16, 24, 0),
              child: Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.colors.error),
              ),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 24, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.profilePictureNetworksHeading,
                    style: context.text.titleSmall,
                  ),
                ),
                if (failed.isNotEmpty)
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _apply(only: failed, matrix: false),
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(l10n.profilePictureRetryFailed),
                  ),
              ],
            ),
          ),
          _NetworkRow(
            network: ChatNetwork.matrix,
            state: _matrix,
            busy: _busy,
            onRetry: () => _retry(null),
          ),
          for (final network in _networks)
            _NetworkRow(
              network: network,
              state: _states[network] ?? const NetworkPicturePending(),
              busy: _busy,
              ownPicture: _choice.overrides.containsKey(network),
              preview: _previews[_choice.overrides[network]],
              onRetry: () => _retry(network),
              onUseDifferent: () => _useDifferent(network),
              onUseShared: () => _useShared(network),
            ),
          if (_networks.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
              child: Text(
                l10n.profilePictureNoNetworks,
                style: context.text.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One network: its state in a sentence, a retry when it failed, and its own
/// picture when it should not use the shared one.
class _NetworkRow extends StatelessWidget {
  const _NetworkRow({
    required this.network,
    required this.state,
    required this.busy,
    required this.onRetry,
    this.ownPicture = false,
    this.preview,
    this.onUseDifferent,
    this.onUseShared,
  });

  final ChatNetwork network;
  final NetworkPictureState state;
  final bool busy;
  final bool ownPicture;
  final String? preview;
  final VoidCallback onRetry;
  final VoidCallback? onUseDifferent;
  final VoidCallback? onUseShared;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final unsupported = state is NetworkPictureUnsupported;
    final status = switch (state) {
      NetworkPicturePending() => l10n.profilePictureStatusPending,
      NetworkPictureApplying() => l10n.profilePictureStatusApplying,
      NetworkPictureApplied() => l10n.profilePictureStatusApplied,
      NetworkPictureFailed(:final error) => l10n.profilePictureStatusFailed(
        l10n.bridgeFailure(error) ?? error.message,
      ),
      NetworkPictureUnsupported(:final reason) => switch (reason) {
        ProfilePictureBlock.bridgeLacksFeature =>
          l10n.profilePictureUnsupportedBridge,
        ProfilePictureBlock.noProvisioningApi =>
          l10n.profilePictureUnsupportedNoApi,
        ProfilePictureBlock.notSignedIn =>
          l10n.profilePictureUnsupportedNotSignedIn,
      },
    };
    final failed = state is NetworkPictureFailed;

    return ListTile(
      enabled: !unsupported,
      leading: ownPicture && preview != null
          ? WeftAvatar(
              label: network.label,
              imageUrl: preview,
              size: 36,
              networks: [network],
              semanticsLabel: '',
            )
          : NetworkGlyph(network: network, size: 28),
      title: Text(network.label),
      subtitle: Text(
        ownPicture && !unsupported
            ? l10n.profilePictureOwnPicture(status)
            : status,
        style: failed ? TextStyle(color: context.colors.error) : null,
      ),
      trailing: unsupported
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (state is NetworkPictureApplying)
                  const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else if (state is NetworkPictureApplied)
                  Icon(
                    Icons.check_circle_rounded,
                    color: context.colors.primary,
                  )
                else if (failed)
                  TextButton(
                    onPressed: busy ? null : onRetry,
                    child: Text(l10n.profilePictureRetry),
                  ),
                if (onUseDifferent case final useDifferent?)
                  WeftMenuButton<VoidCallback>(
                    enabled: !busy,
                    onSelected: (action) => action(),
                    groups: (_) => [
                      [
                        WeftMenuEntry(
                          value: useDifferent,
                          icon: Icons.add_photo_alternate_outlined,
                          label: l10n.profilePictureUseDifferent,
                        ),
                        if (onUseShared case final useShared? when ownPicture)
                          WeftMenuEntry(
                            value: useShared,
                            icon: Icons.people_outline_rounded,
                            label: l10n.profilePictureUseShared,
                          ),
                      ],
                    ],
                  ),
              ],
            ),
    );
  }
}
