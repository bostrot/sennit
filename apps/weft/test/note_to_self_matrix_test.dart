import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/note_to_self.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/note_to_self_account.dart';

/// One note to self per account, whichever device asks and however many ask at
/// once.
void main() {
  late NoteServer server;
  late NoteDevice phone;

  setUp(() async {
    server = NoteServer();
    phone = await NoteDevice.open(server);
  });

  tearDown(() async {
    for (final device in server.devices) {
      await device.repository.dispose();
    }
  });

  test('the first time makes a private, encrypted room and names it', () async {
    final id = await phone.openNote();

    expect(server.note, {'room_id': id});
    final request = server.created.single;
    expect(request['preset'], 'private_chat');
    expect(request['visibility'], 'private');
    expect(request.containsKey('invite'), isFalse);
    expect(
      (request['initial_state']! as List).map((e) => (e as Map)['type']),
      contains('m.room.encryption'),
    );
    final chat = phone.repository.chatForRoom(id)!;
    expect(chat.isNoteToSelf, isTrue);
    expect(chat.isGroup, isFalse);
    expect(chat.contactId, isNull);
    expect(chat.avatarUrl, kNoteToSelfPicture);
    expect(chat.request, isNull);
  });

  test('the second time, two taps and no connection open the same', () async {
    final both = await Future.wait([phone.openNote(), phone.openNote()]);
    expect(both.toSet(), hasLength(1));

    server.offline = true;
    expect(await phone.openNote(), both.first);
    expect(server.created, hasLength(1));
  });

  test('another device opens the one there is', () async {
    final id = await phone.openNote();
    final laptop = await NoteDevice.open(server);
    // It has heard of neither the name nor the room yet.
    final opening = laptop.openNote();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await laptop.sync(accountData: false);

    expect(await opening, id);
    expect(server.created, hasLength(1));
  });

  test('a room that does not arrive is an error, not a second room', () async {
    server
      ..addRoom('!old:example.org')
      ..note = {'room_id': '!old:example.org'};

    await expectLater(phone.openNote(), throwsA(anything));
    expect(server.created, isEmpty);
  });

  test('without a connection nothing is made', () async {
    server.offline = true;
    await expectLater(phone.openNote(), throwsA(isA<SocketException>()));
    server.offline = false;
    expect(server.created, isEmpty);
    expect(server.note, isNull);
  });

  test('two devices at the same time end up in one', () async {
    final laptop = await NoteDevice.open(server);

    final ids = await Future.wait([phone.openNote(), laptop.openNote()]);

    expect(ids.toSet(), hasLength(1));
    expect(server.joined, [ids.first]);
    expect(server.note, {'room_id': ids.first});
  });

  test('a write that lands after this device wrote wins on both', () async {
    var raced = false;
    server.beforeNoteWrite = () async {
      if (raced) return;
      raced = true;
      // The laptop looked before the phone wrote, and writes just after.
      Future<void>.delayed(const Duration(milliseconds: 20), () async {
        server
          ..addRoom('!laptop:example.org', age: Duration.zero)
          ..note = {'room_id': '!laptop:example.org'};
        await phone.sync();
      }).ignore();
    };

    expect(await phone.openNote(), '!laptop:example.org');
    expect(server.joined, ['!laptop:example.org']);
  });

  test('one that was left, or that somebody joined, is made anew', () async {
    final first = await phone.openNote();
    server.rooms[first]!.joined = false;
    await phone.sync();
    final second = await phone.openNote();
    expect(second, isNot(first));

    server.rooms[second]!.members = 2;
    await phone.sync();
    expect(phone.repository.chatForRoom(second)!.isNoteToSelf, isFalse);
    expect(await phone.openNote(), isNot(second));
  });

  test('one made but never named is taken up', () async {
    server.addRoom('!lost:example.org');
    await phone.sync();

    expect(await phone.openNote(), '!lost:example.org');
    expect(server.created, isEmpty);
    expect(server.note, {'room_id': '!lost:example.org'});
  });

  group('a second one', () {
    setUp(() {
      server
        ..addRoom('!kept:example.org')
        ..note = {'room_id': '!kept:example.org'};
    });

    test('is left when nothing is in it', () async {
      server.addRoom('!spare:example.org');
      await phone.sync();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.joined, ['!kept:example.org']);
    });

    test('stays when something is written in it', () async {
      server.addRoom('!spare:example.org').write(r'$note');
      await phone.sync();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.joined, hasLength(2));
    });

    test('stays while its device may still be deciding', () async {
      server.addRoom('!spare:example.org', age: const Duration(seconds: 5));
      await phone.sync();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.joined, hasLength(2));
    });
  });

  test('a chat of one that is no note to self stays what it was', () async {
    server.addRoom('!alone:example.org', asNote: false);
    await phone.sync();
    final chat = phone.repository.chatForRoom('!alone:example.org')!;
    expect(chat.isNoteToSelf, isFalse);
    expect(chat.isGroup, isTrue);
  });

  test('a note from another device is no unread message', () async {
    final id = await phone.openNote();
    final room = phone.client.getRoomById(id)!
      ..notificationCount = 1
      ..highlightCount = 1;
    room.lastEvent = sdk.Event(
      type: 'm.room.message',
      content: {'msgtype': 'm.text', 'body': 'Buy milk'},
      eventId: r'$milk',
      senderId: me,
      originServerTs: DateTime(2026, 12, 20),
      room: room,
    );
    phone.repository.debugRebuild();

    final chat = phone.repository.chatForRoom(id)!;
    expect(chat.lastMessage!.body, 'Buy milk');
    expect(chat.unreadCount, 0);
    expect(chat.unreadMention, isFalse);
  });

  test('typing in it is told to nobody', () async {
    final id = await phone.openNote();
    // Any request would fail.
    server.offline = true;
    await phone.repository.setTyping(id, typing: true);
  });

  test('the own names are the display name and the one in the id', () async {
    expect(await phone.repository.ownNames(), ['Robin Sample', 'robin']);
  });

  test('its account data and creation key keep their names', () {
    // On servers already: renaming either would make every user a new one.
    expect(kNoteToSelfType, 'com.bostrot.weft.note_to_self');
    expect(kNoteToSelfCreateKey, 'com.bostrot.weft.note_to_self');
  });
}
