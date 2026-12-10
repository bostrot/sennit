import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

final DateTime _t0 = DateTime.utc(2026, 12, 10, 18);

DateTime _at(int minutes) => _t0.add(Duration(minutes: minutes));

WeftMessage _reply(String id, int minutes, {String room = '!forum:x'}) =>
    WeftMessage(
      eventId: id,
      roomId: room,
      network: ChatNetwork.telegram,
      senderId: '@telegram_1:x',
      senderName: 'Anna',
      timestamp: _at(minutes),
      kind: MessageKind.text,
      isOwn: false,
      body: 'reply $id',
    );

ThreadSummary _thread(
  String root, {
  int? latestAt,
  String room = '!forum:x',
  int unread = 1,
}) => ThreadSummary(
  rootEventId: root,
  roomId: room,
  replyCount: 3,
  unreadCount: unread,
  latestReply: latestAt == null
      ? null
      : _reply('$root-r', latestAt, room: room),
);

void main() {
  group('compareThreadActivity', () {
    test('newest activity first', () {
      final threads = [
        _thread(r'$old', latestAt: 1),
        _thread(r'$new', latestAt: 30),
        _thread(r'$mid', latestAt: 10),
      ]..sort(compareThreadActivity);
      expect(threads.map((t) => t.rootEventId), [r'$new', r'$mid', r'$old']);
    });

    test('a thread with no known reply goes last, not anywhere', () {
      final threads = [_thread(r'$none'), _thread(r'$some', latestAt: 1)]
        ..sort(compareThreadActivity);
      expect(threads.map((t) => t.rootEventId), [r'$some', r'$none']);
    });

    test('ties are broken the same way every time', () {
      final a = _thread(r'$a', latestAt: 5);
      final b = _thread(r'$b', latestAt: 5);
      expect(compareThreadActivity(a, b), lessThan(0));
      expect(compareThreadActivity(b, a), greaterThan(0));
    });
  });

  group('threadReadUpTo', () {
    test('the later of the room and the thread wins', () {
      expect(threadReadUpTo(room: _at(1), thread: _at(5)), _at(5));
      expect(threadReadUpTo(room: _at(9), thread: _at(5)), _at(9));
    });

    test('either alone is enough, and neither is null', () {
      expect(threadReadUpTo(room: _at(1)), _at(1));
      expect(threadReadUpTo(thread: _at(2)), _at(2));
      expect(threadReadUpTo(), isNull);
    });
  });

  group('UnreadThread', () {
    UnreadThread unread(String root, int latestAt, {String chat = 'c'}) =>
        UnreadThread(
          chatId: chat,
          chatTitle: 'Forum',
          summary: _thread(root, latestAt: latestAt, unread: 2),
        );

    test('sorted puts the newest activity on top', () {
      final sorted = UnreadThread.sorted([
        unread(r'$a', 1),
        unread(r'$c', 20, chat: 'other'),
        unread(r'$b', 10),
      ]);
      expect(sorted.map((t) => t.rootEventId), [r'$c', r'$b', r'$a']);
      expect(sorted.first.activityAt, _at(20));
    });

    test('reads through to its thread', () {
      final thread = unread(r'$a', 1);
      expect(thread.roomId, '!forum:x');
      expect(thread.unreadCount, 2);
      expect(thread.latestReply?.eventId, r'$a-r');
    });

    test('copyWith retitles and keeps the rest', () {
      final thread = unread(r'$a', 1);
      final renamed = thread.copyWith(chatTitle: 'Nickname');
      expect(renamed.chatTitle, 'Nickname');
      expect(renamed.summary, thread.summary);
      expect(renamed, isNot(thread));
      expect(renamed.copyWith(chatTitle: 'Forum'), thread);
      expect(renamed.copyWith(chatTitle: 'Forum').hashCode, thread.hashCode);
    });
  });
}
