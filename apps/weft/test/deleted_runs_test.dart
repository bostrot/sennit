import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/deleted_runs.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/recording_repository.dart';

const _room = '!anna_wa_room:example.org';

WeftMessage _message(
  String id, {
  required int minute,
  bool redacted = false,
  String body = 'hello',
  int day = 26,
}) => WeftMessage(
  eventId: id,
  roomId: _room,
  network: ChatNetwork.whatsapp,
  senderId: '@whatsapp_anna:example.org',
  senderName: 'Anna',
  timestamp: DateTime(2026, 11, day, 16, minute),
  kind: MessageKind.text,
  isOwn: false,
  redacted: redacted,
  body: redacted ? '' : body,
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
  group('deletedRunLayout', () {
    test('folds deleted messages in a row, drawn by the newest', () {
      final layout = deletedRunLayout([
        _message(r'$new', minute: 30),
        _message(r'$d3', minute: 29, redacted: true),
        _message(r'$d2', minute: 28, redacted: true),
        _message(r'$d1', minute: 27, redacted: true),
        _message(r'$old', minute: 26),
      ]);
      expect(layout.runs.keys, [1]);
      expect(layout.runs[1]!.count, 3);
      expect(layout.runs[1]!.oldestIndex, 3);
      expect(layout.hidden, {2, 3});
    });

    test('leaves a single deleted message as it is', () {
      final layout = deletedRunLayout([
        _message(r'$a', minute: 30),
        _message(r'$d', minute: 29, redacted: true),
        _message(r'$b', minute: 28),
        _message(r'$e', minute: 27, redacted: true),
      ]);
      expect(layout.runs, isEmpty);
      expect(layout.hidden, isEmpty);
    });

    test('a day boundary splits a run', () {
      final layout = deletedRunLayout([
        _message(r'$d4', minute: 2, day: 27, redacted: true),
        _message(r'$d3', minute: 1, day: 27, redacted: true),
        _message(r'$d2', minute: 59, day: 26, redacted: true),
        _message(r'$d1', minute: 58, day: 26, redacted: true),
      ]);
      expect(layout.runs.keys, [0, 2]);
      expect(layout.runs[0]!.count, 2);
      expect(layout.runs[2]!.count, 2);
      expect(layout.hidden, {1, 3});
    });

    test('a message the caller keeps apart breaks the run', () {
      final layout = deletedRunLayout([
        _message(r'$d3', minute: 29, redacted: true),
        _message(r'$root', minute: 28, redacted: true),
        _message(r'$d1', minute: 27, redacted: true),
      ], standsAlone: (m) => m.eventId == r'$root');
      expect(layout.runs, isEmpty);
    });
  });

  testWidgets('deleted messages in a row read as one line', (tester) async {
    final repository = _Repository(
      _Source([
        _message(r'$words', minute: 30, body: 'see you at six'),
        _message(r'$d4', minute: 29, redacted: true),
        _message(r'$d3', minute: 28, redacted: true),
        _message(r'$d2', minute: 27, redacted: true),
        _message(r'$d1', minute: 26, redacted: true),
        _message(r'$between', minute: 25, body: 'still here'),
        _message(r'$single', minute: 24, redacted: true),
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

    final line = find.text('4 messages deleted');
    expect(line, findsOneWidget);
    expect(tester.widget<Text>(line).textAlign, TextAlign.center);
    // The lone one keeps its own placeholder.
    expect(find.text('Message deleted'), findsOneWidget);
    expect(
      find.textContaining('see you at six', findRichText: true),
      findsWidgets,
    );
  });
}
