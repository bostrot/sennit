import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/attachments/media_shrinker.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A photo sent with a caption is in the chat, as a pending bubble with that
/// caption, from the moment Send is tapped: not only once it has been scaled
/// down, and not only once the server has its bytes.
class _Session extends WeftMatrixSession {
  _Session(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _Shrinker extends MediaShrinker {
  _Shrinker(this._shrink);

  final Future<ShrunkImage?> Function(Uint8List, ShrinkPlan) _shrink;

  @override
  Future<ShrunkImage?> photo(Uint8List bytes, ShrinkPlan plan) =>
      _shrink(bytes, plan);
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

/// A homeserver that keeps the events sent, and refuses them while [refuse].
class _Server {
  int uploads = 0;
  bool refuse = false;
  bool refuseUploads = false;
  final events = <Map<String, Object?>>[];

  http.Client get client => MockClient((request) async {
    if (request.method == 'POST' && request.url.path.endsWith('/upload')) {
      if (refuseUploads) return http.Response('{}', 403);
      uploads++;
      return http.Response(
        jsonEncode({'content_uri': 'mxc://example.org/file$uploads'}),
        200,
      );
    }
    if (request.method == 'PUT' && request.url.path.contains('/send/')) {
      if (refuse) {
        return http.Response(
          jsonEncode({'errcode': 'M_FORBIDDEN', 'error': 'No'}),
          403,
        );
      }
      events.add((jsonDecode(request.body) as Map).cast<String, Object?>());
      return http.Response(
        jsonEncode({'event_id': '\$sent${events.length}'}),
        200,
      );
    }
    if (request.url.path.endsWith('/config')) {
      // Smaller than the photo, so it is scaled down to fit.
      return http.Response(jsonEncode({'m.upload.size': 1000}), 200);
    }
    return http.Response('{}', 200);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const roomId = '!friend:example.org';
  // A PNG larger than the server takes, so it is scaled down before it goes.
  final pngBytes = Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    ...List<int>.filled(4000, 7),
  ]);
  final smaller = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);

  AttachmentSource pick() => AttachmentSource(
    filename: 'beach.png',
    sizeBytes: pngBytes.length,
    header: pngBytes,
    declaredMimeType: 'image/png',
  );

  Future<(MatrixChatRepository, _Server, List<List<UploadTask>>)> open(
    String name, {
    required Future<ShrunkImage?> Function(Uint8List, ShrinkPlan) shrink,
  }) async {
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
    final updates = <List<UploadTask>>[];
    final repository = MatrixChatRepository(
      _Session(client),
      readBytes: (_) async => pngBytes,
      shrinker: _Shrinker(shrink),
      videoPoster: (_) async => null,
      onUploads: updates.add,
    );
    addTearDown(repository.dispose);
    return (repository, server, updates);
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 400 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('the photo and its caption are pending in the chat at once', () async {
    final shrinking = Completer<ShrunkImage?>();
    final (repository, server, updates) = await open(
      'pending-at-once',
      shrink: (_, _) => shrinking.future,
    );
    final chatId = repository.chatForRoom(roomId)!.id;

    await repository.sendAttachment(chatId, pick(), caption: ' look! ');
    await until(() => updates.isNotEmpty);

    // Still being scaled down, and already there to see.
    final pending = updates.last.single;
    expect(pending.state, isNot(UploadState.sent));
    expect(pending.isTerminal, isFalse);
    expect(pending.plan.caption, 'look!');
    expect(server.events, isEmpty);

    shrinking.complete(ShrunkImage(bytes: smaller, mimeType: 'image/jpeg'));
    await until(() => server.events.isNotEmpty);

    // It goes as the scaled-down copy, under the same task and caption.
    final seen = {for (final tasks in updates) ...tasks.map((t) => t.id)};
    expect(seen, hasLength(1));
    final last = updates.lastWhere(
      (tasks) => tasks.isNotEmpty && tasks.single.state == UploadState.sent,
    );
    expect(last.single.plan.filename, 'beach.jpg');
    expect(last.single.plan.sizeBytes, smaller.length);
    expect(server.events.single['body'], 'look!');
    expect(server.events.single['filename'], 'beach.jpg');
    expect(server.events.single['msgtype'], 'm.image');
  });

  test(
    'a message that is refused says so in the chat, and Retry sends it',
    () async {
      final (repository, server, updates) = await open(
        'pending-event-fails',
        shrink: (_, _) async =>
            ShrunkImage(bytes: smaller, mimeType: 'image/jpeg'),
      );
      final chatId = repository.chatForRoom(roomId)!.id;
      server.refuse = true;

      await repository.sendAttachment(chatId, pick(), caption: 'look');
      await until(
        () =>
            repository.sendFailures.values.firstOrNull ==
            SendFailure.notAllowed,
      );
      await until(() => updates.last.isEmpty);

      // It is a message by now, and has the one way to send it again.
      expect(updates.last, isEmpty, reason: 'no second bubble');
      expect(repository.sendFailures, hasLength(1));
      expect(server.uploads, 1);

      server.refuse = false;
      await repository.retryFailedSend(
        roomId,
        repository.sendFailures.keys.single,
      );

      expect(server.uploads, 1, reason: 'the bytes are not uploaded twice');
      expect(server.events.single['body'], 'look');
      expect(repository.sendFailures, isEmpty);
    },
  );

  test('a failed upload is cleared off the chat by its close button', () async {
    final (repository, server, updates) = await open(
      'pending-dismiss',
      shrink: (_, _) async =>
          ShrunkImage(bytes: smaller, mimeType: 'image/jpeg'),
    );
    final chatId = repository.chatForRoom(roomId)!.id;
    server.refuseUploads = true;

    await repository.sendAttachment(chatId, pick());
    await until(
      () =>
          updates.isNotEmpty &&
          updates.last.isNotEmpty &&
          updates.last.single.state == UploadState.failed,
    );

    await repository.cancelUpload(updates.last.single.id);

    expect(updates.last, isEmpty);
  });
}
