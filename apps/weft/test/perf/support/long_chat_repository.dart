import 'dart:typed_data';

import 'package:weft/data/chat_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import '../../support/attachment_fixtures.dart';
import '../../support/load_repository.dart';

/// A merged conversation of [messageCount] messages with everything a bubble
/// can carry, for counting what scrolling through it costs.
///
/// [LoadChatRepository]'s busy group is text and reactions in one room. This
/// adds the rest of what a real chat mixes in: photos, link previews a bridge
/// attached, replies, formatted bodies, dates the agenda detector reacts to —
/// and two rooms on two networks merged into one chat, so each bubble also
/// draws its network chip. Pages come from [InMemoryTimelineSource], whose
/// [historyReads] count is how many times anything asked a room for
/// history: the stand-in for a database read.
class LongChatRepository extends LoadChatRepository {
  LongChatRepository({this.messageCount = 2000, super.chatCount = 20})
    : super(groupMessages: 60);

  final int messageCount;

  static const String chatId = '!perf_merged:example.org';
  static const String _whatsapp = '!perf_wa:example.org';
  static const String _signal = '!perf_sig:example.org';
  static const String _me = '@me:example.org';
  static final DateTime _now = DateTime(2026, 12, 1, 12);

  /// Photo byte fetches, by event id: a photo fetched twice is decoded twice.
  final Map<String, int> byteFetches = {};

  int get photosFetched => byteFetches.length;
  int get byteFetchCount => byteFetches.values.fold(0, (a, b) => a + b);

  late final InMemoryTimelineSource _whatsappSource = _source(
    _whatsapp,
    ChatNetwork.whatsapp,
    even: true,
  );
  late final InMemoryTimelineSource _signalSource = _source(
    _signal,
    ChatNetwork.signal,
    even: false,
  );

  /// History pages asked of either room.
  int get historyReads =>
      _whatsappSource.loadCallCount + _signalSource.loadCallCount;

  /// Messages loaded across both rooms.
  int get loaded => _whatsappSource.loaded.length + _signalSource.loaded.length;

  late final Chat chat = Chat(
    id: chatId,
    title: 'Long merged chat',
    sources: const [
      ChatSource(roomId: _whatsapp, network: ChatNetwork.whatsapp),
      ChatSource(roomId: _signal, network: ChatNetwork.signal),
    ],
    isGroup: true,
    participantCount: 12,
    lastMessage: _message(0),
  );

  @override
  Stream<List<Chat>> watchChats() =>
      super.watchChats().map((chats) => [chat, ...chats]);

  @override
  Chat? chatForRoom(String roomId) =>
      chat.roomIds.contains(roomId) ? chat : super.chatForRoom(roomId);

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    if (chatId != LongChatRepository.chatId) return super.timelineFor(chatId);
    // All of it loaded before the chat opens — the state of someone who has
    // scrolled a long way back — so whatever a frame does per loaded message
    // is done two thousand times.
    for (final source in [_whatsappSource, _signalSource]) {
      if (source.loaded.isEmpty) await source.loadMore(count: messageCount);
    }
    return MergedTimeline(sources: [_whatsappSource, _signalSource]);
  }

  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) async {
    byteFetches[eventId] = (byteFetches[eventId] ?? 0) + 1;
    return kPhoto;
  }

  @override
  Future<AttachmentLocation?> attachmentLocation(
    String roomId,
    String eventId,
  ) async => null;

  InMemoryTimelineSource _source(
    String roomId,
    ChatNetwork network, {
    required bool even,
  }) => InMemoryTimelineSource(
    roomId: roomId,
    network: network,
    pageSize: messageCount,
    history: [for (var i = even ? 0 : 1; i < messageCount; i += 2) _message(i)],
  );

  static const List<String> _lines = [
    'Morning! Did you get a chance to look at it?',
    'Yes, reviewing now.',
    'Perfect, thanks 🙏',
    'Let me check and get back to you. There are a couple of things in the '
        'second half I am not sure about yet, mostly around the timeline and '
        'who is picking up the follow-ups after Thursday.',
    'Are we still meeting Thursday at 14:00?',
    'ok',
    'Zahnarzt am Dienstag um 14:30, kannst du die Kinder abholen?',
    'Sounds good, ship it',
    'cena el viernes a las 9 😊',
    'haha yes',
  ];

  /// Message [i], newest first; even ones in WhatsApp, odd ones in Signal.
  WeftMessage _message(int i) {
    final whatsapp = i.isEven;
    final roomId = whatsapp ? _whatsapp : _signal;
    final network = whatsapp ? ChatNetwork.whatsapp : ChatNetwork.signal;
    final member = (i ~/ 3) % 12;
    final own = member == 0;
    final photo = i % 10 == 3;
    final link = i % 10 == 6;
    final formatted = i % 10 == 9;
    return WeftMessage(
      eventId: '\$m_$i',
      roomId: roomId,
      network: network,
      senderId: own ? _me : '@member_$member:example.org',
      senderName: own ? 'You' : 'Member $member',
      timestamp: _now.subtract(Duration(minutes: i * 3)),
      kind: photo ? MessageKind.image : MessageKind.text,
      isOwn: own,
      body: photo
          ? 'IMG_$i.png'
          : link
          ? 'flights are up https://travel.example/deals/$i'
          : formatted
          ? 'the **plan** is in `docs/plan-$i.md`, see _section 2_'
          : _lines[i % _lines.length],
      formattedBody: formatted
          ? 'the <strong>plan</strong> is in <code>docs/plan-$i.md</code>, '
                'see <em>section 2</em>'
          : null,
      attachmentUrl: photo ? 'mxc://example.org/photo_$i' : null,
      attachmentName: photo ? 'IMG_$i.png' : null,
      mediaWidth: photo ? 400 : null,
      mediaHeight: photo ? 225 : null,
      mediaMimeType: photo ? 'image/png' : null,
      bridgedLinkPreviews: link
          ? [
              {
                'matched_url': 'https://travel.example/deals/$i',
                'og:title': 'Lisbon from €89 return',
                'og:description': 'Spring fares, direct flights only.',
                'og:site_name': 'Travel Example',
              },
            ]
          : null,
      replyToEventId: i % 9 == 4 && i + 6 < messageCount
          ? '\$m_${i + 6}'
          : null,
      reactions: i % 6 == 2
          ? [
              ReactionTally(
                key: '👍',
                senderIds: const ['@member_3:example.org', _me],
                firstReactedAt: _now,
                byLocalUser: true,
                localEventId: '\$r_$i',
              ),
              ReactionTally(
                key: '😂',
                senderIds: const ['@member_5:example.org'],
                firstReactedAt: _now,
              ),
            ]
          : const [],
      deliveryState: own ? DeliveryState.delivered : null,
    );
  }
}
