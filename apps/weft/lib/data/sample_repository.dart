import 'package:weft_domain/weft_domain.dart';

import '../app/localisation.dart';
import '../services/todo/todo_item.dart';
import 'demo_repository.dart';

/// One line of an invented conversation; [who] is null for the user's own.
typedef _Line = ({ChatNetwork on, String? who, String text, int minutes});

/// The invented chats somebody can look around in before they have an account:
/// the demo's repository, in memory only, with conversations in the reader's
/// language. What is written stays in this object.
class SampleChatRepository extends DemoChatRepository {
  factory SampleChatRepository(AppL10n l10n, DateTime now) {
    final talks = _talks(l10n);
    return SampleChatRepository._(
      {
        for (final (i, talk) in talks.indexed)
          for (final network in {for (final line in talk.lines) line.on})
            _room(i, network): [
              for (final (n, line) in talk.lines.indexed)
                if (line.on == network) _message(i, n, line, now),
            ],
      },
      chats: [for (final (i, talk) in talks.indexed) _chat(i, talk, now)],
    );
  }

  SampleChatRepository._(this._history, {required super.chats})
    : super(uploadTick: Duration.zero);

  /// What was there from the start, by room.
  final Map<String, List<WeftMessage>> _history;

  /// The person who writes on two messengers.
  static const String mergedChatId = 'merged:sample0';

  static String _room(int chat, ChatNetwork network) =>
      '!sample${chat}_${network.id}:example.org';

  static String _chatId(int chat, _Talk talk) =>
      chat == 0 ? mergedChatId : _room(chat, talk.lines.last.on);

  static WeftMessage _message(int chat, int index, _Line line, DateTime now) =>
      WeftMessage(
        eventId: '\$sample${chat}_$index',
        roomId: _room(chat, line.on),
        network: line.on,
        senderId: '@${line.who ?? 'me'}:example.org',
        senderName: line.who ?? '',
        timestamp: now.subtract(Duration(minutes: line.minutes)),
        kind: MessageKind.text,
        body: line.text,
        isOwn: line.who == null,
      );

  static Chat _chat(int index, _Talk talk, DateTime now) {
    final last = talk.lines.length - 1;
    return Chat(
      id: _chatId(index, talk),
      title: talk.title,
      isGroup: talk.group,
      pinned: index == 0,
      unreadCount: talk.unread,
      // The messenger of the last message first, where an answer goes.
      sources: [
        for (final network in {for (final l in talk.lines.reversed) l.on})
          ChatSource(
            roomId: _room(index, network),
            network: network,
            unread: network == talk.lines.last.on ? talk.unread : 0,
          ),
      ],
      lastMessage: _message(index, last, talk.lines[last], now),
    );
  }

  /// The to-dos that go with the chats.
  static List<TodoItem> todos(AppL10n l10n, DateTime now) {
    final talks = _talks(l10n);
    final today = DateTime(now.year, now.month, now.day);
    TodoItem item(int index, int chat, String title, {DateTime? due}) =>
        TodoItem(
          id: 'sample$index',
          title: title,
          createdAt: now.subtract(Duration(minutes: index + 1)),
          due: due,
          chatId: _chatId(chat, talks[chat]),
          chatTitle: talks[chat].title,
        );
    // The next one that is still to come, for "on Friday" and "on Saturday".
    DateTime next(int weekday) => DateTime(
      today.year,
      today.month,
      today.day + (weekday - today.weekday - 1) % 7 + 1,
    );
    return [
      item(0, 0, l10n.sampleTodoChair, due: next(DateTime.saturday)),
      item(1, 3, l10n.sampleTodoTable, due: next(DateTime.friday)),
      item(2, 5, l10n.sampleTodoBook),
    ];
  }

  @override
  List<ChatNetwork> get availableNetworks => [
    ...{for (final chat in heldChats) ...chat.networks},
  ];

  @override
  List<WeftMessage> historyFor(ChatSource source, String title) => [
    ..._history[source.roomId] ?? const [],
    ...writtenIn(source.roomId),
  ];

  /// Everything said in [chat], newest first, whatever messenger it came on.
  List<WeftMessage> messagesOf(Chat chat) =>
      [for (final source in chat.sources) ...historyFor(source, chat.title)]
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) async {
    final chat = heldChats.where((c) => c.id == chatId).firstOrNull;
    if (chat == null) return;
    final sent = super.send(chatId, body, via: via);
    // Before the listeners hear of it, which is a microtask later.
    final message = heldChats.firstWhere((c) => c.id == chatId).lastMessage!;
    writtenIn(message.roomId).add(message);
    await sent;
  }

  static List<_Talk> _talks(AppL10n l10n) {
    const wa = ChatNetwork.whatsapp;
    const signal = ChatNetwork.signal;
    const telegram = ChatNetwork.telegram;
    const instagram = ChatNetwork.instagram;
    _Line line(ChatNetwork on, String? who, String text, int minutes) =>
        (on: on, who: who, text: text, minutes: minutes);
    return [
      (
        title: 'Mia',
        group: false,
        unread: 1,
        lines: [
          line(signal, 'Mia', l10n.sampleMiaMarket, 58),
          line(signal, null, l10n.sampleMiaLamp, 55),
          line(signal, 'Mia', l10n.sampleMiaBag, 52),
          line(signal, null, l10n.sampleMiaCoffee, 50),
          line(wa, 'Mia', l10n.sampleMiaSwitch, 24),
          line(wa, null, l10n.sampleMiaOneChat, 22),
          line(wa, 'Mia', l10n.sampleMiaChair, 19),
          line(wa, null, l10n.sampleMiaDoor, 15),
          line(wa, null, l10n.sampleMiaBridge, 14),
          line(wa, 'Mia', l10n.previewChatMeet, 4),
        ],
      ),
      (
        title: l10n.previewChatChoir,
        group: true,
        unread: 2,
        lines: [
          line(signal, 'Ines', l10n.sampleChoirSeven, 48),
          line(signal, 'Paul', l10n.sampleChoirCake, 33),
          line(signal, 'Ines', l10n.previewChatSheets, 26),
        ],
      ),
      (
        title: 'Jonas',
        group: false,
        unread: 0,
        lines: [
          line(telegram, null, l10n.sampleJonasShelf, 84),
          line(telegram, 'Jonas', l10n.previewChatFits, 71),
        ],
      ),
      (
        title: 'Noah',
        group: false,
        unread: 0,
        lines: [
          line(instagram, 'Noah', l10n.sampleNoahPlace, 97),
          line(instagram, 'Noah', l10n.previewChatDinner, 95),
        ],
      ),
      (
        title: 'Clara',
        group: false,
        unread: 0,
        lines: [
          line(wa, null, l10n.sampleClaraPhotos, 200),
          line(wa, 'Clara', l10n.previewChatPhotos, 180),
        ],
      ),
      (
        title: l10n.previewChatBooks,
        group: true,
        unread: 0,
        lines: [
          line(telegram, 'Lena', l10n.sampleBooksDone, 330),
          line(telegram, 'Emil', l10n.previewChatNextBook, 300),
        ],
      ),
    ];
  }
}

/// One invented conversation, oldest line first.
typedef _Talk = ({String title, bool group, int unread, List<_Line> lines});
