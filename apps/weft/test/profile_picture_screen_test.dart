import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/features/settings/profile_picture_screen.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A bridge reached through its API, which may or may not change profiles.
class _Bridge implements BridgeLoginBackend, RemoteProfileEditor {
  _Bridge({this.supported = true, this.failWith});

  final bool supported;
  BridgeException? failWith;
  final List<String?> sent = [];

  @override
  Future<bool> supportsProfileUpdate() async => supported;

  @override
  Future<BridgeWhoami> whoami() async => const BridgeWhoami(
    logins: [BridgeLogin(id: 'me', state: BridgeLoginState.connected)],
  );

  @override
  Future<void> updateProfile({
    required String loginId,
    String? avatar,
    String? name,
  }) async {
    if (failWith case final error?) throw error;
    sent.add(avatar);
  }

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Account implements ProfilePictureAccount {
  final List<String> matrix = [];

  @override
  Future<void> setMatrixAvatar(String mxc) async => matrix.add(mxc);

  @override
  Future<String> upload(Uint8List png) async => 'mxc://hs.example/new';
}

const _avatar = 'mxc://hs.example/face';

Future<_Account> _pump(
  WidgetTester tester,
  Map<ChatNetwork, _Bridge> bridges,
) async {
  final stores = WeftStores.inMemory();
  addTearDown(stores.dispose);
  stores.settings.setJson('profile.picture', {'avatar': _avatar});
  final account = _Account();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storesProvider.overrideWithValue(stores),
        detectedBridgesProvider.overrideWithValue([
          for (final network in bridges.keys) DetectedBridge(network: network),
          // Found by its bot only: the server publishes no API for it.
          const DetectedBridge(network: ChatNetwork.discord),
        ]),
        bridgeEndpointsProvider.overrideWith(
          (ref) async => {
            for (final network in bridges.keys)
              network.id: Uri.parse('https://hs.example/_sennit/bridges/x'),
          },
        ),
        bridgeBackendFactoryProvider.overrideWithValue(
          (network, {botUserId, provisioningUrl}) => bridges[network],
        ),
        profilePictureAccountProvider.overrideWithValue(account),
      ],
      child: MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        theme: WeftTheme.build(),
        home: const ProfilePictureScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return account;
}

void main() {
  testWidgets('greys out networks whose bridge cannot change the picture', (
    tester,
  ) async {
    await _pump(tester, {ChatNetwork.whatsapp: _Bridge(supported: false)});

    final l10n = lookupAppL10n(const Locale('en'));
    expect(find.text(l10n.profilePictureUnsupportedBridge), findsOneWidget);
    expect(find.text(l10n.profilePictureUnsupportedNoApi), findsOneWidget);
    final whatsapp = tester.widget<ListTile>(
      find.ancestor(
        of: find.text('WhatsApp'),
        matching: find.byType(ListTile),
      ),
    );
    expect(whatsapp.enabled, isFalse);
  });

  testWidgets('applies to Matrix and every supported network', (tester) async {
    final signal = _Bridge();
    final account = await _pump(tester, {
      ChatNetwork.signal: signal,
      ChatNetwork.whatsapp: _Bridge(supported: false),
    });
    final l10n = lookupAppL10n(const Locale('en'));

    await tester.tap(find.text(l10n.profilePictureUseEverywhere));
    await tester.pumpAndSettle();

    expect(account.matrix, [_avatar]);
    expect(signal.sent, [_avatar]);
    expect(find.text(l10n.profilePictureStatusApplied), findsNWidgets(2));
  });

  testWidgets('a failed network shows why and can be retried', (tester) async {
    final telegram = _Bridge(
      failWith: const BridgeException('Photo is too small'),
    );
    await _pump(tester, {ChatNetwork.telegram: telegram});
    final l10n = lookupAppL10n(const Locale('en'));

    await tester.tap(find.text(l10n.profilePictureUseEverywhere));
    await tester.pumpAndSettle();
    expect(
      find.text(l10n.profilePictureStatusFailed('Photo is too small')),
      findsOneWidget,
    );

    telegram.failWith = null;
    await tester.tap(find.text(l10n.profilePictureRetry));
    await tester.pumpAndSettle();

    expect(telegram.sent, [_avatar]);
    expect(find.text(l10n.profilePictureRetry), findsNothing);
  });
}
