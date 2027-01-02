import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/unsent_attachments.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/attachments/attachment_outbox.dart';
import 'package:weft/services/attachments/attachment_picker.dart';
import 'package:weft/services/attachments/media_shrinker.dart';
import 'package:weft/services/attachments/send_attachments.dart';
import 'package:weft/services/background/background_work.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

/// Attachments outlive the app: it is ended at every step on the way, and the
/// next run brings each of them into its chat, once and in order.
const _friend = '!friend:example.org';
const _other = '!other:example.org';

class _Session extends WeftMatrixSession {
  _Session(this.client);

  @override
  final sdk.Client client;

  // ignore: close_sinks
  final changes = StreamController<WeftSessionState>.broadcast();

  @override
  Stream<WeftSessionState> get states => changes.stream;

  @override
  bool get isInitialized => true;
}

class _Client extends sdk.Client with HeldSends {
  _Client(
    super.name, {
    required super.database,
    super.httpClient,
    this.account = '@me:example.org',
  }) : super(sendTimelineEventTimeout: const Duration(milliseconds: 200));

  String? account;

  @override
  String? get userID => account;
}

/// The homeserver. Like a real one it takes a transaction id once, whoever
/// asks however often.
class _Server {
  final uploads = <Uint8List>[];

  /// The messages in the rooms, by transaction id, in the order they came.
  final events = <String, ({String room, Map<String, Object?> content})>{};
  int requests = 0;

  /// No connection at all.
  bool down = false;

  /// Uploads tried while there was none.
  int inVain = 0;

  /// Never answer an upload, or a message.
  bool holdsUploads = false;
  bool holdsAnswers = false;

  /// Answers this many uploads, and no further one.
  int? uploadsUntil;

  /// The connection breaks while an upload is under way.
  bool breaksUploads = false;

  /// Holds uploads back until it is completed.
  Completer<void>? gate;

  /// Take the message, but let the answer get lost.
  bool losesAnswers = false;

  /// No message arrives at all.
  bool holdsMessages = false;

  /// The connection breaks before a message arrives.
  bool dropsMessages = false;
  int refuseUploads = 0;
  bool forbids = false;

  List<Object?> get names => [
    for (final event in events.values)
      event.content['filename'] ?? event.content['body'],
  ];

  Future<http.Response> _never() => Completer<http.Response>().future;

  /// The connection of one run of the app: [alive] ends with it.
  http.Client connect(bool Function() alive) => MockClient((request) async {
    if (!alive()) return _never();
    if (down) {
      if (request.url.path.endsWith('/upload')) inVain++;
      throw http.ClientException('No route to host');
    }
    final path = Uri.decodeFull(request.url.path);
    if (path.endsWith('/config')) {
      return http.Response(jsonEncode({'m.upload.size': 100000000}), 200);
    }
    if (path.contains('/state/m.room.encryption')) {
      return http.Response(jsonEncode({'errcode': 'M_NOT_FOUND'}), 404);
    }
    if (path.endsWith('/upload')) {
      requests++;
      if (holdsUploads) return _never();
      if (breaksUploads) {
        down = true;
        throw http.ClientException('Connection reset');
      }
      await gate?.future;
      if (uploads.length >= (uploadsUntil ?? 1000)) return _never();
      if (refuseUploads > 0) {
        return http.Response(
          jsonEncode({'errcode': 'M_FORBIDDEN', 'error': 'No'}),
          refuseUploads,
        );
      }
      uploads.add(request.bodyBytes);
      return http.Response(
        jsonEncode({'content_uri': 'mxc://example.org/file${uploads.length}'}),
        200,
      );
    }
    if (path.contains('/send/')) {
      if (holdsMessages) return _never();
      if (dropsMessages) throw http.ClientException('No route to host');
      if (forbids) {
        return http.Response(
          jsonEncode({'errcode': 'M_FORBIDDEN', 'error': 'No'}),
          403,
        );
      }
      final txid = request.url.pathSegments.last;
      events.putIfAbsent(
        txid,
        () => (
          room: request.url.pathSegments[4],
          content: (jsonDecode(request.body) as Map).cast(),
        ),
      );
      if (holdsAnswers) return _never();
      if (losesAnswers) throw http.ClientException('Connection closed');
      return http.Response(jsonEncode({'event_id': '\$$txid'}), 200);
    }
    return http.Response('{}', 200);
  });
}

class _Shrinker extends MediaShrinker {
  _Shrinker(this.support) : super(folder: () async => support);

  final Directory support;

  /// Holds the copying back, or makes it fail.
  Completer<void>? copying;
  FileSystemException? full;

  /// What the encoder makes; null leaves videos as they are.
  Future<int> Function()? encode;
  int encoded = 0;

  @override
  bool get shrinksVideos => encode != null;

  @override
  Future<String> keep(String path) async {
    await copying?.future;
    if (full case final error?) throw error;
    return super.keep(path);
  }

  @override
  Future<VideoInfo?> videoInfo(String path) async => encode == null
      ? null
      : const VideoInfo(width: 1920, height: 1080, durationMs: 1000);

  @override
  Future<String> video(
    AttachmentSource source,
    VideoShrinkPlan plan, {
    required String id,
    void Function(double fraction)? onProgress,
  }) async {
    encoded++;
    onProgress?.call(0.5);
    final size = await encode!();
    final out = File(p.join((await newFolder()).path, 'waves.mp4'))
      ..writeAsBytesSync([
        0, 0, 0, 0x18, ...'ftypmp42'.codeUnits, //
        ...List.filled(size - 12, 1),
      ]);
    return out.path;
  }
}

/// One start of the app on [phone].
class _Run {
  _Run(
    this.phone,
    this.client,
    this.session,
    this.repository,
    this.shrinker,
    this._alive,
  );

  final _Phone phone;
  final _Client client;
  final _Session session;
  final MatrixChatRepository repository;
  final _Shrinker shrinker;
  final List<bool> _alive;

  List<UploadTask> tasks = const [];

  String chat([String room = _friend]) => repository.chatForRoom(room)!.id;

  void sync() => client.onSyncStatus.add(
    const sdk.SyncStatusUpdate(sdk.SyncStatus.finished),
  );

  void loseConnection() =>
      client.onSyncStatus.add(const sdk.SyncStatusUpdate(sdk.SyncStatus.error));

