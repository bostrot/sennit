import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/main.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// The SimpleX bridge in the real app, photographed step by step, against
/// the local stack of `bridges/simplex/e2e` (no public SimpleX server, no
/// real account):
///
///   bridges/simplex/e2e/run.sh --up        # prints the three addresses
///   cd apps/weft
///   flutter test integration_test/simplex_live_test.dart -d macos \
///     --dart-define=SX_LIVE_HOMESERVER=http://localhost:PORT \
///     --dart-define=SX_LIVE_BRIDGE=http://localhost:PORT/_matrix/provision \
///     --dart-define=SX_LIVE_PEER=ws://localhost:PORT
///
/// Sign-in creates a SimpleX profile on the bridge; the peer (a second
/// simplex-chat in the stack) connects through its address and talks to it.
/// Skipped without the addresses. Screenshots land in the app's temporary
/// directory; the paths are printed.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  const homeserver = String.fromEnvironment('SX_LIVE_HOMESERVER');
  const bridge = String.fromEnvironment('SX_LIVE_BRIDGE');
  const peerUrl = String.fromEnvironment('SX_LIVE_PEER');
  const token = String.fromEnvironment(
    'SX_LIVE_REGISTRATION_TOKEN',
    defaultValue: 'e2e-registration-token',
  );

  final boundary = GlobalKey();
  late Directory shots;

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 300));
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await render.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File(p.join(shots.path, 'simplex-$name.png'));
    await file.writeAsBytes(bytes!.buffer.asUint8List());
    debugPrint('SHOT ${file.path}');
  }

  Future<void> wait(WidgetTester tester, Duration duration) async {
    final end = DateTime.now().add(duration);
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> until(
    WidgetTester tester,
    Finder finder, {
    Duration within = const Duration(seconds: 60),
  }) async {
    final end = DateTime.now().add(within);
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 100));
      if (finder.evaluate().isNotEmpty) return;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    await shot(tester, 'timeout-${DateTime.now().millisecondsSinceEpoch}');
    throw TestFailure('Timed out waiting for $finder');
  }

  testWidgets('SimpleX, live', (tester) async {
    if (homeserver.isEmpty || bridge.isEmpty || peerUrl.isEmpty) {
      markTestSkipped('no SX_LIVE_* addresses');
      return;
    }
    shots = Directory(
      p.join((await getTemporaryDirectory()).path, 'simplex-shots'),
    )..createSync(recursive: true);

    // A fresh account on the local homeserver.
    final user = 'ada${DateTime.now().millisecondsSinceEpoch % 100000}';
    const password = 'simplex-live-password';
    await _register(homeserver, user, password, token);

    final dir = Directory.systemTemp.createTempSync('weft-sx-live-');
    final session = WeftMatrixSession(
      clientName: 'weft-sx-live',
      deviceDisplayName: 'Sennit SimpleX live test',
      databaseOverride: () async => sdk.MatrixSdkDatabase.init(
        'weft-sx-live',
        database: await openWeftSqfliteDatabase(p.join(dir.path, 'db.sqlite')),
      ),
    );
    await session.initialize();
    await session.checkHomeserver(homeserver);
    await session.loginWithPassword(username: user, password: password);
    await session.client.roomsLoading;
    await session.client.oneShotSync();
    await session.client.setProfileField(
      session.client.userID!,
      'displayname',
      {'displayname': 'Ada'},
    );

    final stores = WeftStores.inMemory();
    stores.settings
      ..setBool(WeftSettings.onboardingDone, value: true)
      ..setBool(WeftSettings.walkthroughDone, value: true);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.localesTestValue = [const Locale('en')];

    final overrides = [
      storesProvider.overrideWithValue(stores),
      matrixSessionProvider.overrideWithValue(session),
      bridgeEndpointsProvider.overrideWith(
        (ref) async => {'simplex': Uri.parse(bridge)},
      ),
    ];

    // --- Messengers: sign in to SimpleX -------------------------------------
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: const BridgesScreen(),
          ),
        ),
      ),
    );
    await until(tester, find.text('SimpleX'));
    await until(tester, find.text('Connect'));
    await shot(tester, '1-messengers');

    await tester.tap(find.text('Connect'));
    await until(tester, find.text('Your SimpleX name'));
    await shot(tester, '2-sign-in');
    await tester.enterText(find.byType(TextField).first, 'Ada');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await until(
      tester,
      find.text('SimpleX is connected'),
      within: const Duration(minutes: 2),
    );
    await shot(tester, '3-connected');
    await tester.tap(find.text('Go to my chats'));
    await until(tester, find.text('Your address'));
    await shot(tester, '4-messengers-connected');
    await tester.tap(find.text('Your address'));
    await until(tester, find.text('Your SimpleX address'));
    await wait(tester, const Duration(seconds: 1));
    await shot(tester, '5-address');

    // --- The other person, on SimpleX ----------------------------------------
    final address = await _address(bridge, session.client);
    final peer = await _Peer.connect(peerUrl);
    final userId = (await peer.cmd('/u'))['user']['userId'];
    await peer.cmd(
      '/_profile $userId ${jsonEncode({'displayName': 'Bo', 'fullName': 'Bo Lindqvist'})}',
    );
    await peer.cmd('/connect $address');
    final connected = await peer.next('contactConnected');
    final contactId = connected['contact']['contactId'];
    final first = await peer.cmd(
      '/_send @$contactId json ${jsonEncode([
        {
          'msgContent': {'type': 'text', 'text': 'Hi Ada! Bo here, writing from the SimpleX app 👋'},
          'mentions': {},
        },
      ])}',
    );
    final firstItem = first['chatItems'][0]['chatItem']['meta']['itemId'];
    await peer.cmd(
      '/_send @$contactId json ${jsonEncode([
        {
          'msgContent': {'type': 'text', 'text': 'Does this reach you in *Sennit*?'},
          'mentions': {},
        },
      ])}',
    );

    // Ada answers from Matrix: the portal is the room the bridge made.
    sdk.Room? portal;
    final end = DateTime.now().add(const Duration(minutes: 1));
    while (portal == null && DateTime.now().isBefore(end)) {
      await wait(tester, const Duration(seconds: 1));
      portal = session.client.rooms
          .where((r) => r.lastEvent?.body.contains('Sennit') ?? false)
          .firstOrNull;
    }
    expect(portal, isNotNull, reason: 'the SimpleX chat never arrived');
    await portal!.sendTextEvent(
      'It does! Messages to this profile are relayed by my own server.',
    );
    final answer = await peer.next(
      'newChatItems',
      (event) => jsonEncode(event).contains('It does!'),
    );
    final answerItem = answer['chatItems'][0]['chatItem']['meta']['itemId'];
    await peer.cmd(
      '/_reaction @$contactId $answerItem on ${jsonEncode({'type': 'emoji', 'emoji': '👍'})}',
    );
    await peer.cmd(
      '/_send @$contactId json ${jsonEncode([
        {
          'quotedItemId': answerItem,
          'msgContent': {'type': 'text', 'text': 'Perfect, then I will use this address from now on.'},
          'mentions': {},
        },
      ])}',
    );
    await peer.cmd(
      '/_reaction @$contactId $firstItem on ${jsonEncode({'type': 'emoji', 'emoji': '😀'})}',
    );
    await wait(tester, const Duration(seconds: 4));
    // Bo wrote first, so Sennit holds the chat as a request; accepted the way
    // the requests screen records it.
    await session.client.setAccountDataPerRoom(
      session.client.userID!,
      portal.id,
      kRequestAcceptedType,
      {'accepted': true},
    );

    // --- The inbox and the chat, in the whole app ---------------------------
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: RepaintBoundary(key: boundary, child: const WeftApp()),
      ),
    );
    await until(
      tester,
      find.text('Bo Lindqvist'),
      within: const Duration(minutes: 1),
    );
    await wait(tester, const Duration(seconds: 3));
    await shot(tester, '6-inbox');
    await tester.tap(find.text('Bo Lindqvist').first);
    await until(tester, find.textContaining('use this address'));
    await wait(tester, const Duration(seconds: 3));
    await shot(tester, '7-chat');

    peer.close();
    tester.platformDispatcher.clearLocalesTestValue();
  });
}

