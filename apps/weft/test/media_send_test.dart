import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/attachments/media_shrinker.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Photos and videos sent through a whole repository: what reaches the
/// server, what the event says about it, and what is left on the disk.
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

class _Server {
  _Server(this.limit);

  final int limit;
  final uploads = <Uint8List>[];
  final events = <Map<String, Object?>>[];

  http.Client get client => MockClient((request) async {
    if (request.method == 'POST' && request.url.path.endsWith('/upload')) {
      uploads.add(request.bodyBytes);
      return http.Response(
        jsonEncode({'content_uri': 'mxc://example.org/file${uploads.length}'}),
        200,
      );
    }
    if (request.method == 'PUT' && request.url.path.contains('/send/')) {
      events.add((jsonDecode(request.body) as Map).cast<String, Object?>());
      return http.Response(jsonEncode({'event_id': '\$sent'}), 200);
    }
    if (request.url.path.endsWith('/config')) {
      return http.Response(jsonEncode({'m.upload.size': limit}), 200);
    }
    return http.Response('{}', 200);
  });
}

/// A shrinker whose videos are made by [encode] instead of a chip.
class _Shrinker extends MediaShrinker {
  _Shrinker(Directory temp) : super(temporaryFolder: () async => temp);

  VideoInfo? info = const VideoInfo(
    width: 1920,
    height: 1080,
    durationMs: 1000,
  );

  Future<int> Function(VideoShrinkPlan plan) encode = (_) async => 1000;
  final plans = <VideoShrinkPlan>[];
  final cancelled = <String>[];
  final made = <String>[];

  @override
  Future<VideoInfo?> videoInfo(String path) async => info;

  @override
  Future<String> video(
    AttachmentSource source,
    VideoShrinkPlan plan, {
    required String id,
    void Function(double fraction)? onProgress,
  }) async {
    plans.add(plan);
    final out = File(p.join((await newFolder()).path, 'waves.mp4'));
    made.add(out.path);
    onProgress?.call(0.5);
    out.writeAsBytesSync([
      0, 0, 0, 0x18, ...'ftypmp42'.codeUnits, //
      ...List.filled(await encode(plan) - 12, 1),
    ]);
    return out.path;
  }

  @override
  void cancel(String id) => cancelled.add(id);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const roomId = '!friend:example.org';
  final samples = p.absolute('../../packages/weft_attachments/test/samples');
  late Directory temp;
  var opened = 0;

  setUp(() => temp = Directory.systemTemp.createTempSync('media-send'));
  tearDown(() async {
    // The app may be deleting in here at this very moment.
    for (var i = 0; temp.existsSync(); i++) {
      try {
        temp.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  });

  Future<(MatrixChatRepository, _Server, _Shrinker, List<List<UploadTask>>)>
  open({int limit = 100 * 1000 * 1000, bool encrypted = false}) async {
    final server = _Server(limit);
    final name = 'media-send-${opened++}';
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
    final room = sdk.Room(
      id: roomId,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 2,
        'm.invited_member_count': 0,
        'm.heroes': ['@friend:example.org'],
      }),
    );
    if (encrypted) {
      room.setState(
        sdk.StrippedStateEvent(
          type: 'm.room.encryption',
          senderId: '@me:example.org',
          stateKey: '',
          content: {'algorithm': 'm.megolm.v1.aes-sha2'},
        ),
      );
    }
    client.rooms.add(room);
    final updates = <List<UploadTask>>[];
    final shrinker = _Shrinker(temp);
    final repository = MatrixChatRepository(
      _Session(client),
      shrinker: shrinker,
      // The SDK's own needs its Rust library. This one keeps the length too.
      transport: MatrixAttachmentTransport(
        session: MatrixApiSession.forClient(client),
        encryptor: (plain) async => sdk.EncryptedFile(
          data: Uint8List.fromList([for (final byte in plain) byte ^ 0x5A]),
          k: 'key',
          iv: 'iv',
          sha256: 'hash',
        ),
      ),
      videoPoster: (_) async => null,
      onUploads: updates.add,
    );
    addTearDown(repository.dispose);
    return (repository, server, shrinker, updates);
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 1000 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(done(), isTrue, reason: 'it never happened');
  }

  bool ended(List<List<UploadTask>> updates, UploadState state) =>
      updates.isNotEmpty && updates.last.any((t) => t.state == state);

