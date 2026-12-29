import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_store/weft_store.dart';

import 'support/bridged_group.dart';

/// Which room came after which, and who was ever in a group.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const newRoom = '!dm-new:example.org';
  late BridgedGroup account;
  late SettingsStore settings;
  MatrixChatRepository? repository;

  setUp(() async {
    account = await BridgedGroup.open();
    settings = SettingsStore(WeftDatabase.openAt(':memory:'));
    repository = null;
  });
  tearDown(() => repository?.dispose());

  Future<MatrixChatRepository> start() async =>
      repository = await account.repository(settings: settings);

  void state(sdk.Room room, String type, Map<String, Object?> content) =>
      room.setState(
        sdk.Event(
          type: type,
          stateKey: '',
          content: content,
          eventId: '\$$type${room.id}',
          senderId: signalBot,
          originServerTs: DateTime(2026, 12),
          room: room,
        ),
      );

  group('a new room with the same person', () {
    test(
      'takes the place of the one that is gone, and is remembered',
      () async {
        final old = account.direct(maraSignalRoom, maraSignal, 'Mara');
        final repo = await start();
        expect(repo.replacedRooms, isEmpty);
        account.client.rooms.remove(old);
        repo.debugRebuild();
        expect(repo.replacedRooms, isEmpty);
        account.direct(newRoom, maraSignal, 'Mara');
        repo.debugRebuild();
        expect(repo.replacedRooms, {maraSignalRoom: newRoom});
        // And again: straight to the last one.
        account.client.rooms.removeWhere((r) => r.id == newRoom);
        account.direct('!third:example.org', maraSignal, 'Mara');
        repo.debugRebuild();
        final expected = {
          maraSignalRoom: '!third:example.org',
          newRoom: '!third:example.org',
        };
        expect(repo.replacedRooms, expected);
        await repo.dispose();
        expect((await start()).replacedRooms, expected);
      },
    );

    test('takes no place while the old one is there', () async {
      account.direct(maraSignalRoom, maraSignal, 'Mara');
      final repo = await start();
      account.direct(newRoom, maraSignal, 'Mara');
      repo.debugRebuild();
      expect(repo.replacedRooms, isEmpty);
    });
  });

  group('a group that moved', () {
    late sdk.Room old;
    late sdk.Room next;
    setUp(() {
      old = account.group({jule: 'Jule', tilman: 'Tilman'});
      next = sdk.Room(
        id: '!garden2:example.org',
        client: account.client,
        summary: old.summary,
      );
      account.client.rooms.add(next);
    });

    test('when both rooms say so', () async {
      state(old, sdk.EventTypes.RoomTombstone, {'replacement_room': next.id});
      state(next, sdk.EventTypes.RoomCreate, {
        'predecessor': {'room_id': old.id},
      });
      expect((await start()).replacedRooms, {old.id: next.id});
    });

    test('not when only the new one claims it', () async {
      state(next, sdk.EventTypes.RoomCreate, {
        'predecessor': {'room_id': old.id},
      });
      expect((await start()).replacedRooms, isEmpty);
    });

    test('not into a chat with one person', () async {
      final mara = account.direct(maraSignalRoom, maraSignal, 'Mara');
      state(old, sdk.EventTypes.RoomTombstone, {'replacement_room': mara.id});
      state(mara, sdk.EventTypes.RoomCreate, {
        'predecessor': {'room_id': old.id},
      });
      expect((await start()).replacedRooms, isEmpty);
    });
  });

  group('who was never in a group', () {
    test('is asked of the groups they could be in', () async {
      account.direct(maraWhatsAppRoom, maraWhatsApp, 'Mara');
      final room = account.group({jule: 'Jule', tilman: 'Tilman'});
      // Left it again.
      account.left(room, maraSignal);
      final repo = await start();
      final (:never, :complete) = await repo.neverInGroup({
        maraSignal,
        maraWhatsApp,
        jule,
        unknown,
      });
      expect(never, {maraWhatsApp, unknown});
      expect(complete, isTrue);
    });

    test('is not known when the server does not say', () async {
      account
        ..group({jule: 'Jule', tilman: 'Tilman'})
        ..membersOffline = true;
      final repo = await start();
      final (:never, :complete) = await repo.neverInGroup({
        maraWhatsApp,
        unknown,
      });
      // A stand-in from WhatsApp is in no Signal group.
      expect(never, {maraWhatsApp});
      expect(complete, isFalse);
    });
  });
}
