import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/thread_activity.dart';
import 'package:weft_domain/weft_domain.dart';

final DateTime _t0 = DateTime.utc(2026, 12, 10, 18);

WeftMessage _reply(String id, int minutes, {String root = r'$root'}) =>
    WeftMessage(
      eventId: id,
      roomId: '!room:x',
      network: ChatNetwork.matrix,
      senderId: '@anna:x',
      senderName: 'Anna',
      timestamp: _t0.add(Duration(minutes: minutes)),
      kind: MessageKind.text,
      isOwn: false,
      body: id,
      threadRootId: root,
    );

void main() {
  test('replies gather under their root, oldest first', () {
    final log = ThreadActivityLog()
      ..noteReply(_reply(r'$b', 2))
      ..noteReply(_reply(r'$a', 1))
      ..noteReply(_reply(r'$x', 3, root: r'$other'));

    final threads = log.threadsIn('!room:x');
    expect(threads.keys, unorderedEquals([r'$root', r'$other']));
    expect(threads[r'$root']!.map((m) => m.eventId), [r'$a', r'$b']);
    expect(log.newestReply('!room:x', r'$root')?.eventId, r'$b');
    expect(log.eventAt('!room:x', r'$a'), _t0.add(const Duration(minutes: 1)));
  });

  test('the same reply twice is one reply', () {
    final log = ThreadActivityLog();
    expect(log.noteReply(_reply(r'$a', 1)), isTrue);
    expect(log.noteReply(_reply(r'$a', 1)), isFalse);
    expect(log.threadsIn('!room:x')[r'$root'], hasLength(1));
  });

  test('a message with no thread is not a reply', () {
    final log = ThreadActivityLog();
    final plain = WeftMessage(
      eventId: r'$plain',
      roomId: '!room:x',
      network: ChatNetwork.matrix,
      senderId: '@anna:x',
      senderName: 'Anna',
      timestamp: _t0,
      kind: MessageKind.text,
      isOwn: false,
    );
    expect(log.noteReply(plain), isFalse);
    expect(log.threadsIn('!room:x'), isEmpty);
  });

  test('a deleted reply leaves its thread', () {
    final log = ThreadActivityLog()..noteReply(_reply(r'$a', 1));
    expect(log.forget('!room:x', r'$a'), isTrue);
    expect(log.hasThread('!room:x', r'$root'), isFalse);
    expect(log.forget('!room:x', r'$a'), isFalse);
  });

  test('only the newest room-level event is kept as the newest', () {
    final log = ThreadActivityLog();
    expect(
      log.noteMain('!room:x', eventId: r'$2', senderId: '@a:x', at: _t0),
      isTrue,
    );
    expect(
      log.noteMain(
        '!room:x',
        eventId: r'$1',
        senderId: '@a:x',
        at: _t0.subtract(const Duration(minutes: 1)),
      ),
      isFalse,
    );
    expect(log.newestMain('!room:x')?.eventId, r'$2');
    expect(log.eventAt('!room:x', r'$1'), isNotNull);
  });

  test('a thread keeps a bounded number of replies, dropping the oldest', () {
    final log = ThreadActivityLog();
    for (var i = 0; i <= ThreadActivityLog.repliesPerThread; i++) {
      log.noteReply(_reply('\$r$i', i));
    }
    final replies = log.threadsIn('!room:x')[r'$root']!;
    expect(replies, hasLength(ThreadActivityLog.repliesPerThread));
    expect(replies.first.eventId, r'$r1');
  });

  test('rooms that are gone are forgotten', () {
    final log = ThreadActivityLog()..noteReply(_reply(r'$a', 1));
    log.retainOnly({'!elsewhere:x'});
    expect(log.roomIds, isEmpty);
  });
}
