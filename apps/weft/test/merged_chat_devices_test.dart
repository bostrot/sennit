import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/account_server.dart';

/// A contact merged on one device of an account, opened on another that has
/// only just signed in. Both run the real client, sync loop and database
/// against an offline server.
///
/// The contact is the user's own chat with themselves on four networks. Its
/// names differ, so nothing merges it but the user's own verdict.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const networks = ['whatsapp', 'signal', 'telegram', 'discord'];
  String roomOf(String network) => '!$network:example.org';
  String peerOf(String network) => '@${network}_1:example.org';
  final all = {for (final n in networks) roomOf(n)};

  late AccountServer server;
  late FakeDevice phone;
  late List<FakeDevice> open;

  Future<FakeDevice> signIn(String name, {bool verified = true}) async {
    final device = await FakeDevice.signIn(server, name, verified: verified);
    open.add(device);
    return device;
  }

  /// The merged chat with [device]'s rooms of it, or null.
  Future<Chat?> mergedOn(FakeDevice device) async =>
      (await device.chats).where((c) => c.isMerged).firstOrNull;

  Future<Set<String>> openedRooms(FakeDevice device, String chatId) async {
    final timeline = await device.repository.timelineFor(chatId);
    return {for (final source in timeline.sources) source.roomId};
  }

  /// Waits until [chatId] opens with exactly [rooms] on [device].
  ///
  /// The rooms of a sync join an open chat a moment after it, and how long
  /// that takes depends on how busy the machine is.
  Future<void> untilOpensWith(
    FakeDevice device,
    String chatId,
    Set<String> rooms,
  ) async {
    final waited = Stopwatch()..start();
    var opened = await openedRooms(device, chatId);
    while (!setEquals(opened, rooms) &&
        waited.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      opened = await openedRooms(device, chatId);
    }
    expect(opened, rooms);
  }

  setUp(() async {
    open = [];
    server = AccountServer();
    for (final n in networks) {
      server.addRoom(FakeRoom(roomOf(n), peer: peerOf(n), name: 'Robin on $n'));
    }
    phone = await signIn('phone');
    await phone.catchUp();
    for (final n in networks.skip(1)) {
      await phone.repository.mergeHandles(peerOf(networks.first), peerOf(n));
    }
    expect((await mergedOn(phone))!.roomIds.toSet(), all);
    expect(await phone.deviceSync.run(), SyncOutcome.synced);
  });

  tearDown(() async {
    for (final device in open) {
      await device.close();
    }
  });

  test('is merged there too once the first sync is done', () async {
    final tablet = await signIn('tablet');
    await tablet.catchUp();
    await tablet.deviceSync.run();

    final chat = await mergedOn(tablet);
    expect(chat?.roomIds.toSet(), all);
    expect(await openedRooms(tablet, chat!.id), all);
  });

  test('is merged when the verdicts arrive before its rooms', () async {
    server.heldBack.addAll(all);
    final tablet = await signIn('tablet');
    await tablet.catchUp();
    await tablet.deviceSync.run();
    expect(await tablet.chats, isEmpty);

    all.toList().forEach(server.release);
    await tablet.catchUp();

    final chat = await mergedOn(tablet);
    expect(chat?.roomIds.toSet(), all);
    expect(await openedRooms(tablet, chat!.id), all);
  });

  test('opens with the rooms that are there, and the rest join in', () async {
    final late = [roomOf('telegram'), roomOf('discord')];
    server.heldBack.addAll(late);
    final tablet = await signIn('tablet');
    await tablet.catchUp();
    await tablet.deviceSync.run();

    final chat = (await mergedOn(tablet))!;
    expect(await openedRooms(tablet, chat.id), all.difference(late.toSet()));
    final epoch = tablet.repository.timelineEpoch;

    late.forEach(server.release);
    await tablet.catchUp();

    await untilOpensWith(tablet, chat.id, all);
    expect((await mergedOn(tablet))!.id, chat.id);
    expect(
      tablet.repository.timelineEpoch,
      isNot(epoch),
      reason: 'an open screen is told to look again',
    );
  });

  test('its id finds the one room that is there', () async {
    final tablet = await signIn('tablet');
    await tablet.catchUp();
    await tablet.deviceSync.run();
    final chat = (await mergedOn(tablet))!;

    // What a notification or a link names after all but one room went away.
    networks.skip(1).map(roomOf).forEach(server.leave);
    await tablet.catchUp();

    final left = tablet.repository.chatForRoom(chat.id);
    expect(left?.roomIds, [roomOf('whatsapp')]);
    expect(await openedRooms(tablet, left!.id), {roomOf('whatsapp')});
  });

  test('its id still finds it after the verdicts of another device moved it '
      'to another contact', () async {
    final tablet = await signIn('tablet', verified: false);
    await tablet.catchUp();
    // Two pairs merged here, before this device could read the phone's.
    await tablet.repository.mergeHandles(peerOf('discord'), peerOf('signal'));
    await tablet.repository.mergeHandles(
      peerOf('whatsapp'),
      peerOf('telegram'),
    );
    final before = [
      for (final chat in await tablet.chats)
        if (chat.isMerged) chat.id,
    ];
    expect(before, hasLength(2));

    tablet.verified = true;
    expect(await tablet.deviceSync.run(), SyncOutcome.synced);

    final chat = (await mergedOn(tablet))!;
    expect(chat.roomIds.toSet(), all);
    for (final id in before) {
      expect(tablet.repository.chatForRoom(id)?.id, chat.id);
    }
  });

  test('follows a room the bridge replaced', () async {
    final tablet = await signIn('tablet');
    await tablet.catchUp();
    await tablet.deviceSync.run();
    final chat = (await mergedOn(tablet))!;
    expect(await openedRooms(tablet, chat.id), all);

    const moved = '!signal2:example.org';
    server
      ..leave(roomOf('signal'))
      ..addRoom(FakeRoom(moved, peer: peerOf('signal'), name: 'Robin again'));
    await tablet.catchUp();

    await untilOpensWith(tablet, chat.id, {
      ...all.difference({roomOf('signal')}),
      moved,
    });
  });

  test('opens again after every room was replaced under it', () async {
    final tablet = await signIn('tablet');
    await tablet.catchUp();
    await tablet.deviceSync.run();
    final chat = (await mergedOn(tablet))!;

    // Between the sync and the inbox catching up with it, the inbox still
    // lists rooms this device no longer has: the error of the bug report.
    final gone = [...tablet.client.rooms];
    tablet.client.rooms.clear();
    await expectLater(
      tablet.repository.timelineFor(chat.id),
      throwsA(isA<StateError>()),
    );

    tablet.client.rooms.addAll(gone);
    tablet.repository.debugRebuild();
    expect(await openedRooms(tablet, chat.id), all);
  });

  test('a fresh sign-in shows the chats unmerged until it is verified, and '
      'merged from then on', () async {
    final tablet = await signIn('tablet', verified: false);
    await tablet.catchUp();
    expect(await tablet.deviceSync.run(), SyncOutcome.noKey);
    expect(await mergedOn(tablet), isNull);
    // What was opened before still names a chat afterwards.
    expect(await openedRooms(tablet, roomOf('signal')), {roomOf('signal')});

    tablet.verified = true;
    expect(await tablet.deviceSync.run(), SyncOutcome.synced);

    final chat = tablet.repository.chatForRoom(roomOf('signal'))!;
    expect(chat.roomIds.toSet(), all);
    expect(await openedRooms(tablet, chat.id), all);
  });

  test('a device without the rooms takes nothing from the others', () async {
    server.heldBack.addAll(all);
    final tablet = await signIn('tablet');
    await tablet.catchUp();
    for (var round = 0; round < 3; round++) {
      await tablet.deviceSync.run();
      tablet.repository.reloadSyncedPreferences();
      await phone.catchUp();
      await phone.deviceSync.run();
    }

    expect(phone.stores.identity.loadDecisions(), hasLength(3));
    expect(
      phone.stores.identity.loadDecisions().map((d) => d.verdict).toSet(),
      {'merged'},
    );
    expect((await mergedOn(phone))!.roomIds.toSet(), all);
    expect(tablet.stores.identity.loadDecisions(), hasLength(3));
  });

  test('a first sync still under way is said so', () async {
    server.firstSync = Completer<void>();
    final tablet = await signIn('tablet');
    expect(tablet.repository.receivingFirstSync, isTrue);

    server.firstSync!.complete();
    await tablet.catchUp();
    expect(tablet.repository.receivingFirstSync, isFalse);
  });
}
