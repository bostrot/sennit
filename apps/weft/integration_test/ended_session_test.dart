import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft_matrix/weft_matrix.dart';

/// A session the server ended, with real encryption, against the local
/// Synapse from `tooling/docker`: an encrypted message sent before must still
/// be readable after signing in again, and so must one sent since.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const homeserver = String.fromEnvironment(
    'WEFT_HOMESERVER',
    defaultValue: 'localhost:8008',
  );
  const password = 'an-invented-password';

  final root = Directory.systemTemp.createTempSync('weft-ended-');
  tearDownAll(() => root.deleteSync(recursive: true));

  Future<WeftMatrixSession> open(String name) async {
    final session = WeftMatrixSession(
      clientName: name,
      accountCheckTimeout: const Duration(seconds: 2),
      databaseOverride: () async => sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(p.join(root.path, name)),
      ),
    );
    await session.initialize();
    addTearDown(session.dispose);
    return session;
  }

  /// Ends [session] on the server without this device knowing, which deletes
  /// the device and its keys there.
  Future<void> endOnServer(WeftMatrixSession session) async {
    final http = HttpClient();
    final request = await http.postUrl(
      Uri.parse('http://$homeserver/_matrix/client/v3/logout'),
    );
    request.headers
      ..contentType = ContentType.json
      ..set('authorization', 'Bearer ${session.client.accessToken}');
    request.write(jsonEncode(const <String, Object?>{}));
    expect((await request.close()).statusCode, 200);
    http.close(force: true);
  }

  Future<void> until(bool Function() done, String what) async {
    final end = DateTime.now().add(const Duration(seconds: 40));
    while (!done()) {
      if (DateTime.now().isAfter(end)) fail('waited for $what');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<String?> textOf(sdk.Client client, String roomId, String id) async {
    final room = client.getRoomById(roomId);
    if (room == null) return null;
    var event = await room.getEventById(id);
    if (event?.type == sdk.EventTypes.Encrypted) {
      event = await client.encryption!.decryptRoomEvent(event!);
    }
    return event?.type == sdk.EventTypes.Message ? event!.body : null;
  }

  for (final restarted in [false, true]) {
    test('encrypted messages outlive an ended session'
        '${restarted ? ' and a restart' : ''}', () async {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final ada = 'ada$stamp';
      final ben = 'ben$stamp';
      var phone = await open('phone$stamp');
      await phone.checkHomeserver(homeserver);
      await phone.register(username: ada, password: password);
      final friend = await open('friend$stamp');
      await friend.checkHomeserver(homeserver);
      await friend.register(username: ben, password: password);

      final room = await friend.client.createRoom(
        invite: [phone.client.userID!],
        initialState: [
          sdk.StateEvent(
            type: sdk.EventTypes.Encryption,
            stateKey: '',
            content: {'algorithm': 'm.megolm.v1.aes-sha2'},
          ),
        ],
      );
      await until(
        () => phone.client.getRoomById(room) != null,
        'the invitation',
      );
      await phone.client.joinRoom(room);
      await until(
        () => friend.client.getRoomById(room)?.summary.mJoinedMemberCount == 2,
        'the join',
      );
      final before = (await friend.client
          .getRoomById(room)!
          .sendTextEvent('before'))!;
      String? read;
      Future<void> readable(String id, String text) async {
        final end = DateTime.now().add(const Duration(seconds: 40));
        do {
          read = await textOf(phone.client, room, id);
          await Future<void>.delayed(const Duration(milliseconds: 200));
        } while (read != text && DateTime.now().isBefore(end));
        expect(read, text);
      }

      await readable(before, 'before');
      final device = phone.client.deviceID;
      final identity = phone.client.identityKey;
      expect(identity, isNotEmpty);

      await endOnServer(phone);
      await until(
        () => phone.state == WeftSessionState.softLoggedOut,
        'the session to end',
      );
      if (restarted) {
        await phone.dispose();
        phone = await open('phone$stamp');
        expect(phone.state, WeftSessionState.softLoggedOut);
      }

      await phone.checkHomeserver(homeserver);
      await phone.loginWithPassword(username: ada, password: password);
      expect(phone.client.deviceID, device);
      expect(phone.client.identityKey, identity);
      await readable(before, 'before');

      // Nobody can write to a device they do not know is back.
      await until(
        () =>
            friend
                .client
                .userDeviceKeys[phone.client.userID!]
                ?.deviceKeys[device]
                ?.curve25519Key ==
            identity,
        'the friend to see the device again',
      );
      final after = (await friend.client
          .getRoomById(room)!
          .sendTextEvent('after'))!;
      await readable(after, 'after');
    });
  }
}
