import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/services/call/pushed_call.dart';
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft_call/weft_call.dart';

import 'support/call_fixtures.dart';

/// A call invite pushed while Sennit is in the background has to ring.
///
/// On Android the push arrives in FCM's own isolate, which forwards it to the
/// app's isolate ([forwardPush] → [servePushes]); the app's isolate handles
/// it and rings for the call it names ([handlePushAndRing]). This walks that
/// path end to end against a real `CallService`, with the room read and the
/// notification pipeline stood in for.
void main() {
  late CallHarness harness;
  late StreamController<List<sdk.BasicEventWithSender>> pushed;
  late Map<String, sdk.BasicEventWithSender> room;
  late Map<sdk.BasicEventWithSender, CallSignal> signals;
  var port = 0;

  setUp(() {
    harness = CallHarness();
    pushed = StreamController<List<sdk.BasicEventWithSender>>.broadcast();
    room = {};
    signals = {};
    // What `callServiceProvider` does with the pushed events: read each one
    // into the signal it carries and hand it to the service.
    pushed.stream.listen((batch) {
      for (final event in batch) {
        final signal = signals[event];
        if (signal != null) harness.signal(signal);
      }
    });
  });

  tearDown(() async {
    await pushed.close();
    await harness.dispose();
  });

  /// Puts [signal] in the room under [eventId] as an event of [type].
  void inRoom(String eventId, String type, {CallSignal? signal}) {
    final event = sdk.BasicEventWithSender(
      type: type,
      content: const {},
      senderId: annaPeer.matrixUserId,
    );
    room[eventId] = event;
    if (signal != null) signals[event] = signal;
  }

  Map<String, Object?> push(String eventId) => {
    'event_id': eventId,
    'room_id': harness.invite().roomId,
    'unread': '1',
  };

  /// Serves pushes the way the app does while in the background, under a
  /// name of its own per test.
  String serve({
    Future<void> Function(Map<String, Object?> data)? handle,
    Duration? delay,
  }) {
    final name = 'weft.push.ring-test.${port++}';
    final receive = servePushes(
      (data) => handlePushAndRing(
        data,
        handle:
            handle ??
            (_) async {
              if (delay != null) await Future<void>.delayed(delay);
            },
        load: (roomId, eventId) async => room[eventId],
        ring: pushed.add,
      ),
      name: name,
    );
    addTearDown(receive.close);
    return name;
  }

  test('an invite pushed in the background rings', () async {
    inRoom(r'$invite', 'm.call.invite', signal: harness.invite());
    final name = serve();

    expect(await forwardPush(push(r'$invite'), name: name), isTrue);
    await pumpEventQueue();

    expect(harness.session?.state, CallState.ringing);
    expect(harness.session?.direction, CallDirection.incoming);
  });

  test('it rings even when handling the push fails', () async {
    // The catch-up sync timing out with the app's network cut.
    inRoom(r'$invite', 'm.call.invite', signal: harness.invite());
    final name = serve(
      handle: (_) async => throw TimeoutException('catch-up sync'),
    );

    await forwardPush(push(r'$invite'), name: name);
    await pumpEventQueue();

    expect(harness.session?.state, CallState.ringing);
  });

  test('the same invite from the push and the sync is one call', () async {
    final invite = harness.invite();
    inRoom(r'$invite', 'm.call.invite', signal: invite);
    harness.signal(invite);
    await pumpEventQueue();
    final name = serve();

    await forwardPush(push(r'$invite'), name: name);
    await pumpEventQueue();

    expect(harness.session?.state, CallState.ringing);
    expect(harness.session?.callId, invite.callId);
    expect(harness.sink.sent, isEmpty);
  });

  test('a message push rings nothing', () async {
    inRoom(r'$message', 'm.room.message');
    final name = serve();

    await forwardPush(push(r'$message'), name: name);
    await pumpEventQueue();

    expect(harness.session, isNull);
  });

  test('a clearing push reads nothing', () async {
    var reads = 0;
    final event = await pushedCallEvent(
      {'room_id': '!r:example.org', 'unread': '0'},
      load: (_, _) async {
        reads++;
        return null;
      },
    );
    expect(event, isNull);
    expect(reads, 0);
  });

  group('forwarding holds the wake-up', () {
    test('until the app has handled the push', () async {
      inRoom(r'$invite', 'm.call.invite', signal: harness.invite());
      final name = serve(delay: const Duration(milliseconds: 300));

      final watch = Stopwatch()..start();
      await forwardPush(push(r'$invite'), name: name);

      // FCM's handler returning is what lets Android freeze the process.
      expect(
        watch.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 300)),
      );
      expect(harness.session?.state, CallState.ringing);
    });

    test('but no longer than it may', () async {
      final name = serve(delay: const Duration(seconds: 5));

      final watch = Stopwatch()..start();
      final taken = await forwardPush(
        push(r'$slow'),
        name: name,
        holdFor: const Duration(milliseconds: 200),
      );

      expect(taken, isTrue);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });
}
