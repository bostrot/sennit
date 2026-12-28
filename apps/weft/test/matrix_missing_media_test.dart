import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/missing_media_source.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Which attachments the server no longer has, and loading them from a new
/// address. All names, files and keys are invented.
class _Session extends WeftMatrixSession {
  _Session(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _SignedInClient extends sdk.Client {
  _SignedInClient(
    super.clientName, {
    required super.database,
    super.httpClient,
  });

  @override
  String? get userID => '@me:example.org';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const roomId = '!friend:example.org';
  const plain = r'$plain';
  const encrypted = r'$encrypted';
  final picture = Uint8List.fromList(utf8.encode('an invented picture'));

  final events = <String, Map<String, Object?>>{
    plain: {
      'msgtype': 'm.image',
      'body': 'photo.jpg',
      'url': 'mxc://example.org/old',
    },
    encrypted: {
      'msgtype': 'm.image',
      'body': 'photo.jpg',
      'file': {
        'url': 'mxc://example.org/oldcipher',
        'v': 'v2',
        'iv': 'AAAAAAAAAAAAAAAAAAAAAA',
        'key': {
          'alg': 'A256CTR',
          'ext': true,
          'k': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
          'key_ops': ['encrypt', 'decrypt'],
          'kty': 'oct',
        },
        'hashes': {'sha256': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'},
      },
    },
  };

  late Map<String, http.Response> files;
  late List<http.BaseRequest> downloads;
  late bool offline;

  Future<MatrixChatRepository> open(String name) async {
    files = {};
    downloads = [];
    offline = false;
    final client =
        _SignedInClient(
            name,
            database: await sdk.MatrixSdkDatabase.init(
              name,
              database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
            ),
            httpClient: MockClient((request) async {
              final path = request.url.pathSegments;
              if (path.contains('download')) {
                downloads.add(request);
                if (offline) throw http.ClientException('offline');
                return files[path.last] ??
                    http.Response('{"errcode":"M_NOT_FOUND"}', 404);
              }
              if (path.last == 'versions') {
                return http.Response('{"versions":["v1.11"]}', 200);
              }
              if (path.contains('event')) {
                final id = path.last;
                return http.Response(
                  jsonEncode({
                    'event_id': id,
                    'type': 'm.room.message',
                    'sender': '@friend:example.org',
                    'origin_server_ts': 1700000000000,
                    'content': events[id],
                  }),
                  200,
                );
              }
              return http.Response('{}', 200);
            }),
          )
          ..homeserver = Uri.parse('https://example.org')
          ..accessToken = 'token';
    client.rooms.add(sdk.Room(id: roomId, client: client));
    final repository = MatrixChatRepository(_Session(client));
    addTearDown(repository.dispose);
    return repository;
  }

  test('only a "not found" counts as missing', () async {
    final repository = await open('probe');
    expect(
      await repository.probeMedia(roomId, plain),
      MediaAvailability.missing,
    );
    expect(
      await repository.probeMedia(roomId, encrypted),
      MediaAvailability.missing,
    );
    files['old'] = http.Response('slow bridge', 504);
    expect(
      await repository.probeMedia(roomId, plain),
      MediaAvailability.unknown,
    );
    files['old'] = http.Response.bytes(picture, 200);
    expect(
      await repository.probeMedia(roomId, plain),
      MediaAvailability.available,
    );
    offline = true;
    expect(
      await repository.probeMedia(roomId, plain),
      MediaAvailability.unknown,
    );
    expect(
      await repository.probeMedia('!unknown:example.org', plain),
      MediaAvailability.unknown,
    );
  });

  for (final event in [plain, encrypted]) {
    test('$event loads from its new address, without a key', () async {
      final repository = await open('recovered-$event');
      expect(await repository.attachmentBytes(roomId, event), isNull);

      files['new'] = http.Response.bytes(picture, 200);
      expect(
        await repository.useRecoveredMedia(
          roomId,
          event,
          'mxc://media.example.org/new',
        ),
        MediaAvailability.available,
      );
      expect(await repository.attachmentBytes(roomId, event), picture);
      expect(
        await repository.attachmentBytes(roomId, event, thumbnail: false),
        picture,
      );
      final location = await repository.attachmentLocation(roomId, event);
      expect(location!.url.path, endsWith('/media.example.org/new'));
      expect(location.decrypt, isNull, reason: 'the new file is not encrypted');
      expect(location.headers['authorization'], 'Bearer token');
      expect(
        downloads.map((request) => request.url.host).toSet(),
        {'example.org'},
        reason: 'the token only goes to the own homeserver',
      );
    });
  }

  test('an address without a file is not kept', () async {
    final repository = await open('bad-address');
    expect(
      await repository.useRecoveredMedia(
        roomId,
        plain,
        'mxc://media.example.org/new',
      ),
      MediaAvailability.missing,
    );
    files['old'] = http.Response.bytes(picture, 200);
    expect(await repository.attachmentBytes(roomId, plain), picture);
  });
}
