import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/recording_repository.dart';

const _room = '!anna_wa_room:example.org';
const _systemLine = 'Your security code with Anna changed.';

WeftMessage _message(
  String id, {
  required int minute,
  required String body,
  bool networkNotice = false,
}) => WeftMessage(
  eventId: id,
  roomId: _room,
  network: ChatNetwork.whatsapp,
  senderId: '@whatsapp_anna:example.org',
  senderName: 'Anna',
  timestamp: DateTime.utc(2026, 11, 26, 16, minute),
  kind: MessageKind.text,
  isOwn: false,
  isNetworkNotice: networkNotice,
  body: body,
);

class _Source extends TimelineSource {
  _Source(this.loaded);

  @override
  final List<WeftMessage> loaded;

  @override
  String get roomId => _room;

  @override
  ChatNetwork get network => ChatNetwork.whatsapp;

  @override
  bool get hasMore => false;

  @override
  Future<int> loadMore({int count = 30}) async => 0;
}

class _Repository extends RecordingChatRepository {
  _Repository(this.source) : super(DemoChatRepository());

  final _Source source;

  @override
  Future<MergedTimeline> timelineFor(String chatId) async =>
      MergedTimeline(sources: [source]);
}

void main() {
  testWidgets('a network system line is a centred line, not a bubble', (
    tester,
  ) async {
    final repository = _Repository(
      _Source([
        _message(r'$words', minute: 21, body: 'see you at six'),
        _message(
          r'$system',
          minute: 20,
          body: _systemLine,
          networkNotice: true,
        ),
      ]),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [chatRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: const ChatView(chatId: 'merged:anna'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The words are kept, drawn as the network's own line.
    final line = find.text(_systemLine);
    expect(line, findsOneWidget);
    expect(tester.widget<Text>(line).textAlign, TextAlign.center);
    final centre = tester.getCenter(line).dx;
    final width = tester.getSize(find.byType(ChatView)).width;
    expect(centre, moreOrLessEquals(width / 2, epsilon: 2));

    // Anna's own message is still a bubble on her side of the screen.
    final words = find.textContaining('see you at six', findRichText: true);
    expect(words, findsWidgets);
    expect(tester.getCenter(words.first).dx, lessThan(width / 2));
  });
}
