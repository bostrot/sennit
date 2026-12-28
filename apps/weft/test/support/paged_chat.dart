import 'dart:async';

import 'package:weft/data/demo_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'recording_repository.dart';

/// One chat over [sources], whose pages the test decides.
class PagedChat extends RecordingChatRepository {
  PagedChat(this.sources, {this.group = false}) : super(DemoChatRepository());

  final List<TimelineSource> sources;
  final bool group;
  late final MergedTimeline timeline = MergedTimeline(sources: sources);

  static const String id = '!paged:example.org';

  late final Chat chat = Chat(
    id: id,
    title: 'Sam Rivers',
    isGroup: group,
    sources: [
      for (final s in sources) ChatSource(roomId: s.roomId, network: s.network),
    ],
    lastMessage: sources.expand((s) => s.loaded).firstOrNull,
  );

  @override
  Stream<List<Chat>> watchChats() async* {
    yield [chat];
  }

  @override
  Chat? chatForRoom(String roomId) =>
      roomId == id || chat.roomIds.contains(roomId) ? chat : null;

  @override
  Future<MergedTimeline> timelineFor(String chatId) async => timeline;
}

/// A room whose [pages] come in turn, the first being there already.
class PagedSource extends TimelineSource {
  PagedSource(this.network, this.pages, {this.delay = Duration.zero}) {
    if (pages.isNotEmpty) _loaded.addAll(pages.removeAt(0));
  }

  @override
  final ChatNetwork network;

  @override
  String get roomId => '!${network.id}:example.org';

  final List<List<WeftMessage>> pages;
  final Duration delay;

  /// Thrown instead of answering, while set.
  Object? error;

  int requests = 0;
  List<WeftMessage> _loaded = [];

  @override
  List<WeftMessage> get loaded => _loaded;

  @override
  bool get hasMore => pages.isNotEmpty;

  @override
  Future<int> loadMore({int count = 30}) async {
    requests++;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (error case final error?) throw error;
    final page = pages.removeAt(0);
    _loaded = [..._loaded, ...page];
    return page.length;
  }
}

/// Invented message [i] of [network], [i] hours before the fixtures' now.
WeftMessage pagedMessage(
  ChatNetwork network,
  int i, {
  MessageKind kind = MessageKind.text,
  bool joined = false,
  String? threadRootId,
}) => WeftMessage(
  eventId: '\$${network.id}_$i',
  roomId: '!${network.id}:example.org',
  network: network,
  senderId: '@sam:example.org',
  senderName: 'Sam Rivers',
  timestamp: DemoChatRepository.fixtureNow.subtract(
    Duration(hours: i, minutes: network.index),
  ),
  kind: kind,
  isOwn: i % 4 == 1,
  body: '${network.label} $i',
  threadRootId: threadRootId,
  membershipChange: joined
      ? const MembershipChange(
          kind: MembershipChangeKind.joined,
          targetId: '@sam:example.org',
          targetName: 'Sam Rivers',
        )
      : null,
);