Future<void> _register(
  String homeserver,
  String user,
  String password,
  String token,
) async {
  final url = Uri.parse('$homeserver/_matrix/client/v3/register');
  final body = <String, Object?>{'username': user, 'password': password};
  var response = await http.post(url, body: jsonEncode(body));
  final session = (jsonDecode(response.body) as Map)['session'];
  body['auth'] = {
    'type': 'm.login.registration_token',
    'token': token,
    'session': session,
  };
  response = await http.post(url, body: jsonEncode(body));
  if (response.statusCode != 200) {
    throw StateError('register: ${response.statusCode} ${response.body}');
  }
}

/// The address the bridge reports for the new profile.
Future<String> _address(String bridge, sdk.Client client) async {
  final response = await http.get(
    Uri.parse(
      '$bridge/v3/whoami?user_id=${Uri.encodeQueryComponent(client.userID!)}',
    ),
    headers: {'Authorization': 'Bearer ${client.accessToken}'},
  );
  final logins = (jsonDecode(response.body) as Map)['logins'] as List;
  return (logins.single as Map)['profile']['username'] as String;
}

/// simplex-chat's WebSocket API, as far as the peer needs it.
class _Peer {
  _Peer(this._socket) {
    _socket.listen((data) {
      final message = jsonDecode(data as String) as Map;
      final corrId = message['corrId'] as String?;
      final resp = message['resp'] as Map;
      if (corrId != null) {
        _pending.remove(corrId)?.complete(resp);
      } else {
        _events.add(resp);
        _changed.add(null);
      }
    });
  }

  static Future<_Peer> connect(String url) async =>
      _Peer(await WebSocket.connect(url));

  final WebSocket _socket;
  final _pending = <String, Completer<Map>>{};
  final _events = <Map>[];
  final _changed = StreamController<void>.broadcast();
  var _id = 0;
  var _read = 0;

  Future<Map> cmd(String command) {
    final id = '${++_id}';
    final done = Completer<Map>();
    _pending[id] = done;
    _socket.add(jsonEncode({'corrId': id, 'cmd': command}));
    return done.future.timeout(const Duration(minutes: 1));
  }

  /// The next event of [type] (that [where] accepts) after the ones
  /// already read.
  Future<Map> next(String type, [bool Function(Map)? where]) async {
    final end = DateTime.now().add(const Duration(minutes: 1));
    while (DateTime.now().isBefore(end)) {
      while (_read < _events.length) {
        final event = _events[_read++];
        if (event['type'] == type && (where?.call(event) ?? true)) {
          return event;
        }
      }
      await _changed.stream.first.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
    }
    throw StateError('peer: no $type event');
  }

  void close() => unawaited(_socket.close());
}
