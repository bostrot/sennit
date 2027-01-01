import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/encryption/olm_manager.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/calendar_file_sender.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A file is prepared for what its room is, so it waits until that is known.
const _roomId = '!friend:example.org';

class _Olm extends Fake implements OlmManager {
  @override
  int get maxNumberOfOneTimeKeys => 100;
}

class _Encryption extends Fake implements Encryption {
  @override
  bool get enabled => true;

  @override
  OlmManager get olmManager => _Olm();

  @override
  Future<Map<String, dynamic>> encryptGroupMessagePayload(
    String roomId,
    Map<String, dynamic> payload, {
    String type = 'm.room.message',
  }) async => {'algorithm': 'm.megolm.v1.aes-sha2', 'ciphertext': payload};

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _SignedIn extends sdk.Client {
  _SignedIn(super.name, {required super.database, super.httpClient});

  @override
  String? get userID => '@me:example.org';

  @override
  Encryption? get encryption => _Encryption();
}

class _Client extends _SignedIn with HeldSends {
  _Client(super.name, {required super.database, super.httpClient});

  Duration wait = const Duration(minutes: 5);

  @override
  Duration get roomSyncWait => wait;
}

class _Session extends WeftMatrixSession {
  _Session(this.client);

  @override
  final sdk.Client client;

  @override
  bool get isInitialized => true;
}

class _Server {
  /// The room's encryption as the server has it.
  http.Response Function() encryption = _plain;

  static http.Response _plain() =>
      http.Response(jsonEncode({'errcode': 'M_NOT_FOUND'}), 404);

  static http.Response encrypted() =>
      http.Response(jsonEncode({'algorithm': 'm.megolm.v1.aes-sha2'}), 200);

  final uploads = <Uint8List>[];
  final events = <Map<String, Object?>>[];

  /// Holds the answers to uploads back.
  Completer<void>? answering;

  late final http.Client client = MockClient((request) async {
    final path = Uri.decodeFull(request.url.path);
    if (path.contains('/state/m.room.encryption')) return encryption();
    if (path.endsWith('/versions')) {
      return http.Response(
        jsonEncode({
          'versions': ['v1.11'],
        }),
        200,
      );
    }
    if (path.endsWith('/upload')) {
      uploads.add(request.bodyBytes);
      final uri = 'mxc://example.org/file${uploads.length}';
      await answering?.future;
      return http.Response(jsonEncode({'content_uri': uri}), 200);
    }
    if (path.contains('/send/')) {
      final body = (jsonDecode(request.body) as Map).cast<String, Object?>();
      events.add((body['ciphertext'] as Map?)?.cast<String, Object?>() ?? body);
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

  // A picture's header, so that a preview is made and uploaded too.
  final bytes = Uint8List.fromList([
    0xFF, 0xD8, 0xFF, 0xE0, //
    ...utf8.encode('not much of a picture'),
    // Smaller ones get no preview.
    ...List.filled(70000, 7),
  ]);
  final preview = Uint8List.fromList(utf8.encode('the small one'));

  Uint8List reversed(Uint8List plain) =>
      Uint8List.fromList(plain.reversed.toList());

  late _Server server;
  late _Client client;
  late MatrixChatRepository chats;
  late List<UploadTask> tasks;
  var opened = 0;

  AttachmentSource pick() => AttachmentSource(
    filename: 'waves.jpg',
    sizeBytes: bytes.length,
    header: bytes,
    asFile: false,
    quality: MediaQuality.original,
  );

  MatrixAttachmentTransport transportOf(sdk.Client client) =>
      MatrixAttachmentTransport(
        session: MatrixApiSession.forClient(client),
        encryptor: (plain) async => sdk.EncryptedFile(
          data: reversed(plain),
          k: 'key',
          iv: 'iv',
          sha256: 'hash',
        ),
        rasteriser: (_, _) async => RasterisedThumbnail(
          bytes: preview,
          dimensions: const MediaDimensions(8, 8),
        ),
      );

  setUp(() async {
    server = _Server();
    final name = 'room-state-${opened++}';
    client =
        _Client(
            name,
            database: await sdk.MatrixSdkDatabase.init(
              name,
              database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
            ),
            httpClient: server.client,
          )
          ..homeserver = Uri.parse('https://example.org')
          ..accessToken = 'token';
    client.rooms.add(sdk.Room(id: _roomId, client: client));
    tasks = const [];
    chats = MatrixChatRepository(
      _Session(client),
      transport: transportOf(client),
      readBytes: (_) async => Uint8List.fromList(bytes),
      onUploads: (now) => tasks = now,
    );
    addTearDown(chats.dispose);
  });

  void encrypt() {
    final room = client.rooms.single;
    room.setState(
      sdk.Event(
        type: 'm.room.encryption',
        stateKey: '',
        content: {'algorithm': 'm.megolm.v1.aes-sha2'},
        eventId: r'$encryption',
        senderId: '@me:example.org',
        originServerTs: DateTime(2026),
        room: room,
      ),
    );
  }

  void synced() => client.onSyncStatus.add(
    const sdk.SyncStatusUpdate(sdk.SyncStatus.finished),
  );

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 150));

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue);
  }

