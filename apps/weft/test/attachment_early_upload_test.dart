import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A file picked in the preview sheet starts uploading while the caption is
/// written, and the send then only has the event left to do.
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

/// A homeserver that counts uploads and keeps the events sent.
class _Server {
  int uploads = 0;
  final events = <Map<String, Object?>>[];

  http.Client get client => MockClient((request) async {
    if (request.method == 'POST' && request.url.path.endsWith('/upload')) {
      uploads++;
      return http.Response(
        jsonEncode({'content_uri': 'mxc://example.org/file$uploads'}),
        200,
      );
    }
    if (request.method == 'PUT' && request.url.path.contains('/send/')) {
      events.add((jsonDecode(request.body) as Map).cast<String, Object?>());
      return http.Response(
        jsonEncode({'event_id': '\$sent${events.length}'}),
        200,
      );
    }
    return http.Response('{}', 200);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const roomId = '!friend:example.org';
  final fileBytes = Uint8List.fromList(utf8.encode('minutes of the meeting'));

  AttachmentSource pick() => AttachmentSource(
    filename: 'minutes.txt',
    sizeBytes: fileBytes.length,
    header: fileBytes,
    declaredMimeType: 'text/plain',
  );

  Future<(MatrixChatRepository, _Server)> open(String name) async {
    final server = _Server();
    final client =
        _SignedInClient(
            name,
            database: await sdk.MatrixSdkDatabase.init(
              name,
              database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
            ),
            httpClient: server.client,
          )
          ..homeserver = Uri.parse('https://example.org')
          ..accessToken = 'token';
    client.rooms.add(
      sdk.Room(
        id: roomId,
        client: client,
        summary: sdk.RoomSummary.fromJson({
          'm.joined_member_count': 2,
          'm.invited_member_count': 0,
          'm.heroes': ['@friend:example.org'],
        }),
      ),
    );
    final repository = MatrixChatRepository(
      _Session(client),
      readBytes: (_) async => fileBytes,
    );
    addTearDown(repository.dispose);
    return (repository, server);
  }

  Future<void> settle(_Server server, {required int events}) async {
    for (var i = 0; i < 200 && server.events.length < events; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('the upload starts before Send and is not repeated by it', () async {
    final (repository, server) = await open('early-upload-send');
    final chatId = repository.chatForRoom(roomId)!.id;
    final source = pick();

    repository.prepareAttachments(chatId, [source]);
    for (var i = 0; i < 200 && server.uploads == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(server.uploads, 1, reason: 'uploading while the caption is typed');
    expect(server.events, isEmpty, reason: 'nothing is in the chat yet');

    await repository.sendAttachment(chatId, source, caption: 'for Friday');
    await settle(server, events: 1);

    expect(server.uploads, 1, reason: 'Send reuses the early upload');
    expect(server.events, hasLength(1));
    expect(server.events.single['url'], 'mxc://example.org/file1');
    expect(server.events.single['body'], 'for Friday');
    expect(server.events.single['filename'], 'minutes.txt');
  });

  test('a send that comes before the early upload ends waits for it', () async {
    final (repository, server) = await open('early-upload-race');
    final chatId = repository.chatForRoom(roomId)!.id;
    final source = pick();

    repository.prepareAttachments(chatId, [source]);
    await repository.sendAttachment(chatId, source);
    await settle(server, events: 1);

    expect(server.uploads, 1);
    expect(server.events.single['url'], 'mxc://example.org/file1');
  });

  test('backing out sends nothing, and a later pick uploads anew', () async {
    final (repository, server) = await open('early-upload-discard');
    final chatId = repository.chatForRoom(roomId)!.id;
    final first = pick();

    repository
      ..prepareAttachments(chatId, [first])
      ..discardPreparedAttachments([first]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.events, isEmpty);
    final afterDiscard = server.uploads;

    // The same file picked again is a new source: it uploads by itself.
    final second = pick();
    await repository.sendAttachment(chatId, second);
    await settle(server, events: 1);
    expect(server.uploads, afterDiscard + 1);
    expect(server.events, hasLength(1));
  });

  test('a file sent without the sheet uploads the usual way', () async {
    final (repository, server) = await open('early-upload-none');
    final chatId = repository.chatForRoom(roomId)!.id;

    await repository.sendAttachment(chatId, pick());
    await settle(server, events: 1);

    expect(server.uploads, 1);
    expect(server.events, hasLength(1));
  });
}
