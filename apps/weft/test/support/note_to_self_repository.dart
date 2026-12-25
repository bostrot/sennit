import 'dart:async';

import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/note_to_self.dart';
import 'package:weft_domain/weft_domain.dart';

import 'seeded_repository.dart';

const noteRoom = '!note:example.org';

WeftMessage note(String id, String body, {DeliveryState? state}) => WeftMessage(
  eventId: id,
  roomId: noteRoom,
  senderId: '@robin:example.org',
  senderName: 'Robin',
  kind: MessageKind.text,
  body: body,
  timestamp: DateTime(2026, 12, 20, 9),
  network: ChatNetwork.matrix,
  isOwn: true,
  deliveryState: state ?? DeliveryState.delivered,
);

class NoteRepository extends SeededChatRepository implements NoteToSelfOpener {
  NoteRepository({super.messages = const [], this.self = true})
    : super(DemoChatRepository(), chatId: noteRoom);

  final bool self;
  final List<String> opened = [];
  Object? failure;
  Completer<void>? wait;

  @override
  Chat get chat => Chat(
    id: noteRoom,
    // What the device that made it called it.
    title: 'Notiz an mich',
    sources: const [ChatSource(roomId: noteRoom, network: ChatNetwork.matrix)],
    isNoteToSelf: self,
    avatarUrl: self ? kNoteToSelfPicture : null,
    lastMessage: messages.firstOrNull,
  );

  @override
  Future<String> openNoteToSelf({required String name}) async {
    opened.add(name);
    await wait?.future;
    if (failure case final failure?) throw failure;
    return noteRoom;
  }

  @override
  Future<List<String>> ownNames() async => ['Robin Sample', 'rsample'];
}