  /// This window is closed, and another one may still be open.
  Future<void> close() {
    _alive[0] = false;
    return repository.dispose();
  }

  /// The process is gone from one moment to the next: nothing it was doing
  /// reaches the server, the database or the disk any more.
  void kill() {
    _alive[0] = false;
    phone._settings = null;
  }
}

/// What stays when the app ends: the disk and both databases.
class _Phone {
  _Phone(this.name, this.server)
    : support = Directory.systemTemp.createTempSync('outbox-support'),
      picked = Directory.systemTemp.createTempSync('outbox-picked'),
      _db = WeftDatabase.openAt(':memory:');

  final String name;
  final _Server server;
  final Directory support;
  final Directory picked;
  final WeftDatabase _db;
  _Settings? _settings;
  sdk.DatabaseApi? _matrix;
  final runs = <_Run>[];

  SettingsStore get settings => SettingsStore(_db);
  List<OutgoingFile> get outbox => AttachmentOutbox(settings).all;

  /// The files Sennit keeps to send.
  List<String> get copies {
    final folder = Directory(p.join(support.path, kOutgoingMediaFolder));
    if (!folder.existsSync()) return const [];
    try {
      return [
        for (final entry in folder.listSync(recursive: true))
          if (entry is File) p.basename(entry.path),
      ]..sort();
    } on FileSystemException {
      return const ['being deleted'];
    }
  }