  AttachmentSource file(String path) {
    final bytes = File(path).readAsBytesSync();
    return AttachmentSource(
      filename: path,
      sizeBytes: bytes.length,
      header: bytes,
    );
  }

  /// A large noisy photo, as a camera's would be, with the location of the
  /// sample in it.
  AttachmentSource largePhoto() {
    final exif = img
        .decodeJpg(File('$samples/photo_turned_gps.jpg').readAsBytesSync())!
        .exif;
    // Decoding turned the picture upright. This one lies on its side again.
    exif.imageIfd.orientation = 6;
    final picture = img.Image(width: 3000, height: 1500)..exif = exif;
    img.noise(img.fill(picture, color: img.ColorRgb8(90, 130, 160)), 25);
    final out = File(p.join(temp.path, 'beach.jpg'))
      ..writeAsBytesSync(img.encodeJpg(picture, quality: 95));
    return file(out.path);
  }

  AttachmentSource video({int size = 5 * 1000 * 1000}) {
    final out = File(p.join(temp.path, 'waves.mov'))
      ..writeAsBytesSync([
        0, 0, 0, 0x14, ...'ftypqt  '.codeUnits, 0, 0, 0, 0, //
        ...'qt  '.codeUnits,
        ...List.filled(size - 20, 2),
      ]);
    return file(out.path);
  }

  bool hasLocation(Uint8List bytes) =>
      img.decodeJpgExif(bytes)?.gpsIfd.isEmpty == false;

  test('a photo goes out smaller, upright, without its location', () async {
    final (repository, server, _, _) = await open();
    final chatId = repository.chatForRoom(roomId)!.id;
    final photo = largePhoto();
    expect(hasLocation(photo.header), isTrue);

    final forecast = await repository.forecastAttachment(chatId, photo);
    await repository.sendAttachment(chatId, photo);
    await until(() => server.events.isNotEmpty);

    final info = server.events.single['info']! as Map;
    final sent = server.uploads.singleWhere((b) => b.length == info['size']);
    expect(sent.length, lessThan(photo.sizeBytes));
    expect(sent.length, forecast.sizeBytes, reason: 'as the preview said');
    // The sample is turned, so what was 3000 wide is 2560 high.
    final size = probeImageDimensions(sent)!;
    expect((size.width, size.height), (1280, 2560));
    expect((info['w'], info['h']), (1280, 2560));
    expect(info['mimetype'], 'image/jpeg');
    for (final upload in server.uploads) {
      expect(hasLocation(upload), isFalse, reason: 'nor in the thumbnail');
    }
  });

  test('a small photo keeps its pixels and loses its location', () async {
    final (repository, server, _, _) = await open();
    final photo = file('$samples/photo_turned_gps.jpg');
    expect(hasLocation(photo.header), isTrue);

    await repository.sendAttachment(repository.chatForRoom(roomId)!.id, photo);
    await until(() => server.events.isNotEmpty);

    final info = server.events.single['info']! as Map;
    final sent = server.uploads.singleWhere((b) => b.length == info['size']);
    expect(hasLocation(sent), isFalse);
    expect(jpegOrientation(sent), jpegOrientation(photo.header));
  });

  test('as a file and Original go bit for bit', () async {
    for (final (asFile, msgtype) in [(true, 'm.file'), (false, 'm.image')]) {
      final (repository, server, _, _) = await open();
      final photo = largePhoto();
      await repository.sendAttachment(
        repository.chatForRoom(roomId)!.id,
        photo.sentAs(
          quality: asFile ? null : MediaQuality.original,
          asFile: asFile,
        ),
      );
      await until(() => server.events.isNotEmpty);

      expect(server.uploads.any((b) => listEquals(b, photo.header)), isTrue);
      expect(server.events.single['msgtype'], msgtype);
    }
  });

  test('an encrypted chat gets the smaller photo, encrypted', () async {
    final (repository, server, _, _) = await open(encrypted: true);
    final chatId = repository.chatForRoom(roomId)!.id;
    final photo = largePhoto();
    final forecast = await repository.forecastAttachment(chatId, photo);

    await repository.sendAttachment(chatId, photo);
    await until(
      () => server.uploads.any((b) => b.length == forecast.sizeBytes),
    );

    // The cipher keeps the length: these are the smaller photo's bytes, and
    // nothing that can be read as a picture.
    for (final upload in server.uploads) {
      expect(upload.take(2), isNot([0xFF, 0xD8]));
    }
  });