  /// What the server was given, in words.
  List<String> named([Iterable<Uint8List>? uploads]) => [
    for (final upload in uploads ?? server.uploads)
      switch (upload) {
        _ when listEquals(upload, bytes) => 'file',
        _ when listEquals(upload, preview) => 'preview',
        _ when listEquals(upload, reversed(bytes)) => 'encrypted file',
        _ when listEquals(upload, reversed(preview)) => 'encrypted preview',
        _ => '${upload.length} bytes',
      },
  ];

  /// Neither the file nor its preview is among [uploads] as it is.
  void expectEncrypted(Iterable<Uint8List> uploads) {
    expect(named(uploads), ['encrypted preview', 'encrypted file']);
  }

  void expectEncryptedEvent(Map<String, Object?> event) {
    expect(event['url'], isNull);
    expect(event['file'], isA<Map<Object?, Object?>>());
    final info = event['info']! as Map;
    expect(info['thumbnail_url'], isNull);
    expect(info['thumbnail_file'], isA<Map<Object?, Object?>>());
  }

  for (final voice in [false, true]) {
    test('a ${voice ? 'voice message' : 'picture'} waits for a room that is '
        'not synced yet', () async {
      server.encryption = _Server.encrypted;
      await chats.sendAttachment(
        _roomId,
        pick(),
        isVoiceNote: voice,
        durationMs: voice ? 1000 : null,
      );
      await settle();
      synced();
      await settle();
      expect(server.uploads, isEmpty);
      expect(tasks.single.state, UploadState.queued);
      expect(tasks.single.attempts, 0);

      encrypt();
      synced();
      await until(() => server.events.isNotEmpty);
      expect(server.events.single['url'], isNull);
      expect(named(), isNot(contains('file')));
      if (!voice) {
        expectEncrypted(server.uploads);
        expectEncryptedEvent(server.events.single);
      }
    });
  }

  test('a file waits for a room that is not joined yet', () async {
    server.encryption = () =>
        http.Response(jsonEncode({'errcode': 'M_FORBIDDEN'}), 403);
    await chats.sendAttachment(_roomId, pick());
    await settle();
    expect(server.uploads, isEmpty);

    // Joined, and not encrypted.
    server.encryption = _Server._plain;
    synced();
    await until(() => server.events.isNotEmpty);
    expect(named(), ['preview', 'file']);
    expect(server.events.single['url'], startsWith('mxc://'));
  });

  test('a file waits for an answer without a connection', () async {
    server.encryption = () => throw const SocketException('offline');
    await chats.sendAttachment(_roomId, pick());
    await settle();
    expect(server.uploads, isEmpty);
    expect(tasks.single.state, UploadState.queued);

    server.encryption = _Server._plain;
    synced();
    await until(() => server.events.isNotEmpty);
    expect(server.events, hasLength(1));
  });

