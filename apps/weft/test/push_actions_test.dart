import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/push_actions.dart';
import 'package:weft_domain/weft_domain.dart';

/// What `PushActions.swift` keeps, for more than one run of the app.
class _Disk implements PushActionGateway {
  final kept = <PushAction>[];
  final unsent = <String>[];
  void Function()? _pressed;

  void press(PushAction action) {
    kept.add(action);
    _pressed?.call();
  }

  @override
  Future<List<PushAction>> pending(void Function() onPressed) async {
    _pressed = onPressed;
    return [...kept];
  }

  @override
  Future<void> settled(String id, {bool sent = true}) async {
    kept.removeWhere((a) => a.id == id);
    if (!sent) unsent.add(id);
  }

  @override
  Future<void> clear() async => kept.clear();
}

/// One run of the app on [disk].
class _App {
  _App(this.disk);

  final _Disk disk;
  final log = <String>[];
  final chats = <String, Chat>{'!a': _chat('!a'), '!b': _chat('!b')};
  bool caughtUp = true;
  bool reached = true;
  Completer<void>? sending;

  late final runner = PushActionRunner(
    gateway: disk,
    chatForRoom: (roomId) => chats[roomId],
    caughtUp: () async => caughtUp,
    sendOnce: (chatId, text, {required id}) async {
      if (chatId == '!a') await sending?.future;
      if (!reached) return false;
      log.add('send $chatId $text $id');
      return true;
    },
    markReadUpTo: (roomId, eventId) async {
      if (!reached) throw StateError('offline');
      log.add('read $roomId $eventId');
    },
    markRead: (chatId) async => log.add('read all $chatId'),
    mute: (chatId, until) => log.add('mute $chatId $until'),
    remind: (chat, at) async => log.add('remind ${chat.id} $at'),
    keepUnsent: (action, chat) =>
        log.add('kept ${action.roomId} ${chat?.id} ${action.text}'),
  );
}

Chat _chat(
  String id, {
  List<String>? rooms,
  ChatNetwork network = ChatNetwork.matrix,
}) => Chat(
  id: id,
  title: id,
  sources: [
    for (final room in rooms ?? [id])
      ChatSource(roomId: room, network: network),
  ],
);

final _now = DateTime(2030, 1, 2, 12);

