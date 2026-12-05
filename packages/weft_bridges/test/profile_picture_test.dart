import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';

/// A bridge that answers from fixed values and remembers what it was sent.
class _FakeEditor implements RemoteProfileEditor {
  _FakeEditor({
    this.supported = true,
    this.logins = const [
      BridgeLogin(id: 'one', state: BridgeLoginState.connected),
    ],
    this.failWith,
    this.failProbeWith,
  });

  final bool supported;
  final List<BridgeLogin> logins;
  BridgeException? failWith;
  final BridgeException? failProbeWith;
  final sent = <(String, String?)>[];

  @override
  Future<bool> supportsProfileUpdate() async {
    if (failProbeWith case final error?) throw error;
    return supported;
  }

  @override
  Future<BridgeWhoami> whoami() async => BridgeWhoami(logins: logins);

  @override
  Future<void> updateProfile({
    required String loginId,
    String? avatar,
    String? name,
  }) async {
    if (failWith case final error?) throw error;
    sent.add((loginId, avatar));
  }

  @override
  void dispose() {}
}

void main() {
  const avatar = 'mxc://example.org/face';

  group('applyNetworkPicture', () {
    test('sends the picture to every signed-in account', () async {
      final editor = _FakeEditor(
        logins: const [
          BridgeLogin(id: 'a', state: BridgeLoginState.connected),
          BridgeLogin(id: 'b', state: BridgeLoginState.transientDisconnect),
          BridgeLogin(id: 'gone', state: BridgeLoginState.badCredentials),
        ],
      );

      final state = await applyNetworkPicture(editor, avatar: avatar);

      expect(state, isA<NetworkPictureApplied>());
      expect(editor.sent, [('a', avatar), ('b', avatar)]);
    });

    test('without a way in to the bridge, says so', () async {
      final state = await applyNetworkPicture(null, avatar: avatar);
      expect(
        (state as NetworkPictureUnsupported).reason,
        ProfilePictureBlock.noProvisioningApi,
      );
    });

    test('a bridge without the feature is unsupported, not failed', () async {
      final editor = _FakeEditor(supported: false);
      final state = await applyNetworkPicture(editor, avatar: avatar);
      expect(
        (state as NetworkPictureUnsupported).reason,
        ProfilePictureBlock.bridgeLacksFeature,
      );
      expect(state.retryable, isFalse);
      expect(editor.sent, isEmpty);
    });

    test('nobody signed in is unsupported', () async {
      final editor = _FakeEditor(logins: const []);
      final state = await applyNetworkPicture(editor, avatar: avatar);
      expect(
        (state as NetworkPictureUnsupported).reason,
        ProfilePictureBlock.notSignedIn,
      );
    });

    test('a connector that turns it down reads as unsupported', () async {
      final editor = _FakeEditor(
        failWith: const BridgeException(
          'This bridge does not support updating profiles',
          statusCode: 501,
          errorCode: 'M_UNRECOGNIZED',
        ),
      );
      final state = await applyNetworkPicture(editor, avatar: avatar);
      expect(state, isA<NetworkPictureUnsupported>());
    });

    test('an error from the network fails, and can be retried', () async {
      final editor = _FakeEditor(
        failWith: const BridgeException('image too small', statusCode: 500),
      );
      final state = await applyNetworkPicture(editor, avatar: avatar);
      expect((state as NetworkPictureFailed).error.message, 'image too small');
      expect(state.retryable, isTrue);
    });

    test('an unreachable bridge fails rather than greying out', () async {
      final editor = _FakeEditor(
        failProbeWith: const BridgeException(
          'down',
          failure: BridgeFailure.unreachable,
        ),
      );
      final state = await applyNetworkPicture(editor, avatar: avatar);
      expect(
        (state as NetworkPictureFailed).error.failure,
        BridgeFailure.unreachable,
      );
    });
  });

  group('applyProfilePicture', () {
    test('uses a network\'s own picture over the shared one', () async {
      final whatsapp = _FakeEditor();
      final signal = _FakeEditor();
      final choice = const ProfilePictureChoice(
        avatar: avatar,
      ).withOverride(ChatNetwork.signal, 'mxc://example.org/other');

      final results = await applyProfilePicture({
        ChatNetwork.whatsapp: whatsapp,
        ChatNetwork.signal: signal,
      }, choice: choice);

      expect(whatsapp.sent.single.$2, avatar);
      expect(signal.sent.single.$2, 'mxc://example.org/other');
      expect(results.values, everyElement(isA<NetworkPictureApplied>()));
    });

    test('reports each network applying, then its result', () async {
      final seen = <(ChatNetwork, Type)>[];
      await applyProfilePicture(
        {ChatNetwork.telegram: _FakeEditor(), ChatNetwork.slack: null},
        choice: const ProfilePictureChoice(avatar: avatar),
        onChange: (network, state) => seen.add((network, state.runtimeType)),
      );
      expect(seen, [
        (ChatNetwork.telegram, NetworkPictureApplying),
        (ChatNetwork.telegram, NetworkPictureApplied),
        (ChatNetwork.slack, NetworkPictureApplying),
        (ChatNetwork.slack, NetworkPictureUnsupported),
      ]);
    });

    test('one failing network leaves the others applied', () async {
      final broken = _FakeEditor(
        failWith: const BridgeException('rate limited', statusCode: 429),
      );
      final results = await applyProfilePicture({
        ChatNetwork.whatsapp: broken,
        ChatNetwork.signal: _FakeEditor(),
      }, choice: const ProfilePictureChoice(avatar: avatar));

      expect(results[ChatNetwork.whatsapp], isA<NetworkPictureFailed>());
      expect(results[ChatNetwork.signal], isA<NetworkPictureApplied>());
      expect(retryableNetworks(results), {ChatNetwork.whatsapp});
    });

    test('a retry tries only the failed networks', () async {
      final broken = _FakeEditor(
        failWith: const BridgeException('rate limited', statusCode: 429),
      );
      final fine = _FakeEditor();
      final editors = {ChatNetwork.whatsapp: broken, ChatNetwork.signal: fine};
      const choice = ProfilePictureChoice(avatar: avatar);
      final first = await applyProfilePicture(editors, choice: choice);

      broken.failWith = null;
      final retry = await applyProfilePicture(
        editors,
        choice: choice,
        only: retryableNetworks(first),
      );

      expect(retry.keys, [ChatNetwork.whatsapp]);
      expect(retry[ChatNetwork.whatsapp], isA<NetworkPictureApplied>());
      expect(fine.sent, hasLength(1));
    });

    test('skips everything while no picture is chosen', () async {
      final editor = _FakeEditor();
      final results = await applyProfilePicture({
        ChatNetwork.whatsapp: editor,
      }, choice: const ProfilePictureChoice());
      expect(results, isEmpty);
      expect(editor.sent, isEmpty);
    });
  });

  group('ProfilePictureChoice', () {
    test('round-trips through JSON', () {
      final choice = const ProfilePictureChoice(
        avatar: avatar,
      ).withOverride(ChatNetwork.telegram, 'mxc://example.org/tg');
      final back = ProfilePictureChoice.fromJson(
        jsonDecode(jsonEncode(choice.toJson())) as Map<String, Object?>,
      );
      expect(back.avatar, avatar);
      expect(back.avatarFor(ChatNetwork.telegram), 'mxc://example.org/tg');
      expect(back.avatarFor(ChatNetwork.whatsapp), avatar);
    });

    test('clearing an override falls back to the shared picture', () {
      final choice = const ProfilePictureChoice(avatar: avatar)
          .withOverride(ChatNetwork.telegram, 'mxc://example.org/tg')
          .withOverride(ChatNetwork.telegram, null);
      expect(choice.overrides, isEmpty);
      expect(choice.avatarFor(ChatNetwork.telegram), avatar);
    });

    test('drops networks it does not know', () {
      final choice = ProfilePictureChoice.fromJson({
        'avatar': avatar,
        'overrides': {'carrier-pigeon': 'mxc://x/y', 'signal': 'mxc://x/z'},
      });
      expect(choice.overrides.keys, [ChatNetwork.signal]);
    });
  });

  group('provisioning API', () {
    final base = Uri.parse('https://bridge.example.org/_matrix/provision');

    BridgeProvisioningClient client(
      http.Response Function(http.Request request) handler,
    ) => BridgeProvisioningClient(
      baseUrl: base,
      accessToken: 'syt_token',
      userId: '@me:example.org',
      httpClient: MockClient((r) async => handler(r)),
    );

    test('reads profile_update from the capabilities', () async {
      final bridge = client((r) {
        expect(r.url.path, '/_matrix/provision/v3/capabilities');
        return http.Response(jsonEncode({'profile_update': true}), 200);
      });
      expect(await bridge.supportsProfileUpdate(), isTrue);
    });

    test('a bridge without the capabilities route cannot', () async {
      final bridge = client(
        (_) => http.Response(
          jsonEncode({'errcode': 'M_UNRECOGNIZED', 'error': 'Unrecognized'}),
          404,
        ),
      );
      expect(await bridge.supportsProfileUpdate(), isFalse);
    });

    test('posts the avatar for one login', () async {
      final bridge = client((r) {
        expect(r.method, 'POST');
        expect(r.url.path, '/_matrix/provision/v3/profile');
        expect(r.url.queryParameters['login_id'], 'login1');
        expect(r.url.queryParameters['user_id'], '@me:example.org');
        expect(jsonDecode(r.body), {'avatar': avatar});
        return http.Response('{}', 200);
      });
      await bridge.updateProfile(loginId: 'login1', avatar: avatar);
    });
  });
}
