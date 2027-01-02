import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/message_scheduler.dart';
import 'package:weft/app/sennit_web_providers.dart';
import 'package:weft/services/contacts/separated_chats.dart';
import 'package:weft/services/schedule/scheduled_actions.dart';
import 'package:weft/app/stores.dart';

import 'support/companion_tools_fixtures.dart';

/// Messages for later: at their time, once, and to whom they were for.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final due = toolsNow.add(const Duration(hours: 1));

  Future<ToolsWorld> open({WeftStores? stores}) async {
    final world = ToolsWorld(stores: stores);
    await world.ready();
    return world;
  }

  OutgoingPerson person(ToolsWorld world, String id) =>
      OutgoingPerson.of(world.repository.chats.firstWhere((c) => c.id == id))!;

  ScheduledMessage toAnna(ToolsWorld world) => ScheduledMessage.to(
    person(world, '!anna'),
    id: 'm1',
    body: 'Good luck!',
    dueAt: due,
  );

  ScheduledMessage toBoth(ToolsWorld world) => ScheduledMessage.toMany(
    [person(world, '!anna'), person(world, '!ben')],
    id: 'm2',
    listName: 'Choir',
    body: 'Hi {name}',
    dueAt: due,
  );

  Future<void> tick(ToolsWorld world, [Duration late = Duration.zero]) =>
      withClock(Clock.fixed(due.add(late)), world.scheduler.tick);

  test('goes out at its time and not before', () async {
    final world = await open();
    world.scheduler.schedule(toAnna(world));
    await tick(world, const Duration(seconds: -1));
    expect(world.repository.sent, isEmpty);
    await tick(world);
    expect(world.repository.sent, [
      (chat: '!anna', network: 'whatsapp', body: 'Good luck!'),
    ]);
    expect(world.scheduled, isEmpty);
  });

  test('two ticks at once send it once', () async {
    final world = await open();
    world.scheduler.schedule(toAnna(world));
    final hold = world.repository.hold = Completer<void>();
    final first = tick(world);
    final second = tick(world);
    hold.complete();
    await Future.wait([first, second]);
    await tick(world);
    expect(world.repository.sent, hasLength(1));
  });

  test('nothing goes by itself to a chat taken out of a contact', () async {
    final world = await open();
    world.scheduler
      ..schedule(toAnna(world))
      ..schedule(toBoth(world));
    // While the app runs, or before it is next opened.
    SeparatedChats(world.stores.settings).held = {
      person(world, '!anna').roomId,
    };
    await tick(world);
    await tick(world);
    expect(world.repository.sent.map((m) => m.chat), ['!ben']);
    expect(world.scheduled, hasLength(2));
    expect(world.scheduled.every((m) => m.separated && m.stuck), isTrue);
    expect(world.notices.notSentCount, greaterThan(0));

    final again = await open(stores: world.stores);
    expect(again.scheduled.every((m) => m.separated), isTrue);
    // Neither another time nor another try says who gets it.
    final anna = again.scheduled.firstWhere((m) => m.id == 'm1').failed.single;
    await withClock(Clock.fixed(due), () => again.scheduler.sendAgain('m1'));
    expect(again.repository.sent, isEmpty);
    await withClock(
      Clock.fixed(due),
      () => again.scheduler.sendTo(
        'm1',
        anna,
        again.scheduler.choicesFor('m1', anna).single,
      ),
    );
    expect(again.repository.sent.map((m) => m.chat), ['!anna']);
  });

  test('what was held back goes again once the chat is back', () async {
    final world = await open();
    world.scheduler
      ..schedule(toAnna(world))
      ..schedule(toBoth(world));
    final was = world.scheduled;
    final anna = person(world, '!anna').roomId;
    void hold() => SeparatedChats(world.stores.settings).held = {anna};
    hold();
    await withClock(
      Clock.fixed(due.subtract(const Duration(hours: 1))),
      world.scheduler.tick,
    );
    expect(world.scheduled.any((m) => m.separated), isTrue);
    // Of another chat nothing is let go.
    SeparatedChats(world.stores.settings).released = {'!other'};
    await withClock(
      Clock.fixed(due.subtract(const Duration(hours: 1))),
      world.scheduler.tick,
    );
    expect(world.scheduled.any((m) => m.separated), isTrue);
    SeparatedChats(world.stores.settings).released = {anna};
    await withClock(
      Clock.fixed(due.subtract(const Duration(hours: 1))),
      world.scheduler.tick,
    );
    expect(world.scheduled, was);
    expect(SeparatedChats(world.stores.settings).released, isEmpty);
    await tick(world);
    expect(world.repository.sent, hasLength(3));
  });

  test('held back while the ones before it are being sent', () async {
    final world = await open();
    world.scheduler.schedule(toBoth(world));
    final hold = world.repository.hold = Completer<void>();
    final run = tick(world);
    await Future<void>.delayed(Duration.zero);
    SeparatedChats(world.stores.settings).held = {person(world, '!ben').roomId};
    hold.complete();
    await run;
    expect(world.repository.sent.map((m) => m.chat), ['!anna']);
    expect(world.scheduled.single.separated, isTrue);
  });

  test('the same id is on the list once', () async {
    final world = await open();
    world.scheduler
      ..schedule(toAnna(world))
      ..schedule(toAnna(world));
    expect(world.scheduled, hasLength(1));
  });

  test('due while the app was closed goes out when it is opened', () async {
    final before = await open();
    before.scheduler.schedule(toAnna(before));
    before.container.dispose();
    final world = await open(stores: before.stores);
    await tick(world, const Duration(hours: 9));
    expect(world.repository.sent, hasLength(1));
  });

  test('found on its way after a crash, it waits for the user', () async {
    final before = await open();
    before.scheduler.schedule(toAnna(before));
    before.repository.hold = Completer<void>();
    unawaited(tick(before));
    await Future<void>.delayed(Duration.zero);
    expect(
      before.stores.settings.getString(kScheduleOutboxKey),
      contains('"sending"'),
    );

    // Killed there; whether it went out is not known.
    final world = await open(stores: before.stores);
    await tick(world);
    expect(world.repository.sent, isEmpty);
    expect(world.scheduled.single.stuck, isTrue);
    expect(world.scheduled.single.unsure, isTrue);

    await withClock(Clock.fixed(due), () => world.scheduler.sendAgain('m1'));
    expect(world.repository.sent, hasLength(1));
    expect(world.scheduled, isEmpty);
  });

  test('one that failed is not tried again, and the user is told', () async {
    final world = await open();
    world.scheduler.schedule(toBoth(world));
    world.repository.refuses = {'!ben'};
    await tick(world);
    world.repository.refuses = {};
    await tick(world, const Duration(minutes: 1));
    expect(world.repository.sent.map((s) => s.chat), ['!anna']);
    expect(world.notices.notSentCount, 1);
    expect(world.scheduled.single.stuck, isTrue);

    // By hand, only the one who did not get it.
    await withClock(Clock.fixed(due), () => world.scheduler.sendAgain('m2'));
    expect(world.repository.sent.map((s) => s.chat), ['!anna', '!ben']);
    expect(world.scheduled, isEmpty);
  });

  test('words changed by hand while it goes out send nobody two', () async {
    final world = await open();
    world.scheduler.schedule(toBoth(world));
    world.repository.refuses = {'!ben'};
    // The dialog was opened before, and saved after.
    await tick(world);
    world.repository.refuses = {};
    expect(world.scheduler.edit('m2', body: 'New words', dueAt: due), isTrue);
    await tick(world);
    expect(world.repository.sent.map((s) => s.chat), ['!anna', '!ben']);
  });

  test('each person gets their own, and it is kept as a broadcast', () async {
    final world = await open();
    world.scheduler.schedule(toBoth(world));
    await tick(world);
    expect(world.repository.sent, [
      (chat: '!anna', network: 'whatsapp', body: 'Hi Anna'),
      (chat: '!ben', network: 'signal', body: 'Hi Ben'),
    ]);
    final record = world.container.read(broadcastRecordsProvider).single;
    expect(record.listName, 'Choir');
    expect(record.deliveries.map((d) => d.sent), [true, true]);
  });

  test('cancelled half-way, the rest get nothing', () async {
    final world = await open();
    world.scheduler.schedule(toBoth(world));
    final hold = world.repository.hold = Completer<void>();
    final sending = tick(world);
    await Future<void>.delayed(Duration.zero);
    expect(world.scheduler.cancel('m2'), isTrue);
    hold.complete();
    await sending;
    expect(world.repository.sent.map((s) => s.chat), ['!anna']);
    expect(world.scheduled, isEmpty);
  });

  test('one already leaving cannot be cancelled or changed', () async {
    final world = await open();
    world.scheduler.schedule(toAnna(world));
    final hold = world.repository.hold = Completer<void>();
    final sending = tick(world);
    await Future<void>.delayed(Duration.zero);
    expect(world.scheduler.cancel('m1'), isFalse);
    expect(world.scheduler.edit('m1', body: 'Other'), isFalse);
    hold.complete();
    await sending;
    expect(world.repository.sent.single.body, 'Good luck!');
  });

  test('a chat that is not there yet is waited for, then given up', () async {
    final world = await open();
    world.scheduler.schedule(
      ScheduledMessage.to(
        const OutgoingPerson(
          chatId: '!gone',
          roomId: '!gone',
          network: 'signal',
          name: 'Mia Example',
        ),
        id: 'm3',
        body: 'Hello',
        dueAt: due,
      ),
    );
    await tick(world);
    expect(world.scheduled.single.stuck, isFalse);
    await tick(world, kScheduleChatWait);
    expect(world.scheduled.single.stuck, isTrue);
    expect(world.repository.sent, isEmpty);
  });

  test(
    'from a backup of another device it does not go out by itself',
    () async {
      final phone = await open();
      phone.scheduler.schedule(toBoth(phone));
      final outbox = phone.stores.settings.getString(kScheduleOutboxKey)!;

      final other = await open();
      other.stores.settings
        ..setString(kScheduleDeviceKey, 'another')
        ..setString(kScheduleOutboxKey, outbox);
      await tick(other);
      expect(other.repository.sent, isEmpty);
      expect(other.scheduled.single.stuck, isTrue);
    },
  );

  test('one from before the update still goes out', () async {
    final world = await open();
    world.stores.settings.setString(
      kScheduleOutboxKey,
      jsonEncode({
        'pending': [
          {
            'id': 'send-1',
            'chatId': '!anna',
            'chatTitle': 'Anna Berg',
            'body': 'Hello',
            'dueAtMs': due.millisecondsSinceEpoch,
          },
        ],
      }),
    );
    await tick(world);
    expect(world.repository.sent.single.chat, '!anna');
  });

  test('Sennit Web does not get the list, or it would send as well', () async {
    final world = await open();
    world.scheduler.schedule(toAnna(world));
    final key = world.programKey();
    await world.callAs(key, 'send_message', {
      'recipient': 'Anna',
      'body': 'Hello',
    });
    final given = SennitWebController.sennitWebSettings(world.stores);
    expect(
      given.keys.where((k) => k.startsWith('schedule.') || k == 'mcp.requests'),
      isEmpty,
    );
  });
}
