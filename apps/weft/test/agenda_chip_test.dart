import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/agenda_chip.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/services/agenda/agenda_service.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/golden_harness.dart';
import 'support/recording_repository.dart';

const _room = '!anna_wa_room:example.org';

WeftMessage _message(String id, String body, {int minutesAgo = 0}) =>
    WeftMessage(
      eventId: id,
      roomId: _room,
      network: ChatNetwork.whatsapp,
      senderId: '@anna:example.org',
      senderName: 'Anna',
      timestamp: DateTime.now().subtract(Duration(minutes: minutesAgo)),
      kind: MessageKind.text,
      isOwn: false,
      body: body,
    );

class _Source extends TimelineSource {
  _Source(this.loaded);

  @override
  List<WeftMessage> loaded;

  @override
  String get roomId => _room;

  @override
  ChatNetwork get network => ChatNetwork.whatsapp;

  @override
  bool get hasMore => false;

  @override
  Future<int> loadMore({int count = 30}) async => 0;
}

/// One room whose messages the test writes, with a heartbeat the test beats
/// to deliver a new one.
class _Repository extends RecordingChatRepository {
  _Repository(this.source) : super(DemoChatRepository());

  final _Source source;
  final _beats = StreamController<List<Chat>>.broadcast();

  @override
  Stream<List<Chat>> watchChats() async* {
    yield await inner.watchChats().first;
    yield* _beats.stream;
  }

  @override
  Future<MergedTimeline> timelineFor(String chatId) async =>
      MergedTimeline(sources: [source]);

  Future<void> beat() async =>
      _beats.add(List.of(await inner.watchChats().first));

  Future<void> dispose() => _beats.close();
}

/// The "add to calendar" chip under a message that names a time.
///
/// Nothing in the suite drew one, so when the chip stopped appearing for the
/// way people actually write a time — "tomorrow at 3", "Morgen um 10" —
/// every test still passed.
void main() {
  Future<_Repository> open(
    WidgetTester tester,
    List<WeftMessage> messages, {
    WeftDesign design = WeftDesign.current,
    WeftStores? stores,
  }) async {
    final repository = _Repository(_Source(messages));
    addTearDown(repository.dispose);
    await pumpWeft(
      tester,
      const ChatView(chatId: 'merged:anna'),
      repository: repository,
      // With stores, so the detector's setting exists and is on, as it is by
      // default in the app.
      stores: stores ?? WeftStores.inMemory(),
      size: const Size(412, 915),
      design: design,
    );
    await tester.pumpAndSettle();
    return repository;
  }

  Finder chip() => find.descendant(
    of: find.byType(AgendaChip),
    matching: find.byType(ActionChip),
  );

  testWidgets('a message with an event shows the chip', (tester) async {
    await open(tester, [_message(r'$event', 'Let us meet tomorrow at 3pm')]);
    expect(chip(), findsOneWidget);
    expect(find.byIcon(Icons.event_rounded), findsOneWidget);
  });

  testWidgets('a bare hour beside a day shows the chip', (tester) async {
    await open(tester, [
      _message(r'$de', 'Morgen um 10?'),
      _message(r'$en', 'friday at 7', minutesAgo: 1),
    ]);
    expect(chip(), findsNWidgets(2));
  });

  testWidgets('as a card, "not now" leaves the chip, for good', (tester) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    final messages = [_message(r'$event', 'Let us meet tomorrow at 3pm')];
    await open(tester, messages, design: WeftDesign.bold, stores: stores);
    expect(chip(), findsNothing);
    expect(find.text('Found in this chat'), findsOneWidget);

    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(chip(), findsOneWidget);
    expect(find.text('Found in this chat'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await open(tester, messages, design: WeftDesign.bold, stores: stores);
    expect(chip(), findsOneWidget);
  });

  testWidgets('one card for a day several messages name', (tester) async {
    await open(tester, [
      _message(r'$new', 'tomorrow at 4pm then?'),
      _message(r'$old', 'Let us meet tomorrow at 3pm', minutesAgo: 5),
    ], design: WeftDesign.bold);
    expect(find.text('Found in this chat'), findsOneWidget);
    expect(chip(), findsOneWidget);
  });

  testWidgets('a message without one shows none', (tester) async {
    await open(tester, [_message(r'$plain', 'sounds good, thanks!')]);
    expect(find.byType(AgendaChip), findsOneWidget);
    expect(chip(), findsNothing);
  });

  testWidgets('a message arriving in an open chat gets its chip', (
    tester,
  ) async {
    final repository = await open(tester, [
      _message(r'$old', 'sounds good, thanks!', minutesAgo: 1),
    ]);
    expect(chip(), findsNothing);

    repository.source.loaded = [
      _message(r'$new', 'Zahnarzt morgen um 9 Uhr'),
      ...repository.source.loaded,
    ];
    await repository.beat();
    await tester.pumpAndSettle();
    expect(chip(), findsOneWidget);
  });

  test('a second asker during a detection gets the same answer', () async {
    final container = ProviderContainer(
      overrides: [storesProvider.overrideWithValue(WeftStores.inMemory())],
    );
    addTearDown(container.dispose);
    final service = container.read(agendaServiceProvider);
    final message = _message(r'$twice', 'dinner friday at 8pm');

    final first = service.detect(message);
    final second = service.detect(message);
    expect(await first, isNotNull);
    expect(await second, isNotNull);
  });
}
