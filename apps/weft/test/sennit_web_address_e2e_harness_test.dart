import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/services/web/pairing_registry.dart';
import 'package:weft/services/web/relay_connection.dart';
import 'package:weft/services/web/relay_lines.dart';
import 'package:weft/services/web/sennit_web_server.dart';
import 'package:weft_remote/weft_remote.dart';
import 'package:weft_store/weft_store.dart';

import 'support/stand_in_relay.dart';

/// The phone and the relay for `tooling/web/e2e/new_address.mjs`: serves a
/// built Sennit Web bundle with demo chats through a stand-in relay on this
/// machine, and does what the script asks for.
///
/// Skipped unless `SENNIT_WEB_E2E_BUNDLE` names a `flutter build web` output.
/// `SENNIT_WEB_E2E_OLD_BUNDLE` may name one of an earlier version. Control, on
/// [_controlPort]; nothing here is printed, since answers carry addresses:
///
/// * `GET /state`: where the phone is, how many pages are at which address,
///   and what the settings screen would say;
/// * `POST /pair`: a pairing link through the relay;
/// * `POST /new?once=0|1`: a new address; whether there is one;
/// * `POST /end`: end the old address;
/// * `POST /restart?old=0|1`: the app ends and starts again, with the earlier
///   version's files if asked;
/// * `POST /relay?new=0|1`: whether the relay takes phones it does not have;
/// * `POST /drop?back=0|1`: the relay hangs up on the phone at its newest
///   address and turns it away there, or takes it again;
/// * `POST /away?on=0|1`: pages load, but do not reach the phone;
/// * `POST /anew`: the phone is set up anew, with another key;
/// * `POST /forget`: remove all browsers;
/// * `POST /quit`: stop.
const int _relayPort = 8795;
const int _controlPort = 8794;

void main() {
  final bundle = Platform.environment['SENNIT_WEB_E2E_BUNDLE'];
  final oldBundle = Platform.environment['SENNIT_WEB_E2E_OLD_BUNDLE'];

  test(
    'serves Sennit Web for the browser test of a new address',
    () async {
      final db = WeftDatabase.openAt(':memory:');
      final registry = PairingRegistry(SettingsStore(db));
      final keychain = _Keychain();
      var phoneKey = await StaticKey.generate();
      final relay = await StandInRelay.start(port: _relayPort);

      late SennitWebServer server;
      late RelayLines lines;
      Future<void> start({bool isOld = false}) async {
        server = SennitWebServer(
          bundle: Directory(isOld ? oldBundle! : bundle!),
          key: phoneKey,
          registry: registry,
          repository: () => DemoChatRepository(uploadTick: Duration.zero),
          deviceName: 'Pixel 9',
          checkGap: const Duration(seconds: 2),
        );
        lines = RelayLines(
          relay: relay.url,
          server: server,
          secrets: keychain,
          onChange: () {},
          patience: const Duration(seconds: 3),
          gap: const Duration(seconds: 2),
        );
        await lines.start();
      }

      await start();
      final quit = Completer<void>();
      final control = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        _controlPort,
      );
      control.listen((request) async {
        bool isOn(String name) => request.uri.queryParameters[name] == '1';
        Object? answer = true;
        switch (request.uri.path) {
          case '/state':
            final pages = <String, int>{};
            for (final page in server.sessions) {
              if (page.line case final RelayConnection line when page.isIn) {
                pages[line.address.path] = (pages[line.address.path] ?? 0) + 1;
              }
            }
            answer = {
              'connected': lines.status == RelayStatus.connected,
              'path': lines.address?.path,
              'open': relay.paths.toList(),
              'pages': pages,
              'paired': registry.browsers.length,
              'twoPlaces': registry.browsers
                  .where((b) => b.twoPlaces != null)
                  .length,
              'needCode': lines.move.needCode.length,
              'hasOld': lines.move.oldUntil != null,
              'hasFailed': lines.move.hasFailed,
            };
          case '/pair':
            answer =
                '${lines.address!.replace(fragment: 'p=${phoneKey.publicId}&t=${registry.issueToken()}')}';
          case '/new':
            answer = await lines.newAddress(atOnce: isOn('once'));
          case '/end':
            await lines.endOldAddress();
          case '/restart':
            await lines.stop();
            await server.stop();
            await start(isOld: isOn('old'));
          case '/relay':
            relay.takesNoNew = !isOn('new');
          case '/drop':
            final newest = lines.address!.path.replaceAll('/', '');
            relay.refuses = isOn('back') ? null : newest;
            if (!isOn('back')) relay.drop(newest);
          case '/away':
            relay.holdsPages = isOn('on');
          case '/anew':
            await lines.stop();
            await server.stop();
            phoneKey = await StaticKey.generate();
            for (final browser in registry.browsers) {
              registry.revoke(browser.key);
            }
            await start();
          case '/forget':
            for (final browser in registry.browsers) {
              registry.revoke(browser.key);
              server.disconnect(browser.key);
            }
          case '/quit':
            if (!quit.isCompleted) quit.complete();
        }
        request.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(answer));
        await request.response.close();
      });
      // ignore: avoid_print
      print('sennit-web-e2e: ready');
      await quit.future;
      await control.close(force: true);
      await lines.stop();
      await server.stop();
      await relay.stop();
      db.dispose();
    },
    timeout: const Timeout(Duration(minutes: 10)),
    skip: bundle == null ? 'needs SENNIT_WEB_E2E_BUNDLE' : false,
  );
}

class _Keychain extends SecretStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }

  @override
  Future<void> writeSaved(String key, String value) => write(key, value);
}