  test('a video is made smaller, sent, and deleted', () async {
    final (repository, server, shrinker, updates) = await open();
    await repository.sendAttachment(
      repository.chatForRoom(roomId)!.id,
      video(),
    );
    await until(() => server.events.isNotEmpty);

    final event = server.events.single;
    expect(event['msgtype'], 'm.video');
    expect((event['info']! as Map)['size'], 1000);
    expect((event['info']! as Map)['mimetype'], 'video/mp4');
    expect(
      updates.expand((t) => t).where((t) => t.shrinking && t.progress == 0.5),
      isNotEmpty,
    );
    await until(() => !File(shrinker.made.single).existsSync());
  });

  test('a result larger than the original is thrown away', () async {
    final (repository, server, shrinker, _) = await open();
    shrinker.encode = (_) async => 6 * 1000 * 1000;
    final source = video();
    await repository.sendAttachment(repository.chatForRoom(roomId)!.id, source);
    await until(() => server.events.isNotEmpty);

    expect((server.events.single['info']! as Map)['size'], source.sizeBytes);
    await until(() => !File(shrinker.made.single).existsSync());
  });

  test('over the limit it is encoded again, lower', () async {
    final (repository, server, shrinker, _) = await open(limit: 700 * 1000);
    shrinker.encode = (_) async =>
        shrinker.plans.length == 1 ? 900 * 1000 : 600 * 1000;
    await repository.sendAttachment(
      repository.chatForRoom(roomId)!.id,
      video(),
    );
    await until(() => server.events.isNotEmpty);

    expect(shrinker.plans, hasLength(2));
    expect(
      shrinker.plans.last.videoBitrate,
      lessThan(shrinker.plans.first.videoBitrate),
    );
    expect((server.events.single['info']! as Map)['size'], 600 * 1000);
  });

  test('a video that fails says so, and then goes at full size', () async {
    final (repository, server, shrinker, updates) = await open();
    shrinker.encode = (_) async => throw const MediaShrinkException('no');
    final source = video();
    await repository.sendAttachment(repository.chatForRoom(roomId)!.id, source);
    await until(() => ended(updates, UploadState.failed));
    expect(updates.last.single.shrinkFailed, isTrue);
    expect(server.events, isEmpty);

    await repository.resendUpload(updates.last.single.id, smaller: false);
    await until(() => server.events.isNotEmpty);
    expect((server.events.single['info']! as Map)['size'], source.sizeBytes);
  });

  test('an original over the limit fails, and then goes smaller', () async {
    final (repository, server, _, updates) = await open(limit: 2 * 1000 * 1000);
    await repository.sendAttachment(
      repository.chatForRoom(roomId)!.id,
      video().sentAs(quality: MediaQuality.original),
    );
    await until(() => ended(updates, UploadState.failed));
    expect(updates.last.single.rejection?.canShrink, isTrue);
    expect(server.uploads, isEmpty);

    await repository.resendUpload(updates.last.single.id, smaller: true);
    await until(() => server.events.isNotEmpty);
    expect((server.events.single['info']! as Map)['size'], 1000);
  });

  test('cancelling a video on its way to being smaller cleans up', () async {
    final (repository, server, shrinker, updates) = await open();
    final encoding = Completer<int>();
    shrinker.encode = (_) => encoding.future;
    await repository.sendAttachment(
      repository.chatForRoom(roomId)!.id,
      video(),
    );
    await until(() => shrinker.made.isNotEmpty);
    final id = updates.last.single.id;

    await repository.cancelUpload(id);
    expect(shrinker.cancelled, contains(id));
    // The encoder finished anyway, a moment too late.
    encoding.complete(1000);

    await until(() => !File(shrinker.made.single).existsSync());
    expect(server.uploads, isEmpty);
    expect(server.events, isEmpty);
  });

  test("Sennit's own copy goes once it was sent, or was not", () async {
    final (repository, server, shrinker, _) = await open();
    final chatId = repository.chatForRoom(roomId)!.id;
    final sent = file(await shrinker.adopt(largePhoto().filename));
    final dropped = file(await shrinker.adopt(largePhoto().filename));

    await repository.sendAttachment(chatId, sent);
    repository.releaseAttachments([sent, dropped]);
    expect(File(sent.filename).existsSync(), isTrue, reason: 'still going');

    await until(() => server.events.isNotEmpty);
    await until(() => !File(sent.filename).existsSync());
    await until(() => !File(dropped.filename).existsSync());
  });
}