  Future<_Run> start({
    Set<String> rooms = const {_friend, _other},
    bool encrypted = false,
    String? account = '@me:example.org',
    Future<int> Function()? encode,
    BackgroundWork? work,
  }) async {
    final alive = [true];
    final matrix = _matrix ??= await sdk.MatrixSdkDatabase.init(
      name,
      database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
    );
    final client =
        _Client(
            name,
            database: matrix,
            httpClient: server.connect(() => alive[0]),
            account: account,
          )
          ..homeserver = Uri.parse('https://example.org')
          ..accessToken = 'token';
    for (final id in rooms) {
      final room = sdk.Room(
        id: id,
        client: client,
        summary: sdk.RoomSummary.fromJson({
          'm.joined_member_count': 2,
          'm.invited_member_count': 0,
          'm.heroes': ['@${id.substring(1)}'],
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
    }
    final own = _settings = _Settings(_db);
    own.alive = () => alive[0];
    final shrinker = _Shrinker(support)..encode = encode;
    late final _Run run;
    final session = _Session(client);
    final repository = MatrixChatRepository(
      session,
      settings: own,
      outbox: AttachmentOutbox(own),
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
      onUploads: (tasks) {
        run.tasks = tasks;
        work?.reflectUploads(tasks);
      },
      onSending: work?.reflectMessages,
    );
    run = _Run(this, client, session, repository, shrinker, alive);
    runs.add(run);
    return run;
  }

  AttachmentSource pick(String file, {String? text}) {
    final path = p.join(picked.path, file);
    final bytes = Uint8List.fromList(utf8.encode(text ?? 'inside $file'));
    File(path).writeAsBytesSync(bytes);
    return AttachmentSource(
      filename: path,
      sizeBytes: bytes.length,
      header: bytes,
    );
  }

  /// Changes what is written down for every file.
  void edit(Map<String, Object?> change) =>
      settings.setJson(WeftSettings.sendFiles, {
        for (final MapEntry(:key, :value)
            in settings.getJson(WeftSettings.sendFiles)!.entries)
          key: {...value! as Map<String, Object?>, ...change},
      });

  Future<void> close() async {
    for (final run in runs) {
      run._alive[0] = false;
      await run.repository.dispose();
    }
    _db.dispose();
    for (final folder in [support, picked]) {
      for (var i = 0; folder.existsSync(); i++) {
        try {
          folder.deleteSync(recursive: true);
        } on FileSystemException {
          if (i == 20) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
    }
  }
}

/// Settings that a process can no longer write once it is gone, and that a
/// full disk can refuse.
class _Settings extends SettingsStore {
  _Settings(super.db);

  late bool Function() alive;
  bool full = false;

  @override
  void setString(String key, String value) {
    if (!alive()) return;
    if (full && key == WeftSettings.sendFiles) {
      throw Exception('SqliteException(13): database or disk is full');
    }
    super.setString(key, value);
  }

  @override
  void remove(String key) {
    if (alive()) super.remove(key);
  }
}

/// What the notification said.
class _Host implements BackgroundWorkHost {
  final shown = <BackgroundWorkStatus?>[];
  final told = <String>[];

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    shown.add(status);
    return true;
  }

  @override
  Future<void> stop() async => shown.add(null);

  @override
  Future<void> tell(String title, {String? body, String? link}) async =>
      told.add(title);

  @override
  Future<void> resumeLater({
    required bool pending,
    required bool wifiOnly,
  }) async {}

  @override
  void listen({
    required void Function(int job) onAction,
    required void Function() onStopped,
    required void Function() onAllowed,
  }) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var opened = 0;
  late _Server server;
  late _Phone phone;
  setUp(() {
    server = _Server();
    phone = _Phone('outbox-${opened++}', server);
  });
  tearDown(() => phone.close());

  Future<void> until(bool Function() done, [String? what]) async {
    for (var i = 0; i < 1000 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(done(), isTrue, reason: what ?? 'it never happened');
  }

  /// Time for something that must not happen.
  Future<void> quiet() =>
      Future<void>.delayed(const Duration(milliseconds: 150));

  /// Nothing is left of a file that was sent: not in the queue, not on disk.
  Future<void> nothingLeft() async {
    await until(() => phone.outbox.isEmpty, 'still in the outbox');
    await until(() => phone.copies.isEmpty, 'still on the disk');
  }

  group('the app is ended', () {
    /// Ends the app at a moment [before] brought about, and expects one
    /// message from the runs after it.
    Future<void> endAt(
      Future<void> Function(_Run run) before, {
      void Function()? then,
      bool encrypted = false,
      Future<int> Function()? encode,
    }) async {
      final first = await phone.start(encrypted: encrypted, encode: encode);
      first.sync();
      await before(first);
      first.kill();
      then?.call();

      final second = await phone.start(encrypted: encrypted, encode: encode);
      second.sync();
      await until(() => server.events.isNotEmpty, 'never sent');
      await quiet();
      second.sync();
      await quiet();
      expect(server.events, hasLength(1), reason: 'sent once');
      expect(server.events.values.single.room, _friend);
      await nothingLeft();
      second.kill();

      final third = await phone.start(encrypted: encrypted, encode: encode);
      third.sync();
      await quiet();
      expect(server.events, hasLength(1), reason: 'nor again later');
    }

    test('while its copy is made', () async {
      final source = phone.pick('minutes.txt');
      await endAt((run) async {
        run.shrinker.copying = Completer();
        unawaited(run.repository.sendAttachment(run.chat(), source));
        await until(() => phone.outbox.isNotEmpty);
        expect(phone.outbox.single.copy, isNull);
      });
      expect(server.names, ['minutes.txt']);
    });

    test('while it waits for its turn', () async {
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      for (final name in ['1.txt', '2.txt', '3.txt', '4.txt']) {
        await first.repository.sendAttachment(first.chat(), phone.pick(name));
      }
      await until(() => server.requests == 2, 'two at a time');
      first.kill();
      server.holdsUploads = false;

      final second = await phone.start();
      second.sync();
      await until(() => server.events.length == 4);
      expect(server.names, ['1.txt', '2.txt', '3.txt', '4.txt']);
      await nothingLeft();
    });

    test('while a video is made smaller', () async {
      final path = p.join(phone.picked.path, 'waves.mov');
      File(path).writeAsBytesSync([
        0, 0, 0, 0x14, ...'ftypqt  '.codeUnits, 0, 0, 0, 0, //
        ...'qt  '.codeUnits, ...List.filled(5000000, 2),
      ]);
      final source = await attachmentSourceForFile(XFile(path));
      var ended = false;
      await endAt(
        (run) async {
          await run.repository.sendAttachment(run.chat(), source);
          await until(() => run.shrinker.encoded == 1);
          File(path).deleteSync();
        },
        encode: () => ended ? Future.value(1000) : Completer<int>().future,
        then: () => ended = true,
      );
      expect(server.names, ['waves.mp4']);
      expect(server.uploads.single, hasLength(1000));
    });

    for (final encrypted in [false, true]) {
      test('while it uploads, ${encrypted ? 'encrypted' : 'plain'}', () async {
        final source = phone.pick('minutes.txt', text: 'agreed');
        server.holdsUploads = true;
        final first = await phone.start(encrypted: encrypted);
        first.sync();
        await first.repository.sendAttachment(
          first.chat(),
          source,
          caption: 'for Friday',
        );
        await until(() => server.requests == 1);
        // Whoever picked it may have deleted it by now.
        File(source.filename).deleteSync();
        first.kill();
        server.holdsUploads = false;

        final second = await phone.start(encrypted: encrypted);
        second.sync();
        await until(() => server.uploads.isNotEmpty);
        expect(
          utf8.decode([
            for (final byte in server.uploads.single)
              encrypted ? byte ^ 0x5A : byte,
          ]),
          'agreed',
        );
        // The encrypted message itself needs a real encryption: the client
        // of this test holds it back, as one that is only starting does.
        if (encrypted) return;
        await until(() => server.events.isNotEmpty);
        final content = server.events.values.single.content;
        expect(content['body'], 'for Friday');
        expect(content['filename'], 'minutes.txt');
        await nothingLeft();
      });
    }

    test('after the upload, before the message', () async {
      final first = await phone.start();
      first.sync();
      // An upload in front of it holds its message back.
      server.holdsUploads = true;
      await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
      await until(() => server.requests == 1);
      server.holdsUploads = false;
      await first.repository.sendAttachment(first.chat(), phone.pick('2.txt'));
      await until(
        () => first.tasks.any((task) => task.state == UploadState.sent),
      );
      expect(server.events, isEmpty);
      first.kill();

      final second = await phone.start();
      second.sync();
      await until(() => server.events.length == 2);
      await quiet();
      expect(server.names, ['1.txt', '2.txt']);
      await nothingLeft();
    });

    test('while the message is on its way', () async {
      final source = phone.pick('minutes.txt');
      server.holdsMessages = true;
      await endAt((run) async {
        await run.repository.sendAttachment(run.chat(), source);
        await until(() => server.uploads.isNotEmpty);
        await until(() => run.repository.sendFailures.isNotEmpty);
        await quiet();
      }, then: () => server.holdsMessages = false);
      expect(server.uploads, hasLength(1), reason: 'the bytes are up');
    });

    test('when the server has it, before its answer', () async {
      final source = phone.pick('minutes.txt');
      server.holdsAnswers = true;
      await endAt((run) async {
        await run.repository.sendAttachment(run.chat(), source);
        await until(() => server.events.isNotEmpty);
      }, then: () => server.holdsAnswers = false);
      expect(server.uploads, hasLength(1));
    });

    test('when it is sent, before that is noted', () async {
      final source = phone.pick('minutes.txt');
      await endAt((run) async {
        await run.repository.sendAttachment(run.chat(), source);
        final record = phone.settings.getJson(WeftSettings.sendFiles)!;
        await until(() => phone.outbox.isEmpty);
        phone.settings.setJson(WeftSettings.sendFiles, record);
      });
    });

    test('and the picked file goes too: a voice message', () async {
      final path = p.join(phone.picked.path, 'note.ogg');
      final bytes = Uint8List.fromList([...'OggS'.codeUnits, 0, 2, 9, 9]);
      File(path).writeAsBytesSync(bytes);
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      await first.repository.sendAttachment(
        first.chat(),
        AttachmentSource(
          filename: path,
          sizeBytes: bytes.length,
          header: bytes,
          declaredMimeType: 'audio/ogg',
        ),
        isVoiceNote: true,
        durationMs: 4200,
      );
      File(path).deleteSync();
      first.kill();
      server.holdsUploads = false;

      final second = await phone.start();
      expect(
        (await second.repository
                .watchUploads(second.chat())
                .firstWhere((tasks) => tasks.isNotEmpty))
            .single
            .plan
            .kind,
        MessageKind.voice,
      );
      second.sync();
      await until(() => server.events.isNotEmpty);
      final content = server.events.values.single.content;
      expect(content, contains('org.matrix.msc3245.voice'));
      expect((content['info']! as Map)['duration'], 4200);
    });

    test('and a picture sent as a file stays one', () async {
      final png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3];
      final path = p.join(phone.picked.path, 'plan.png');
      File(path).writeAsBytesSync(png);
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      final source = await attachmentSourceForFile(XFile(path));
      await first.repository.sendAttachment(
        first.chat(),
        source.sentAs(asFile: true),
      );
      first.kill();
      server.holdsUploads = false;
      final second = await phone.start();
      second.sync();
      await until(() => server.events.isNotEmpty);
      expect(server.events.values.single.content['msgtype'], 'm.file');
      expect(server.uploads.single, png);
    });
  });

  test('a refused upload is still "not sent" after a restart, and goes when '
      'asked', () async {
    server.refuseUploads = 403;
    final first = await phone.start();
    first.sync();
    await first.repository.sendAttachment(
      first.chat(),
      phone.pick('minutes.txt'),
    );
    await until(
      () => first.tasks.any((task) => task.state == UploadState.failed),
    );
    first.kill();
    server.refuseUploads = 0;

    final second = await phone.start();
    second.sync();
    await until(() => second.tasks.isNotEmpty);
    await quiet();
    expect(second.tasks.single.state, UploadState.failed);
    expect(server.events, isEmpty, reason: 'the user has seen it fail');

    await second.repository.retryUpload(second.tasks.single.id);
    await until(() => server.events.isNotEmpty);
    await nothingLeft();
  });

  test(
    'a cancelled one does not come back, unless it was sent after all',
    () async {
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      for (final name in ['no.txt', 'yes.txt']) {
        await first.repository.sendAttachment(first.chat(), phone.pick(name));
      }
      await until(() => server.requests == 2);
      for (final task in [...first.tasks]) {
        await first.repository.cancelUpload(task.id);
      }
      await quiet();
      // The user thought again about the second. Its first try never ends here,
      // so what is looked at is what is written down.
      first.kill();
      expect(phone.outbox.map((file) => file.stopped), [
        OutgoingStop.cancelled,
        OutgoingStop.cancelled,
      ]);
      AttachmentOutbox(phone.settings).settle(phone.outbox.last.id, null);
      server.holdsUploads = false;

      final second = await phone.start();
      second.sync();
      await until(() => server.events.isNotEmpty);
      await quiet();
      expect(server.names, ['yes.txt']);
      await nothingLeft();
    },
  );

  test('a discarded one is deleted at once', () async {
    server.refuseUploads = 403;
    final run = await phone.start();
    run.sync();
    await run.repository.sendAttachment(run.chat(), phone.pick('minutes.txt'));
    await until(
      () => run.tasks.any((task) => task.state == UploadState.failed),
    );
    expect(phone.copies, ['minutes.txt']);
    await run.repository.cancelUpload(run.tasks.single.id);
    await nothingLeft();
  });

  test('files go to the chats they were sent to, each in its order', () async {
    server.holdsUploads = true;
    final first = await phone.start();
    first.sync();
    for (final (name, room) in [
      ('1.txt', _friend),
      ('2.txt', _other),
      ('3.txt', _friend),
      ('4.txt', _other),
    ]) {
      await first.repository.sendAttachment(first.chat(room), phone.pick(name));
    }
    first.kill();
    server.holdsUploads = false;
    final second = await phone.start();
    // Sent before the old ones could go on: it still goes last.
    await second.repository.sendAttachment(second.chat(), phone.pick('5.txt'));
    second.sync();
    await until(() => server.events.length == 5);
    List<Object?> inRoom(String room) => [
      for (final event in server.events.values)
        if (event.room == room) event.content['body'],
    ];
    expect(inRoom(_friend), ['1.txt', '3.txt', '5.txt']);
    expect(inRoom(_other), ['2.txt', '4.txt']);
  });

  test('one file for two chats is copied once, and goes to both', () async {
    server.holdsUploads = true;
    final first = await phone.start();
    first.sync();
    final source = phone.pick('flyer.txt');
    await first.repository.sendAttachment(first.chat(), source);
    await first.repository.sendAttachment(first.chat(_other), source);
    expect(phone.copies, ['flyer.txt']);
    first.kill();
    server.holdsUploads = false;
    final second = await phone.start();
    second.sync();
    await until(() => server.events.length == 2);
    expect({for (final e in server.events.values) e.room}, {_friend, _other});
    await nothingLeft();
  });

  test('a file does not overtake one that waits for the connection', () async {
    final run = await phone.start();
    run.client.onSyncStatus.add(
      const sdk.SyncStatusUpdate(sdk.SyncStatus.error),
    );
    server.dropsMessages = true;
    await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
    await until(() => run.tasks.isNotEmpty);
    // Given up for now: a message that waits, no longer an upload.
    await until(() => run.tasks.isEmpty);
    expect(run.repository.sendFailures.values, [SendFailure.offline]);
    server.dropsMessages = false;
    await run.repository.sendAttachment(run.chat(), phone.pick('2.txt'));
    await until(() => run.repository.sendFailures.length == 2);
    await until(() => run.tasks.isEmpty);
    expect(server.events, isEmpty);
    run.sync();
    await until(() => server.events.length == 2);
    expect(server.names, ['1.txt', '2.txt']);
  });

  test('text typed after a file is shown before it, as it arrives', () async {
    server.holdsUploads = true;
    final first = await phone.start();
    first.sync();
    await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
    await first.repository.send(first.chat(), 'did you get it?');
    first.kill();
    server.holdsUploads = false;
    final second = await phone.start();
    await until(() => second.tasks.isNotEmpty);
    second.sync();
    await until(() => server.events.length == 2);
    expect(server.names, ['did you get it?', '1.txt']);
  });

  test('a refusal belongs to the message, with one way to send it', () async {
    server.forbids = true;
    final first = await phone.start();
    first.sync();
    await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
    await until(() => first.repository.sendFailures.isNotEmpty);
    await until(
      () =>
          first.repository.sendFailures.values.single == SendFailure.notAllowed,
    );
    await until(() => first.tasks.isEmpty, 'a second bubble');
    final id = first.repository.sendFailures.keys.single;
    first.kill();
    server.forbids = false;

    final second = await phone.start();
    second.sync();
    await quiet();
    expect(server.events, isEmpty);
    await second.repository.retryFailedSend(_friend, id);
    expect(server.names, ['1.txt']);
    expect(second.repository.sendFailures, isEmpty);
  });

  group('what cannot go says so:', () {
    test('a full disk', () async {
      final run = await phone.start();
      run.sync();
      run.shrinker.full = FileSystemException(
        'copy',
        'x',
        OSError('No space left on device', Platform.isWindows ? 112 : 28),
      );
      final source = phone.pick('1.txt');
      await run.repository.sendAttachment(run.chat(), source);
      await until(
        () => run.tasks.any((task) => task.state == UploadState.failed),
      );
      expect(run.tasks.single.problem, UploadProblem.noSpace);
      expect(phone.outbox.single.problem, UploadProblem.noSpace);
      expect(server.events, isEmpty);

      run.shrinker.full = null;
      await run.repository.retryUpload(run.tasks.single.id);
      await until(() => server.events.isNotEmpty);
      await nothingLeft();
    });

    test('a disk too full to write anything down', () async {
      final run = await phone.start();
      run.sync();
      phone._settings!.full = true;
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      expect(run.repository.watchUploads(run.chat()), emits(isNotEmpty));
      await until(() => run.tasks.isNotEmpty);
      expect(run.tasks.single.problem, UploadProblem.noSpace);

      await run.repository.retryUpload(run.tasks.single.id);
      await until(
        () =>
            run.tasks.single.state == UploadState.failed &&
            run.tasks.single.attempts == 1,
      );
      expect(run.tasks.single.problem, UploadProblem.noSpace);

      phone._settings!.full = false;
      await run.repository.retryUpload(run.tasks.single.id);
      await until(() => server.events.isNotEmpty);
      await nothingLeft();
    });

    test('a file that is gone', () async {
      final first = await phone.start();
      first.shrinker.copying = Completer();
      final source = phone.pick('minutes.txt');
      unawaited(first.repository.sendAttachment(first.chat(), source));
      await until(() => phone.outbox.isNotEmpty);
      first.kill();
      File(source.filename).deleteSync();

      final second = await phone.start();
      second.sync();
      await until(() => second.tasks.isNotEmpty);
      await quiet();
      final task = second.tasks.single;
      expect(task.state, UploadState.failed);
      expect(task.problem, UploadProblem.fileGone);
      expect(task.plan.filename, 'minutes.txt');
      await second.repository.cancelUpload(task.id);
      await nothingLeft();
    });

    test('a chat that was left meanwhile', () async {
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      for (final name in ['1.txt', '2.txt']) {
        await first.repository.sendAttachment(first.chat(), phone.pick(name));
      }
      await first.repository.sendAttachment(
        first.chat(_other),
        phone.pick('3.txt'),
      );
      first.kill();
      server.holdsUploads = false;

      final second = await phone.start(rooms: {_other});
      second.sync();
      expect(await second.repository.filesLeftBehind.first, 2);
      await until(() => server.events.isNotEmpty);
      await quiet();
      expect(server.names, ['3.txt'], reason: 'and none in another chat');
      expect(server.events.values.single.room, _other);
      await nothingLeft();
    });

    for (final membership in [sdk.Membership.leave, sdk.Membership.ban]) {
      test('a chat still listed as ${membership.name}', () async {
        server.holdsUploads = true;
        final first = await phone.start();
        first.sync();
        await first.repository.sendAttachment(
          first.chat(),
          phone.pick('1.txt'),
        );
        first.kill();
        server.holdsUploads = false;
        final second = await phone.start();
        second.client.getRoomById(_friend)!.membership = membership;
        second.sync();
        expect(await second.repository.filesLeftBehind.first, 1);
        await quiet();
        expect(server.events, isEmpty);
        await nothingLeft();
      });
    }

    test('a chat that was left while the app runs', () async {
      server.holdsUploads = true;
      final run = await phone.start();
      run.sync();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      run.client.rooms.removeWhere((room) => room.id == _friend);
      run.sync();
      expect(await run.repository.filesLeftBehind.first, 1);
      await nothingLeft();
    });
  });

  test('nothing goes out for another account', () async {
    server.holdsUploads = true;
    final first = await phone.start();
    first.sync();
    await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
    first.kill();
    server.holdsUploads = false;
    final second = await phone.start(account: '@you:example.org');
    second.sync();
    await quiet();
    expect(server.events, isEmpty);
    await nothingLeft();
  });

  test('nor for one that signs in only later', () async {
    server.holdsUploads = true;
    final first = await phone.start();
    first.sync();
    await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
    first.kill();
    server.holdsUploads = false;
    final second = await phone.start(account: null);
    await until(() => second.tasks.isNotEmpty);
    second.client.account = '@you:example.org';
    second.sync();
    await quiet();
    expect(server.events, isEmpty);
    await nothingLeft();
  });

  test('a sign-out stops and forgets them all', () async {
    server.holdsUploads = true;
    final run = await phone.start();
    run.sync();
    for (final name in ['1.txt', '2.txt', '3.txt']) {
      await run.repository.sendAttachment(run.chat(), phone.pick(name));
    }
    // The session ended, and the user can sign in again.
    run.session.changes.add(WeftSessionState.softLoggedOut);
    await quiet();
    expect(phone.outbox, hasLength(3));

    run.session.changes.add(WeftSessionState.loggedOut);
    await until(() => run.tasks.isEmpty);
    await nothingLeft();
  });

  test('a window that comes second leaves it alone', () async {
    server.holdsUploads = true;
    final run = await phone.start();
    run.sync();
    for (final name in ['1.txt', '2.txt', '3.txt']) {
      await run.repository.sendAttachment(run.chat(), phone.pick(name));
    }
    final third = phone.outbox.last;
    // Sent and tidied up by the other one.
    AttachmentOutbox(phone.settings).drop(third.id);
    await run.repository.cancelUpload(phone.outbox.first.id);
    await until(() => !run.tasks.any((task) => task.id == third.id));
    expect(server.events, isEmpty);
  });

  group('several files', () {
    test('are all written down before the first is copied', () async {
      final first = await phone.start();
      first.sync();
      first.shrinker.copying = Completer();
      unawaited(
        sendAttachments(
          lookupAppL10n(const Locale('en')),
          first.repository,
          first.chat(),
          [for (final n in '123'.split('')) phone.pick('$n.txt')],
          caption: 'the plans',
        ),
      );
      await until(() => phone.outbox.isNotEmpty);
      await quiet();
      expect(phone.copies, isEmpty);
      first.kill();

      final second = await phone.start();
      second.sync();
      await until(() => server.events.length == 3);
      expect(
        [for (final e in server.events.values) e.content['body']],
        ['the plans', '2.txt', '3.txt'],
      );
      await nothingLeft();
    });

    test('one for two chats stays until the second has it', () async {
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      final source = phone.pick('flyer.txt');
      await first.repository.sendAttachment(first.chat(), source);
      await first.repository.sendAttachment(first.chat(_other), source);
      await until(() => server.requests == 2);
      File(source.filename).deleteSync();
      first.kill();

      // Ended with one message on its way and the other file uploading: the
      // next start clears the first entry away before it reads the second.
      server
        ..holdsUploads = false
        ..uploadsUntil = 1
        ..holdsMessages = true;
      final second = await phone.start();
      second.sync();
      await until(() => server.uploads.length == 1 && server.requests == 4);
      await until(() => second.repository.sendFailures.isNotEmpty);
      await quiet();
      second.kill();
      server
        ..uploadsUntil = null
        ..holdsMessages = false;
      final third = await phone.start();
      third.sync();
      await until(() => server.events.length == 2);
      expect({for (final e in server.events.values) e.room}, {_friend, _other});
      await nothingLeft();
    });

    test('a copy named by an entry of another window is not deleted', () async {
      server.holdsUploads = true;
      final run = await phone.start();
      run.sync();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      await until(() => server.requests == 1);
      final all = phone.settings.getJson(WeftSettings.sendFiles)!;
      phone.settings.setJson(WeftSettings.sendFiles, {
        ...all,
        'elsewhere': {...all.values.single! as Map, 'room': _other},
      });
      await run.repository.cancelUpload(run.tasks.single.id);
      await run.repository.cancelUpload(run.tasks.single.id);
      await quiet();
      expect(phone.outbox.single.id, 'elsewhere');
      expect(phone.copies, ['1.txt']);
    });
  });

  for (final left in [0, 5]) {
    test('a copy with only $left bytes left is not sent', () async {
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      await first.repository.sendAttachment(
        first.chat(),
        phone.pick('minutes.txt', text: 'the whole text'),
      );
      first.kill();
      final copy = Directory(
        p.join(phone.support.path, kOutgoingMediaFolder),
      ).listSync(recursive: true).whereType<File>().single;
      copy.writeAsBytesSync(copy.readAsBytesSync().sublist(0, left));
      server.holdsUploads = false;

      final second = await phone.start();
      second.sync();
      await until(() => second.tasks.isNotEmpty);
      await quiet();
      expect(second.tasks.single.state, UploadState.failed);
      expect(second.tasks.single.problem, UploadProblem.fileGone);
      expect(server.events, isEmpty);
    });
  }

  test('a file picked into the folder is found again', () async {
    server.holdsUploads = true;
    final first = await phone.start();
    first.sync();
    final path = p.join((await first.shrinker.newFolder()).path, 'photo.txt');
    File(path).writeAsStringSync('photo');
    await first.repository.sendAttachment(
      first.chat(),
      AttachmentSource(filename: path, sizeBytes: 5, header: Uint8List(5)),
    );
    // Ended before the copy was noted.
    phone.edit({'copy': null, 'copyBytes': null});
    first.kill();
    server.holdsUploads = false;
    // The sweep leaves alone what is newer than itself.
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    final second = await phone.start();
    second.sync();
    await until(() => server.events.isNotEmpty);
    expect(server.names, ['photo.txt']);
    await nothingLeft();
  });

  test('nothing goes before the first sync after a restart', () async {
    server.holdsUploads = true;
    final first = await phone.start();
    first.sync();
    await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
    first.kill();
    server
      ..holdsUploads = false
      ..requests = 0;
    final second = await phone.start();
    await until(() => second.tasks.isNotEmpty);
    await quiet();
    expect(server.requests, 0, reason: 'the chat may be left by now');
    second.sync();
    await until(() => server.events.isNotEmpty);
  });

  test('a file that ends the app each time is given up after three', () async {
    server.holdsUploads = true;
    var run = await phone.start();
    run.sync();
    await run.repository.sendAttachment(run.chat(), phone.pick('huge.bin'));
    for (var start = 1; start <= 3; start++) {
      await until(() => server.requests == start, 'start $start');
      expect(phone.outbox.single.starts, start);
      run.kill();
      run = await phone.start();
      run.sync();
    }
    await until(() => run.tasks.isNotEmpty);
    await quiet();
    expect(server.requests, 3);
    expect(run.tasks.single.state, UploadState.failed);
    expect(run.tasks.single.canRetry, isTrue);

    server.holdsUploads = false;
    await run.repository.retryUpload(run.tasks.single.id);
    await until(() => server.events.isNotEmpty);
    await nothingLeft();
  });

  test('a start in which nothing broke off is not counted', () async {
    server.refuseUploads = 403;
    final run = await phone.start();
    run.sync();
    await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
    await until(
      () => run.tasks.any((task) => task.state == UploadState.failed),
    );
    expect(phone.outbox.single.starts, 0);
  });

  group('older than a day', () {
    final before = DateTime.now().subtract(const Duration(hours: 25));

    test('is left to the user after a restart, and said once', () async {
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
      await first.repository.sendAttachment(first.chat(), phone.pick('2.txt'));
      first.kill();
      server.holdsUploads = false;
      phone.edit({'at': before.millisecondsSinceEpoch});

      final second = await phone.start();
      second.sync();
      expect(await second.repository.filesTooOld.first, 2);
      await quiet();
      expect({for (final t in second.tasks) t.problem}, {UploadProblem.tooOld});
      expect(server.events, isEmpty);
      second.kill();

      final third = await phone.start();
      final said = <int>[];
      third.repository.filesTooOld.listen(said.add);
      third.sync();
      await until(() => third.tasks.length == 2);
      await quiet();
      expect(said, isEmpty);
      expect({for (final t in third.tasks) t.problem}, {UploadProblem.tooOld});

      await third.repository.retryUpload(third.tasks.first.id);
      await until(() => server.events.isNotEmpty);
      await third.repository.cancelUpload(third.tasks.last.id);
      await nothingLeft();
      expect(server.names, ['1.txt']);
    });

    test('also while the app runs', () async {
      server.down = true;
      final run = await phone.start();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      await until(() => run.tasks.any((task) => task.waiting));
      phone.edit({'at': before.millisecondsSinceEpoch});
      server.down = false;
      run.sync();
      expect(await run.repository.filesTooOld.first, 1);
      await quiet();
      expect(run.tasks.single.problem, UploadProblem.tooOld);
      expect(server.events, isEmpty);

      await run.repository.retryUpload(run.tasks.single.id);
      await until(() => server.events.isNotEmpty);
      await nothingLeft();
    });

    /// Uploads a file, and brings the app to where the device wakes up a day
    /// later.
    Future<_Run> asleep(Future<void> Function() untilAsleep) async {
      final run = await phone.start();
      run.sync();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      await untilAsleep();
      phone.edit({'at': before.millisecondsSinceEpoch});
      return run;
    }

    /// Said and not sent, and gone with Send.
    Future<void> waitsForSend(_Run run, {required int uploaded}) async {
      expect(await run.repository.filesTooOld.first, 1);
      await quiet();
      expect(run.tasks.single.state, UploadState.failed);
      expect(run.tasks.single.problem, UploadProblem.tooOld);
      expect(phone.outbox.single.stopped, OutgoingStop.failed);
      expect(phone.outbox.single.problem, UploadProblem.tooOld);
      expect(server.events, isEmpty);
      expect(server.uploads, hasLength(uploaded));
      await run.repository.retryUpload(run.tasks.single.id);
      await until(() => server.events.isNotEmpty);
      expect(server.uploads, hasLength(1));
      await nothingLeft();
    }

    test('after a sleep in which the upload ended', () async {
      final gate = server.gate = Completer();
      final run = await asleep(() => until(() => server.requests == 1));
      gate.complete();
      // Its bytes are up, and are not sent again.
      await waitsForSend(run, uploaded: 1);
    });

    test('after a sleep in which the upload broke', () async {
      server.refuseUploads = 500;
      final run = await asleep(() => until(() => server.requests == 1));
      server.refuseUploads = 0;
      await waitsForSend(run, uploaded: 0);
    });

    test('Send starts a new day', () async {
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
      await until(() => server.requests == 1);
      first.kill();
      phone.edit({'at': before.millisecondsSinceEpoch});
      final second = await phone.start();
      second.sync();
      await until(() => second.tasks.isNotEmpty);
      await second.repository.retryUpload(second.tasks.single.id);
      expect(phone.outbox.single.isTooOld, isFalse);
      expect(
        DateTime.now().difference(phone.outbox.single.sentAt!),
        lessThan(const Duration(minutes: 1)),
      );
      // Ended before it was out: it goes on by itself.
      await until(() => server.requests == 2);
      second.kill();
      server.holdsUploads = false;
      final third = await phone.start();
      third.sync();
      await until(() => server.events.isNotEmpty);
      await nothingLeft();
    });

    test('a day is not over after 23 hours', () async {
      server.holdsUploads = true;
      final first = await phone.start();
      first.sync();
      await first.repository.sendAttachment(first.chat(), phone.pick('1.txt'));
      first.kill();
      server.holdsUploads = false;
      phone.edit({
        'at': before.add(const Duration(hours: 2)).millisecondsSinceEpoch,
      });
      final second = await phone.start();
      second.sync();
      await until(() => server.events.isNotEmpty);
    });
  });

  for (final encrypted in [false, true]) {
    test('without a connection ${encrypted ? 'an encrypted' : 'a plain'} chat '
        'waits', () async {
      server.down = true;
      final run = await phone.start(encrypted: encrypted);
      run
        ..sync()
        ..loseConnection();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      await until(() => run.tasks.any((task) => task.waiting));
      // Longer than the pauses between three tries that fail.
      await Future<void>.delayed(const Duration(seconds: 8));
      expect(run.tasks.single.state, UploadState.queued);
      expect(run.tasks.single.attempts, 0);
      expect(server.inVain, 0, reason: 'nor is it prepared for nothing');
      server.down = false;
      run.sync();
      await until(() => server.uploads.isNotEmpty);
    });
  }

  test('a connection that breaks during the upload is waited for', () async {
    final run = await phone.start(encrypted: true);
    run.sync();
    server.breaksUploads = true;
    await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
    await until(() => server.down);
    await until(() => run.tasks.any((task) => task.waiting));
    expect(run.tasks.single.attempts, 0, reason: 'that was no try');
    server
      ..breaksUploads = false
      ..down = false;
    run.sync();
    await until(() => server.uploads.isNotEmpty);
  });

  group('the notification', () {
    late _Host host;
    late BackgroundWork work;
    setUp(() {
      host = _Host();
      work = BackgroundWork(
        host: host,
        inFront: ValueNotifier(false),
        showAfter: Duration.zero,
        sentBySystem: (_) => false,
      );
    });

    test('says "sent" only when the message is out', () async {
      server.dropsMessages = true;
      final run = await phone.start(work: work);
      run
        ..sync()
        ..loseConnection();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      await until(() => phone.outbox.isEmpty);
      await quiet();
      expect(host.told, isEmpty);
      expect(host.shown.last?.detail, 'Waiting for the network');
      expect(host.shown.last?.keepAwake, isFalse);

      server.dropsMessages = false;
      run.sync();
      await until(() => host.told.isNotEmpty);
      expect(host.told, ['Your attachments were sent']);
      expect(server.names, ['1.txt']);
      expect(host.shown.last, isNull);
    });

    test('says "not sent" when the message is refused', () async {
      server.forbids = true;
      final run = await phone.start(work: work);
      run.sync();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      await until(() => host.told.isNotEmpty);
      expect(host.told, ['Not every attachment was sent']);
      expect(host.shown.last, isNull);
    });

    test('lets the phone sleep while it waits for a network', () async {
      server.down = true;
      final run = await phone.start(work: work);
      run
        ..sync()
        ..loseConnection();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      await until(() => host.shown.lastOrNull?.keepAwake == false);
      expect(host.shown.last!.detail, 'Waiting for the network');

      server
        ..down = false
        ..holdsUploads = true;
      run.sync();
      await until(() => host.shown.last!.keepAwake);
      expect(host.shown.last!.detail, isNot('Waiting for the network'));
    });
  });

  group('two windows', () {
    late _Run one;
    late _Run two;

    /// Both have the same file, and the first is uploading it.
    Future<void> both() async {
      server.holdsUploads = true;
      one = await phone.start();
      one.sync();
      await one.repository.sendAttachment(one.chat(), phone.pick('1.txt'));
      await until(() => server.requests == 1);
      server.holdsUploads = false;
      two = await phone.start();
      await until(() => two.tasks.isNotEmpty);
    }

    test('cancelled in one, not sent by the other', () async {
      await both();
      await one.repository.cancelUpload(one.tasks.single.id);
      two.sync();
      await quiet();
      expect(server.events, isEmpty);
    });

    test('cancelled in one while the other uploads', () async {
      server.holdsUploads = true;
      await both();
      final gate = server.gate = Completer();
      two.sync();
      await until(() => server.requests == 2);
      await one.repository.cancelUpload(one.tasks.single.id);
      gate.complete();
      await until(() => server.uploads.isNotEmpty);
      await quiet();
      expect(server.events, isEmpty);
    });

    test('cancelled and cleared away in one', () async {
      await both();
      final id = one.tasks.single.id;
      await one.repository.cancelUpload(id);
      await one.repository.cancelUpload(id);
      two.sync();
      await quiet();
      expect(server.events, isEmpty);
    });

    test('Retry works although another start cleared it away', () async {
      server.refuseUploads = 403;
      one = await phone.start();
      one.sync();
      await one.repository.sendAttachment(one.chat(), phone.pick('1.txt'));
      await until(
        () => one.tasks.any((task) => task.state == UploadState.failed),
      );
      final id = one.tasks.single.id;
      AttachmentOutbox(phone.settings).settle(id, OutgoingStop.cancelled);
      two = await phone.start();
      await until(() => phone.outbox.isEmpty && phone.copies.isEmpty);
      server.refuseUploads = 0;
      await one.repository.retryUpload(id);
      await until(() => server.events.isNotEmpty);
      await nothingLeft();
    });

    test('the one that is left sends what the closed one could not', () async {
      server.holdsUploads = true;
      one = await phone.start();
      one.sync();
      await quiet();
      two = await phone.start();
      two.sync();
      await two.repository.sendAttachment(two.chat(), phone.pick('1.txt'));
      await until(() => server.requests == 1);
      await two.close();
      server.holdsUploads = false;
      one.sync();
      await until(() => server.events.isNotEmpty);
      await quiet();
      expect(server.names, ['1.txt']);
      await nothingLeft();
    });
  });

  test('the app is given the list, and says how the files went', () async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    final source = phone.pick('minutes.txt');
    AttachmentOutbox(stores.settings).add(
      OutgoingFile(
        id: 'weft-before',
        account: '@me:example.org',
        roomId: _friend,
        network: ChatNetwork.matrix,
        name: 'minutes.txt',
        from: source.filename,
        mimeType: 'text/plain',
        sizeBytes: source.sizeBytes,
        sentAt: DateTime.now(),
      ),
    );
    final run = await phone.start();
    await run.close();
    run._alive[0] = true;
    final host = _Host();
    final container = ProviderContainer(
      overrides: [
        storesBootstrapProvider.overrideWith((ref) => stores),
        sessionBootstrapProvider.overrideWith((ref) => WeftSessionState.ready),
        matrixSessionProvider.overrideWithValue(_Session(run.client)),
        smsRepositoryProvider.overrideWithValue(null),
        mediaShrinkerProvider.overrideWithValue(_Shrinker(phone.support)),
        backgroundWorkProvider.overrideWithValue(
          BackgroundWork(
            host: host,
            inFront: ValueNotifier(false),
            showAfter: Duration.zero,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sessionBootstrapProvider.future);
    final repository = container.read(chatRepositoryProvider);
    final chat = (repository as MatrixChatRepository).chatForRoom(_friend)!.id;
    final tasks = await repository
        .watchUploads(chat)
        .firstWhere((tasks) => tasks.isNotEmpty);
    expect(tasks.single.plan.filename, 'minutes.txt');
    run.sync();
    await until(() => server.events.isNotEmpty);
    expect(server.events.keys, ['weft-before']);
    await until(() => host.told.isNotEmpty);
    expect(host.told, ['Your attachments were sent']);
    // What it still wants to write down goes to an open database.
    container.dispose();
    await quiet();
  });

  testWidgets('attachments that were not sent are said outside the chat', (
    tester,
  ) async {
    late _Run run;
    await tester.runAsync(() async {
      server.holdsUploads = true;
      run = await phone.start();
      run.sync();
      await run.repository.sendAttachment(run.chat(), phone.pick('1.txt'));
      await run.repository.sendAttachment(
        run.chat(_other),
        phone.pick('2.txt'),
      );
      run.kill();
      phone.settings.setJson(WeftSettings.sendFiles, {
        for (final MapEntry(:key, :value)
            in phone.settings.getJson(WeftSettings.sendFiles)!.entries)
          key: {
            ...value! as Map<String, Object?>,
            if ((value as Map)['room'] == _other) 'at': 1000,
          },
      });
      run = await phone.start(rooms: {_other});
    });

    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        supportedLocales: AppL10n.supportedLocales,
        localizationsDelegates: weftLocalizationsDelegates,
        home: const Scaffold(),
      ),
    );
    final notices = UnsentAttachmentNotices(() => navigator.currentContext)
      ..follow(run.repository);
    addTearDown(notices.stop);
    await tester.runAsync(() async {
      await quiet();
      run.sync();
      await quiet();
    });
    await tester.pumpAndSettle();
    final said = <String>{};
    for (var i = 0; i < 2; i++) {
      said.addAll([
        for (final text in tester.widgetList<Text>(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Text),
          ),
        ))
          ?text.data,
      ]);
      ScaffoldMessenger.of(navigator.currentContext!).hideCurrentSnackBar();
      await tester.pumpAndSettle();
    }
    expect(said, {
      'An attachment was not sent within a day. It is still in its chat.',
      'An attachment was not sent. You are no longer in the chat.',
    });
    await tester.runAsync(phone.close);
    phone = _Phone('outbox-${opened++}', server);
  });

  test('what waits stays on this device', () {
    expect(kSettingsExcludedFromBackup, contains(WeftSettings.sendFiles));
    expect(SyncPolicy.syncsSetting(WeftSettings.sendFiles), isFalse);
  });
}