PushAction _press(
  String action, {
  String id = 'p1',
  String room = '!a',
  String text = '',
  Duration ago = Duration.zero,
}) => PushAction(
  id: id,
  actionId: action,
  roomId: room,
  eventId: r'$e',
  text: text,
  pressedAt: _now.subtract(ago),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<T> at<T>(Future<T> Function() body, [DateTime? now]) =>
      withClock(Clock.fixed(now ?? _now), body);

  const reply = WeftNotificationActions.reply;

  test('a reply is sent under its own id, then the chat is read', () async {
    final disk = _Disk()..press(_press(reply, text: ' hi '));
    final app = _App(disk);
    await at(app.runner.run);
    expect(app.log, ['send !a hi p1', r'read !a $e', 'read all !a']);
    expect(disk.kept, isEmpty);
    expect(disk.unsent, isEmpty);
  });

  test('a press while the app runs is done at once', () async {
    final disk = _Disk();
    final app = _App(disk);
    await at(() async {
      await app.runner.run();
      disk.press(_press(reply, text: 'hi'));
      await pumpEventQueue();
    });
    expect(app.log.first, 'send !a hi p1');
  });

  test('a reply on a merged contact goes to the merged chat', () async {
    final disk = _Disk()..press(_press(reply, room: '!leg', text: 'hi'));
    final app = _App(disk);
    app.chats['!leg'] = _chat('merged:1', rooms: ['!leg', '!other']);
    await at(app.runner.run);
    expect(app.log, [
      'send merged:1 hi p1',
      r'read !leg $e',
      'read all merged:1',
    ]);
  });

  test('stopped in the middle, the next start does it', () async {
    final disk = _Disk()..press(_press(reply, text: 'hi'));
    final stopped = _App(disk)..sending = Completer();
    unawaited(at(stopped.runner.run));
    await pumpEventQueue();
    expect(disk.kept, hasLength(1));

    final next = _App(disk);
    await at(next.runner.run);
    expect(next.log.first, 'send !a hi p1');
    expect(disk.kept, isEmpty);
  });

  test('a reply that waits holds back no other chat', () async {
    final disk = _Disk()..press(_press(reply, text: 'one'));
    final app = _App(disk)..sending = Completer();
    await at(() async {
      final first = app.runner.run();
      await pumpEventQueue();
      disk.press(_press(reply, id: 'p2', room: '!b', text: 'two'));
      await pumpEventQueue();
      expect(app.log.first, 'send !b two p2');
      app.sending!.complete();
      await first;
      await pumpEventQueue();
    });
    expect(app.log.where((l) => l.startsWith('send')), [
      'send !b two p2',
      'send !a one p1',
    ]);
  });

  test('a reply in the send queue leaves the notice to iOS', () async {
    final disk = _Disk()..press(_press(reply, text: 'hi'));
    final app = _App(disk)..reached = false;
    await at(app.runner.run);
    expect(disk.unsent, ['p1']);
    expect(disk.kept, isEmpty);
  });

  test('a chat that is not here yet is waited for', () async {
    final disk = _Disk()..press(_press(reply, room: '!new', text: 'hi'));
    final app = _App(disk)..caughtUp = false;
    await at(app.runner.run);
    expect(app.log, isEmpty);
    expect(disk.kept, hasLength(1));

    app.chats['!new'] = _chat('!new');
    await at(app.runner.retry, _now.add(const Duration(seconds: 5)));
    expect(app.log, isEmpty, reason: 'not over and over');
    await at(app.runner.retry, _now.add(const Duration(seconds: 20)));
    expect(app.log.first, 'send !new hi p1');
  });

  test('a reply nobody can take is kept for the user to see', () async {
    final disk = _Disk()
      ..press(_press(reply, room: '!gone', text: 'hi'))
      ..press(_press(reply, id: 'p2', room: '!sms', text: 'two'));
    final app = _App(disk);
    app.chats['!sms'] = _chat('!sms', network: ChatNetwork.sms);
    await at(app.runner.run);
    expect(app.log, ['kept !gone null hi', 'kept !sms !sms two']);
    expect(disk.kept, isEmpty);
  });

  test('mark as read offline is done later, for that message only', () async {
    final disk = _Disk()..press(_press(WeftNotificationActions.markRead));
    final app = _App(disk)..reached = false;
    await at(app.runner.run);
    expect(disk.kept, hasLength(1));

    app.reached = true;
    await at(app.runner.run, _now.add(const Duration(hours: 3)));
    expect(app.log, [r'read !a $e']);
    expect(disk.kept, isEmpty);
  });

  test('a button that never works is given up, a reply is not', () async {
    final disk = _Disk()..press(_press(WeftNotificationActions.markRead));
    final app = _App(disk)..reached = false;
    await at(app.runner.run, _now.add(const Duration(days: 2)));
    expect(disk.kept, isEmpty);
  });

  test('mute and the reminders count from the press', () async {
    const ago = Duration(minutes: 10);
    final disk = _Disk()
      ..press(_press(WeftNotificationActions.muteForAnHour, ago: ago))
      ..press(
        _press(WeftNotificationActions.remindInAnHour, id: 'p2', ago: ago),
      )
      ..press(
        _press(WeftNotificationActions.remindTonight, id: 'p3', ago: ago),
      );
    final app = _App(disk);
    await at(app.runner.run);
    expect(app.log, [
      'mute !a ${DateTime(2030, 1, 2, 12, 50)}',
      'remind !a ${DateTime(2030, 1, 2, 12, 50)}',
      'remind !a ${DateTime(2030, 1, 2, 19)}',
    ]);
  });

  test('after its hour a mute is over and a reminder is due', () async {
    const ago = Duration(hours: 5);
    final disk = _Disk()
      ..press(_press(WeftNotificationActions.muteForAnHour, ago: ago))
      ..press(
        _press(WeftNotificationActions.remindInAnHour, id: 'p2', ago: ago),
      );
    final app = _App(disk);
    await at(app.runner.run);
    expect(app.log, ['remind !a ${DateTime(2030, 1, 2, 12, 0, 5)}']);
  });

  test('every button of a message is one a push can do', () {
    final buttons = weftDarwinCategories()
        .firstWhere((c) => c.identifier == kMessageCategoryId)
        .actions
        .map((a) => a.identifier);
    expect(buttons, {
      reply,
      WeftNotificationActions.markRead,
      WeftNotificationActions.muteForAnHour,
      WeftNotificationActions.remindInAnHour,
      WeftNotificationActions.remindTonight,
    });
  });

  test('speaks to PushActions.swift, and keeps the text out of logs', () async {
    const channel = MethodChannel('com.bostrot.weft/push_actions');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method != 'pending'
          ? null
          : [
              {
                'id': 'p1',
                'action': reply,
                'roomId': '!a',
                'eventId': r'$e',
                'text': 'secret',
                'at': 5,
              },
              {'id': ''},
              'nonsense',
            ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const gateway = PushActionChannel();
    final pending = await gateway.pending(() {});
    expect(pending.single.text, 'secret');
    expect('${pending.single}', isNot(contains('secret')));
    await gateway.settled('p1', sent: false);
    expect(calls.last.arguments, {'id': 'p1', 'sent': false});
  });
}