  test('a file does not wait for ever', () async {
    client.wait = Duration.zero;
    server.encryption = _Server.encrypted;
    await chats.sendAttachment(_roomId, pick());
    await until(() => tasks.singleOrNull?.state == UploadState.failed);
    expect(server.uploads, isEmpty);
    expect(tasks.single.failure, isNull);
  });

  test('a file waits whatever the room state says', () async {
    server.encryption = () => http.Response('{}', 200);
    await chats.sendAttachment(_roomId, pick());
    await settle();
    expect(server.uploads, isEmpty);
    encrypt();
    synced();
    await until(() => server.events.isNotEmpty);
    expectEncrypted(server.uploads);
  });

  for (final (name, answer) in [
    ('an error page', () => http.Response('<html></html>', 502)),
    ('a refusal that is a page', () => http.Response('<html></html>', 403)),
    ('a page', () => http.Response('<html></html>', 200)),
  ]) {
    test('a file does not wait for ever for $name', () async {
      client.wait = const Duration(milliseconds: 400);
      server.encryption = answer;
      await chats.sendAttachment(_roomId, pick());
      await settle();
      expect(tasks.single.state, UploadState.queued);
      // Without a connection the time stands still.
      client.onSyncStatus.add(const sdk.SyncStatusUpdate(sdk.SyncStatus.error));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      synced();
      await settle();
      expect(tasks.single.state, UploadState.queued);

      await Future<void>.delayed(const Duration(milliseconds: 400));
      synced();
      await until(() => tasks.singleOrNull?.state == UploadState.failed);
      expect(server.uploads, isEmpty);

      // By hand it has the whole time again.
      await chats.retryUpload(tasks.single.id);
      await settle();
      expect(tasks.single.state, UploadState.queued);
    });
  }

  test('a file in a room joined late has the whole time', () async {
    client.wait = const Duration(milliseconds: 300);
    server.encryption = () =>
        http.Response(jsonEncode({'errcode': 'M_FORBIDDEN'}), 403);
    await chats.sendAttachment(_roomId, pick());
    await Future<void>.delayed(const Duration(milliseconds: 400));
    synced();
    await until(() => tasks.singleOrNull?.state == UploadState.failed);

    await chats.sendAttachment(_roomId, pick());
    await settle();
    expect(tasks.last.state, UploadState.queued);
  });

  test('a file prepared before the room was encrypted is prepared '
      'again', () async {
    server.answering = Completer();
    await chats.sendAttachment(_roomId, pick());
    await until(() => server.uploads.isNotEmpty);
    encrypt();
    server.answering!.complete();
    await until(() => server.events.isNotEmpty);
    expectEncryptedEvent(server.events.single);
    expectEncrypted(server.uploads.skip(server.uploads.length - 2));
    await settle();
    expect(server.events, hasLength(1));
    expect(tasks, isEmpty);
  });

  test('the preview sheet uploads nothing before that is known', () async {
    server.encryption = _Server.encrypted;
    final source = pick();
    chats.prepareAttachments(_roomId, [source]);
    await settle();
    expect(server.uploads, isEmpty);

    await chats.sendAttachment(_roomId, source);
    encrypt();
    synced();
    await until(() => server.events.isNotEmpty);
    expectEncrypted(server.uploads);
    expectEncryptedEvent(server.events.single);
  });

  test('an invitation goes without its file until that is known', () async {
    server.encryption = _Server.encrypted;
    final sender = CalendarFileSender(
      client,
      transportOf(client).preparePayload,
    );
    Future<Map<String, Object?>?> file() =>
        sender.fileContent(client.rooms.single, {
          'uid': 'x@example.org',
          'title': 'Games',
          'start': '2027-01-09T17:00:00Z',
          'end': '2027-01-09T19:00:00Z',
        });
    expect(await file(), isNull);
    expect(server.uploads, isEmpty);
    encrypt();
    expect((await file())!['file'], isA<Map<Object?, Object?>>());
  });
}
