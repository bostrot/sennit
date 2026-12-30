/// What people without Sennit get with an invitation: the readable line and
/// the event as an `.ics` file, the way their network takes both. Everything
/// is checked as the homeserver receives it; no bridge is involved.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/calendar_file_sender.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/sms_chat_repository.dart';
import 'package:weft/services/agenda/ics_calendar.dart' show parseIcs;
import 'package:weft/services/sms/sms_platform.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_sms/weft_sms.dart' show PhoneNumberParser, SmsProviderType;

import 'support/sms_fixtures.dart';

class _OfflineSession extends WeftMatrixSession {
  _OfflineSession(this._client);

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

  final start = DateTime.utc(2027, 1, 9, 17).toLocal();
  final end = start.add(const Duration(hours: 3));
  const title = 'Müllers Spieleabend; Chips, Dips 🎲';
  const fileName = 'Müllers Spieleabend; Chips, Dips 🎲.ics';
  final line = bridgedCalendarInviteLine(title, start, end: end);

  late sdk.Client client;
  late MatrixChatRepository repository;
  late List<({String room, Map<String, Object?> content})> events;
  late List<({String body, List<int> bytes, Map<String, String> query})> files;
  late List<String> redacted;
  late List<Map<String, Object?>> relations;
  late bool uploadsWork;

  Future<void> open({SmsChatRepository? sms}) async {
    repository = MatrixChatRepository(
      _OfflineSession(client),
      sms: sms,
      transport: MatrixAttachmentTransport(
        session: MatrixApiSession.forClient(client),
        // Stands in for the real cipher: this test is about where the key
        // material goes.
        encryptor: (bytes) async => sdk.EncryptedFile(
          data: Uint8List.fromList(bytes.reversed.toList()),
          k: 'key',
          iv: 'iv',
          sha256: 'hash',
        ),
      ),
    );
    addTearDown(repository.dispose);
  }

