import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/services/web/pairing_registry.dart';
import 'package:weft/services/web/sennit_web_server.dart';
import 'package:weft_remote/weft_remote.dart';
import 'package:weft_store/weft_store.dart';

import 'support/line_to_phone.dart';

/// The phone half of `tooling/web/e2e/pairing.mjs`: serves a built Sennit Web
/// bundle with demo chats, as the phone would, and lets the browser script
/// answer the pairing prompt the way a user would on the phone.
///
/// Skipped unless `SENNIT_WEB_E2E_BUNDLE` names a `flutter build web` output;
/// the script sets it. Control, on [_controlPort]:
///
/// * `GET /prompt` — the choices the phone offers, once a browser asked;
/// * `POST /choose?code=N` — pick N ("None of these" is -1);
/// * `POST /crowd?on=1` — as many other browsers as the phone takes are in,
///   and leave again with `on=0`;
/// * `GET /paired` — the paired browsers;
/// * `POST /forget` — remove all paired browsers;
/// * `GET /places` — how many browsers were open in two places at once, and
///   how many pages are connected;
/// * `POST /quit` — stop.
const int _webPort = 8797;
const int _controlPort = 8798;

void main() {
  final bundle = Platform.environment['SENNIT_WEB_E2E_BUNDLE'];

  test(
    'serves Sennit Web for the browser pairing test',
    () async {
      final db = WeftDatabase.openAt(':memory:');
      final registry = PairingRegistry(SettingsStore(db));
      PairingPrompt? prompt;
      final phoneKey = await StaticKey.generate();
      final crowd = <LineToPhone>[];
      final server = SennitWebServer(
        bundle: Directory(bundle!),
        key: phoneKey,
        registry: registry,
        repository: () => DemoChatRepository(uploadTick: Duration.zero),
        deviceName: 'Pixel 9',
        port: _webPort,
        // On the network, so the browser can open it on a LAN address: a
        // page there is not a secure context, which is the case to test.
        askToPair: (p) => prompt = p,
        checkGap: const Duration(seconds: 2),
        pingEvery: const Duration(seconds: 3),
      );
      await server.start();
      final quit = Completer<void>();
      final control = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        _controlPort,
      );
      control.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch (request.uri.path) {
          case '/prompt':
            final p = prompt;
            response.write(
              jsonEncode(
                p == null || p.answered
                    ? null
                    : {'browser': p.browserName, 'choices': p.choices},
              ),
            );
          case '/choose':
            final code = int.parse(request.uri.queryParameters['code']!);
            prompt?.choose(code);
            response.write('true');
          case '/crowd':
            if (request.uri.queryParameters['on'] == '1') {
              final other = await StaticKey.generate();
              registry.pair(other.publicId, 'Firefox');
              for (var i = 0; i < SennitWebServer.mostBrowsers; i++) {
                final line = LineToPhone(server, address: '10.0.0.1');
                await line.getIn(other, phoneKey);
                crowd.add(line);
              }
              registry.revoke(other.publicId);
            }
            if (request.uri.queryParameters['on'] == '0') {
              for (final line in crowd) {
                await line.close();
              }
            }
            response.write('${server.sessions.length}');
          case '/paired':
            response.write(
              jsonEncode([for (final b in registry.browsers) b.name]),
            );
          case '/forget':
            for (final browser in registry.browsers) {
              registry.revoke(browser.key);
              server.disconnect(browser.key);
            }
            response.write('true');
          case '/places':
            response.write(
              jsonEncode({
                'twoPlaces': registry.browsers
                    .where((b) => b.twoPlaces != null)
                    .length,
                'pages': server.sessions.length,
              }),
            );
          case '/quit':
            response.write('true');
            if (!quit.isCompleted) quit.complete();
          default:
            response.statusCode = HttpStatus.notFound;
        }
        await response.close();
      });
      // ignore: avoid_print
      print('sennit-web-e2e: ready on $_webPort, control on $_controlPort');
      await quit.future;
      await control.close(force: true);
      await server.stop();
      db.dispose();
    },
    timeout: const Timeout(Duration(minutes: 10)),
    skip: bundle == null ? 'needs SENNIT_WEB_E2E_BUNDLE' : false,
  );
}
