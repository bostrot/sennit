import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

/// A chat stops waiting for the user's answer the moment they send one —
/// "needs reply" and reply reminders read [isUnanswered] off the inbox, so
/// this is the inbox getting the answer right while it is still on its way.
class _Session extends WeftMatrixSession {
  _Session(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _SignedInClient extends sdk.Client {
  _SignedInClient(super.clientName, {required super.database});

  @override
  String? get userID => me;
}

const me = '@me:example.org';
const anna = '@whatsapp_4915100012345:example.org';
const roomAnna = '!anna:example.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late sdk.Client client;
  late sdk.Room room;
  late WeftDatabase weftDb;
  late SettingsStore settings;
  MatrixChatRepository? repository;

  setUp(() async {
    weftDb = WeftDatabase.openAt(':memory:');
    settings = SettingsStore(weftDb);
    final name = 'needs-reply-${DateTime.now().microsecondsSinceEpoch}';
    client = _SignedInClient(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(
          '${Directory.systemTemp.createTempSync('needs-reply').path}/sdk.sqlite',
        ),
      ),
    );
    room = sdk.Room(
      id: roomAnna,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 2,
        'm.invited_member_count': 0,
        'm.heroes': [anna],
      }),
    );
    client.rooms.add(room);
  });

  tearDown(() async {
    await repository?.dispose();
    repository = null;
    weftDb.dispose();
  });

  sdk.Event message(
    String id,
    DateTime ts, {
    String sender = anna,
    sdk.EventStatus status = sdk.EventStatus.synced,
    String? transactionId,
  }) => sdk.Event(
    type: sdk.EventTypes.Message,
    content: {'msgtype': 'm.text', 'body': id},
    eventId: id,
    senderId: sender,
    originServerTs: ts,
    status: status,
    unsigned: transactionId == null ? null : {'transaction_id': transactionId},
    room: room,
  );

  /// Through the doors a sync uses: the database, the room's `lastEvent`,
  /// and the timeline stream.
  Future<void> arrive(sdk.Event event) async {
    if (event.status.isSynced) {
      await client.database.storeEventUpdate(
        room.id,
        event,
        sdk.EventUpdateType.timeline,
        client,
      );
    }
    room.lastEvent = event;
    client.onTimelineEvent.add(event);
    await _settle();
  }

  Future<MatrixChatRepository> start({AttachmentBytesLoader? readBytes}) async {
    final started = MatrixChatRepository(
      _Session(client),
      settings: settings,
      readBytes: readBytes ?? (_) async => Uint8List(0),
    );
    repository = started;
    await _settle();
    started.debugRebuild();
    return started;
  }

  Chat chat() {
    repository!.debugRebuild();
    return repository!.chatForRoom(roomAnna)!;
  }

  test('an answer sent from a phone whose clock is behind the server is an '
      'answer while it is still going out', () async {
    final now = DateTime.now();
    await arrive(message(r'$anna', now));
    await start();
    expect(isUnanswered(chat()), isTrue);

    // The SDK's local echo carries the phone's clock: a minute behind.
    await arrive(
      message(
        'txn1',
        now.subtract(const Duration(minutes: 1)),
        sender: me,
        status: sdk.EventStatus.sending,
      ),
    );
    expect(chat().lastMessage!.isOwn, isTrue);
    expect(isUnanswered(chat()), isFalse);

    // The first try failed; the send queue holds it for the connection.
    await arrive(
      message(
        'txn1',
        now.subtract(const Duration(minutes: 1)),
        sender: me,
        status: sdk.EventStatus.error,
      ),
    );
    expect(isUnanswered(chat()), isFalse);

    // And the server's echo lands with the server's time.
    await arrive(
      message(
        r'$mine',
        now.add(const Duration(seconds: 3)),
        sender: me,
        transactionId: 'txn1',
      ),
    );
    expect(chat().lastMessage!.eventId, r'$mine');
    expect(isUnanswered(chat()), isFalse);
  });

  test('an attachment still uploading is an answer', () async {
    await arrive(message(r'$anna', DateTime.now()));
    final bytes = Completer<Uint8List>();
    final repo = await start(readBytes: (_) => bytes.future);
    expect(isUnanswered(chat()), isTrue);

    final note = Uint8List.fromList(utf8.encode('a long video'));
    await repo.sendAttachment(
      roomAnna,
      AttachmentSource(
        filename: 'holiday.mp4',
        sizeBytes: note.length,
        header: note,
        declaredMimeType: 'video/mp4',
      ),
    );
    await _settle();

    final waiting = chat();
    expect(waiting.lastMessage!.isOwn, isTrue);
    expect(waiting.lastMessage!.body, 'holiday.mp4');
    expect(isUnanswered(waiting), isFalse);
    // The same preview however often the inbox is rebuilt.
    expect(chat().lastMessage, waiting.lastMessage);

    // Cancelled, it is not on its way any more: the chat waits again.
    final task = (await repo.watchUploads(roomAnna).first).single;
    await repo.cancelUpload(task.id);
    await _settle();
    expect(isUnanswered(chat()), isTrue);
  });
}

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
