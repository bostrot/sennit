import 'dart:async';

import 'package:weft/app/occasion_providers.dart' show ChatBirthdays;
import 'package:weft/data/demo_repository.dart';
import 'package:weft/services/occasions/occasions.dart' show YearlyDate;
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft/services/todo/todo_store.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;

import 'recording_repository.dart';

/// When the start tab's scenes play: the demo fixtures' own instant.
final DateTime nowClock = DemoChatRepository.fixtureNow;

/// An invented chat whose last message came [ago] before [nowClock].
Chat nowChat(
  String id,
  String title,
  String body, {
  Duration ago = const Duration(minutes: 20),
  ChatNetwork network = ChatNetwork.signal,
  String? event,
  String? sender,
  bool own = false,
  bool group = false,
  bool mention = false,
  int unread = 1,
  bool archived = false,
  bool muted = false,
  bool encrypted = false,
  bool pinned = false,
}) => Chat(
  id: '!$id:example.org',
  title: title,
  isGroup: group,
  unreadCount: unread,
  unreadMention: mention,
  archived: archived,
  muted: muted,
  pinned: pinned,
  sources: [ChatSource(roomId: '!$id:example.org', network: network)],
  lastMessage: WeftMessage(
    eventId: event ?? '\$$id',
    roomId: '!$id:example.org',
    network: network,
    senderId: '@$id:example.org',
    senderName: sender ?? title,
    timestamp: nowClock.subtract(ago),
    kind: MessageKind.text,
    isOwn: own,
    body: body,
    encrypted: encrypted,
  ),
);

/// Three people: Nora asks, Theo asks, Ida only says something.
List<Chat> nowScene() => [
  nowChat(
    'ida',
    'Ida Holm',
    'Thanks for the lift yesterday',
    ago: const Duration(hours: 3),
    network: ChatNetwork.whatsapp,
  ),
  nowChat('nora', 'Nora Lind', 'Can you send me the address of the clinic?'),
  nowChat(
    'theo',
    'Theo Falk',
    'Are you coming to the climbing hall on Friday?',
    ago: const Duration(minutes: 5),
    network: ChatNetwork.telegram,
  ),
];

/// Two people who have not answered, one with something to do for, one with a
/// birthday in three days and one pinned, both last heard from months ago.
List<Chat> nowForgottenScene() => [
  nowChat(
    'sofia',
    'Sofia Brandt',
    'Can you send me the invoice for the tent?',
    ago: const Duration(days: 3),
    network: ChatNetwork.telegram,
    own: true,
    unread: 0,
  ),
  nowChat(
    'james',
    'James Okoro',
    'Are you joining the trip in September?',
    ago: const Duration(days: 2),
    network: ChatNetwork.instagram,
    own: true,
    unread: 0,
  ),
  nowChat(
    'else',
    'Else Winter',
    'Lovely, thank you!',
    ago: const Duration(days: 1),
    network: ChatNetwork.whatsapp,
    own: true,
    unread: 0,
  ),
  nowChat(
    'mara',
    'Mara Reyes',
    'See you soon',
    ago: const Duration(days: 95),
    network: ChatNetwork.whatsapp,
    own: true,
    unread: 0,
  ),
  nowChat(
    'jonas',
    'Jonas Weber',
    'Good night',
    ago: const Duration(days: 60),
    unread: 0,
    pinned: true,
  ),
];

/// What is to be done for Else.
TodoItem nowPhotos({int? due = 2, bool done = false}) => TodoItem(
  id: 'photos',
  title: 'Send Else the photos from Saturday',
  createdAt: nowClock.subtract(const Duration(days: 1)),
  due: due == null
      ? null
      : DateTime(nowClock.year, nowClock.month, nowClock.day + due),
  done: done,
  chatId: '!else:example.org',
  sources: [
    TodoSource(
      roomId: '!else:example.org',
      eventId: r'$photos',
      at: nowClock.subtract(const Duration(days: 1)),
    ),
  ],
);

/// Puts the rest of [nowForgottenScene] into [settings]: the to-do, and
/// Mara's birthday in [birthday] days.
void fillNowForgotten(SettingsStore settings, {int birthday = 3}) {
  TodoStore.put(settings, nowPhotos());
  final day = DateTime(nowClock.year, nowClock.month, nowClock.day + birthday);
  settings.setString(
    '${ChatBirthdays.prefix}!mara:example.org',
    YearlyDate(day.month, day.day).encode(),
  );
}

/// The demo repository with a list of chats that a test can change.
class NowChatRepository extends RecordingChatRepository {
  NowChatRepository([List<Chat>? chats])
    : _chats = chats ?? nowScene(),
      super(DemoChatRepository());

  List<Chat> _chats;
  final _changes = StreamController<List<Chat>>.broadcast();

  List<Chat> get chats => _chats;
  set chats(List<Chat> value) => _changes.add(_chats = value);

  /// Each chat's last message and what [history] says came before it.
  final Map<String, List<WeftMessage>> history = {};

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    final chat = _chats.firstWhere((chat) => chat.id == chatId);
    return MergedTimeline(
      sources: [
        InMemoryTimelineSource(
          roomId: chat.id,
          network: chat.networks.first,
          pageSize: 100,
          history: [chat.lastMessage!, ...?history[chatId]],
        ),
      ],
    );
  }

  @override
  Chat? chatForRoom(String roomId) =>
      _chats.where((chat) => chat.id == roomId).firstOrNull;

  @override
  Stream<List<Chat>> watchChats() async* {
    yield _chats;
    yield* _changes.stream;
  }
}