  setUp(() async {
    events = [];
    files = [];
    redacted = [];
    relations = [];
    uploadsWork = true;
    final name = 'calendar-file-${DateTime.now().microsecondsSinceEpoch}';
    client = _SignedInClient(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
      httpClient: MockClient((request) async {
        final path = Uri.decodeFull(request.url.path);
        if (path.endsWith('/versions')) {
          return http.Response(
            jsonEncode({
              'versions': ['v1.11'],
            }),
            200,
          );
        }
        if (path.endsWith('/upload')) {
          if (!uploadsWork) return http.Response('{}', 500);
          files.add((
            body: utf8.decode(request.bodyBytes, allowMalformed: true),
            bytes: request.bodyBytes,
            query: request.url.queryParameters,
          ));
          return http.Response(
            jsonEncode({'content_uri': 'mxc://example.org/f${files.length}'}),
            200,
          );
        }
        if (path.contains('/send/')) {
          final content = (jsonDecode(request.body) as Map)
              .cast<String, Object?>();
          final room = path.split('/rooms/').last.split('/').first;
          events.add((room: room, content: content));
          return http.Response(
            jsonEncode({'event_id': '\$sent${events.length}'}),
            200,
          );
        }
        if (path.contains('/redact/')) {
          redacted.add(path.split('/redact/').last.split('/').first);
          return http.Response(jsonEncode({'event_id': r'$redaction'}), 200);
        }
        if (path.contains('/relations/') && path.contains('m.reference')) {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'chunk': relations})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response(jsonEncode({'chunk': <Object>[]}), 200);
      }),
    );
    client
      ..homeserver = Uri.parse('https://example.org')
      ..accessToken = 'token';
  });

  sdk.Room addDm(String roomId, String peer, {bool encrypted = false}) {
    final room = sdk.Room(
      id: roomId,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 2,
        'm.invited_member_count': 0,
        'm.heroes': [peer],
      }),
    );
    void state(String type, String key, Map<String, Object?> content) =>
        room.setState(
          sdk.Event(
            type: type,
            stateKey: key,
            content: content,
            eventId: '\$$type$roomId',
            senderId: peer,
            originServerTs: DateTime(2026, 12, 1),
            room: room,
          ),
        );
    state(sdk.EventTypes.RoomMember, peer, {
      'membership': 'join',
      'displayname': 'Anna',
    });
    if (encrypted) {
      state(sdk.EventTypes.Encryption, '', {
        'algorithm': sdk.AlgorithmTypes.megolmV1AesSha2,
      });
    }
    room.lastEvent = sdk.Event(
      type: sdk.EventTypes.Message,
      content: const {'msgtype': 'm.text', 'body': 'Hi'},
      eventId: '\$last$roomId',
      senderId: peer,
      originServerTs: DateTime(2026, 12, 6),
      room: room,
    );
    client.accountData['m.direct'] = sdk.BasicEvent(
      type: 'm.direct',
      content: {
        ...?client.accountData['m.direct']?.content,
        peer: [roomId],
      },
    );
    client.rooms.add(room);
    return room;
  }

  Future<void> send(String roomId, {ChatNetwork? via}) =>
      repository.sendCalendarInvite(
        repository.chatForRoom(roomId)!.id,
        title: title,
        start: start,
        end: end,
        via: via,
      );

  String flat(String ics) => ics.replaceAll('\r\n ', '');

  void expectReadable(String ics) {
    final found = parseIcs(
      ics,
    ).eventsBetween(DateTime(2027), DateTime(2027, 2)).single;
    expect(found.title, title);
    expect(found.start, start);
    expect(found.end, end);
  }

  void expectPrivate(String text) {
    for (final secret in ['example.org', '@me', 'telegram_', 'whatsapp_']) {
      expect(text, isNot(contains(secret)));
    }
    for (final property in ['ORGANIZER', 'ATTENDEE', 'VALARM', 'MATRIX']) {
      expect(text.toUpperCase(), isNot(contains(property)));
    }
  }

  test('the routes per network', () {
    CalendarFileRoute of(ChatNetwork network) => calendarFileRouteOf(network);
    for (final network in [
      ChatNetwork.matrix,
      ChatNetwork.whatsapp,
      ChatNetwork.signal,
      ChatNetwork.telegram,
      ChatNetwork.slack,
      ChatNetwork.linkedin,
    ]) {
      expect(of(network), CalendarFileRoute.captioned, reason: network.id);
    }
    for (final network in [
      ChatNetwork.messenger,
      ChatNetwork.discord,
      ChatNetwork.mattermost,
      ChatNetwork.googlechat,
      ChatNetwork.imessage,
    ]) {
      expect(of(network), CalendarFileRoute.after, reason: network.id);
    }
    for (final network in [
      ChatNetwork.sms,
      ChatNetwork.gmessages,
      ChatNetwork.instagram,
      ChatNetwork.twitter,
      ChatNetwork.bluesky,
      ChatNetwork.kleinanzeigen,
      ChatNetwork.unknown,
    ]) {
      expect(of(network), CalendarFileRoute.none, reason: network.id);
    }
  });

  test('a network with captions: one message, file and text', () async {
    addDm('!tg:example.org', '@telegram_42:example.org');
    await open();
    await send('!tg:example.org');

    final content = events.single.content;
    expect(content['msgtype'], 'm.file');
    expect(content['body'], line);
    expect(content['filename'], fileName);
    expect(content['url'], 'mxc://example.org/f1');
    expect((content['info']! as Map)['mimetype'], 'text/calendar');
    // Still the card for every Sennit, older ones included.
    final block = content[kCalendarInviteKey]! as Map;
    expect(block['title'], title);
    expect(content[kCalendarFileKey], isNull);

    final ics = files.single.body;
    expect(files.single.query['filename'], fileName);
    expectReadable(ics);
    expectPrivate(ics);
    expect(ics, contains('METHOD:PUBLISH'));
    expect(flat(ics), contains('UID:${block['uid']}\r\n'));
    expect(
      block['uid'],
      matches(RegExp(r'^weft-[0-9a-f]{32}@weft\.bostrot\.com$')),
    );
  });

  test('an encrypted chat: the file is encrypted like any other', () async {
    addDm('!wa:example.org', '@whatsapp_49:example.org', encrypted: true);
    await open();
    await send('!wa:example.org');

    final content = events.single.content;
    expect(content['msgtype'], 'm.file');
    expect(content['body'], line);
    expect(content.containsKey('url'), isFalse);
    final file = content['file']! as Map;
    expect(file['url'], 'mxc://example.org/f1');
    expect((file['key']! as Map)['k'], 'key');
    // The server sees neither the words nor the name.
    expect(files.single.body, isNot(contains('VEVENT')));
    expect(files.single.query.containsKey('filename'), isFalse);
    expectReadable(utf8.decode(files.single.bytes.reversed.toList()));
  });

  test('a network without captions: the text, then the file', () async {
    addDm('!dc:example.org', '@discord_7:example.org');
    await open();
    await send('!dc:example.org');

    expect(events, hasLength(2));
    final [text, file] = [for (final event in events) event.content];
    expect(text['msgtype'], 'm.text');
    expect(text['body'], line);
    expect(text[kCalendarInviteKey], isA<Map<String, Object?>>());
    expect(file['msgtype'], 'm.file');
    expect(file['body'], fileName);
    // One card in Sennit: the file says which card it belongs to.
    expect(file[kCalendarFileKey], (text[kCalendarInviteKey]! as Map)['uid']);
    expect((file['m.relates_to']! as Map)['event_id'], r'$sent1');
    expectReadable(files.single.body);
  });

  test('a network without files gets the text alone', () async {
    addDm('!bs:example.org', '@bluesky_7:example.org');
    await open();
    await send('!bs:example.org');
    expect(events.single.content['msgtype'], 'm.text');
    expect(events.single.content['body'], line);
    expect(files, isEmpty);
  });

  test('a failed upload costs the file, not the invitation', () async {
    addDm('!tg:example.org', '@telegram_42:example.org');
    await open();
    uploadsWork = false;
    await send('!tg:example.org');
    expect(events.single.content['msgtype'], 'm.text');
    expect(events.single.content['body'], line);
    expect(events.single.content[kCalendarInviteKey], isNotNull);
  });

  test('a merged chat: the network chosen for the message decides', () async {
    addDm('!tg:example.org', '@telegram_42:example.org');
    addDm('!bs:example.org', '@bluesky_7:example.org');
    await open();
    await repository.mergeHandles(
      '@telegram_42:example.org',
      '@bluesky_7:example.org',
    );
    expect(repository.chatForRoom('!tg:example.org')!.sources, hasLength(2));

    await send('!tg:example.org', via: ChatNetwork.bluesky);
    expect(events.single.room, '!bs:example.org');
    expect(events.single.content['msgtype'], 'm.text');
    expect(files, isEmpty);

    await send('!tg:example.org', via: ChatNetwork.telegram);
    expect(events.last.room, '!tg:example.org');
    expect(events.last.content['msgtype'], 'm.file');
    expect(files, hasLength(1));
  });

  test('SMS: the line as a text message', () async {
    final platform = FakeSmsChannel()
      ..threads = [smsThreadRow(id: '7', title: 'Anna')]
      ..sentRow = smsRow(id: '9', type: SmsProviderType.outbox);
    final gateway = SmsPlatform(channel: platform.channel);
    final sms = SmsChatRepository(
      gateway: gateway,
      parser: const PhoneNumberParser(defaultCountryCode: '44'),
    );
    await open(sms: sms);
    await pumpEventQueue();
    addTearDown(gateway.dispose);
    addTearDown(platform.dispose);

    await repository.sendCalendarInvite(
      sms.chats.single.id,
      title: title,
      start: start,
      end: end,
    );
    expect((platform.arguments['sendMessage']! as Map)['body'], line);
    expect(events, isEmpty);
    expect(files, isEmpty);
  });

  group('changes', () {
    const uid = 'weft-abc@weft.bostrot.com';
    final block = {
      'uid': uid,
      'title': title,
      'start': start.toUtc().toIso8601String(),
      'end': end.toUtc().toIso8601String(),
    };

    Future<void> stored(sdk.Room room, {String msgtype = 'm.file'}) =>
        client.database.storeEventUpdate(
          room.id,
          sdk.Event(
            type: sdk.EventTypes.Message,
            content: {
              'msgtype': msgtype,
              'body': line,
              kCalendarInviteKey: block,
            },
            eventId: r'$invite',
            senderId: '@me:example.org',
            originServerTs: DateTime.now().subtract(const Duration(hours: 2)),
            room: room,
          ),
          sdk.EventUpdateType.timeline,
          client,
        );

    int sequenceIn(String ics) =>
        int.parse(RegExp(r'SEQUENCE:(\d+)').firstMatch(ics)![1]!);

    test('a new time on a network: an edit, then the new file', () async {
      final room = addDm('!tg:example.org', '@telegram_42:example.org');
      await stored(room);
      await open();
      final later = start.add(const Duration(days: 1));
      final moved = bridgedCalendarInviteLine(
        title,
        later,
        end: later.add(const Duration(hours: 3)),
      );
      await repository.editCalendarInvite(
        room.id,
        r'$invite',
        title: title,
        start: later,
        end: later.add(const Duration(hours: 3)),
      );

      expect(events, hasLength(2));
      final edit = events.first.content;
      expect((edit['m.new_content']! as Map)['body'], moved);
      expect((edit['m.new_content']! as Map)['msgtype'], 'm.text');
      final file = events.last.content;
      expect(file['body'], moved);
      expect(file['filename'], fileName);
      expect(file[kCalendarFileKey], uid);
      final ics = files.single.body;
      expect(ics, contains('UID:$uid'));
      expect(ics, contains('DTSTART:20270110T170000Z'));
      expect(sequenceIn(ics), greaterThanOrEqualTo(7200));
      expectPrivate(ics);
    });

    test('calling it off: a cancelled file with the same uid', () async {
      final room = addDm('!tg:example.org', '@telegram_42:example.org');
      await stored(room);
      await open();
      await repository.editCalendarInvite(
        room.id,
        r'$invite',
        title: title,
        start: start,
        end: end,
        cancelled: true,
        bridgedText: '🚫 Abgesagt: $line',
      );
      expect(events.last.content['body'], '🚫 Abgesagt: $line');
      final ics = files.single.body;
      expect(ics, contains('METHOD:CANCEL'));
      expect(ics, contains('STATUS:CANCELLED'));
      expect(ics, contains('UID:$uid'));
      expect(sequenceIn(ics), greaterThan(0));
    });

    test('Matrix: the edit itself carries the new file', () async {
      final room = addDm('!mx:example.org', '@anna:example.org');
      await stored(room);
      await open();
      await repository.editCalendarInvite(
        room.id,
        r'$invite',
        title: title,
        start: start,
        end: end,
      );
      final edited = events.single.content['m.new_content']! as Map;
      expect(edited['msgtype'], 'm.file');
      expect(edited['url'], 'mxc://example.org/f1');
      expect(edited[kCalendarInviteKey], isNotNull);
    });

    test('a network without files gets the edit alone', () async {
      final room = addDm('!bs:example.org', '@bluesky_7:example.org');
      await stored(room, msgtype: 'm.text');
      await open();
      await repository.editCalendarInvite(
        room.id,
        r'$invite',
        title: title,
        start: start,
        end: end,
      );
      expect(events, hasLength(1));
      expect(files, isEmpty);
    });

    test('deleting the card deletes the files nobody can see', () async {
      final room = addDm('!dc:example.org', '@discord_7:example.org');
      await stored(room, msgtype: 'm.text');
      await open();
      Map<String, Object?> related(String id, Map<String, Object?> content) => {
        'type': 'm.room.message',
        'event_id': id,
        'sender': '@me:example.org',
        'origin_server_ts': 1798000000000,
        'content': {'msgtype': 'm.text', 'body': 'x', ...content},
      };
      relations = [
        related(r'$file', {kCalendarFileKey: uid}),
        related(r'$other', const {}),
      ];
      await repository.redact(repository.chatForRoom(room.id)!.id, r'$invite');
      expect(redacted, containsAll([r'$invite', r'$file']));
      expect(redacted, isNot(contains(r'$other')));
    });
  });
}
