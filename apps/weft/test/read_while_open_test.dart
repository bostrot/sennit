import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/services/notifications/open_chats.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/seeded_repository.dart';

/// A message that lands in the conversation somebody is reading is read.
///
/// Only opening a chat used to mark it read. Two people writing back and forth
/// is the case that breaks: the other side never saw a tick for anything after
/// the first message, and the badge was back as soon as the user left. The
/// reverse matters as much, because a receipt is a statement to someone else:
/// nothing nobody looked at may send one.
void main() {
  late DemoChatRepository demo;
  late _SyncingRepository repository;
  late bool foreground;

  setUp(() {
    clearMessageDocumentCache();
    demo = DemoChatRepository(uploadTick: Duration.zero);
    foreground = true;
    repository = _SyncingRepository(
      demo,
      messages: [
        for (var i = 0; i < 60; i++)
          seededMessage(
            eventId: '\$m$i',
            body: 'message $i',
            isOwn: i.isOdd,
            minutesAgo: i,
          ),
      ],
    );
  });
  tearDown(() => demo.dispose());

  Future<void> pump(
    WidgetTester tester, {
    bool preview = false,
    bool inView = true,
    Size size = const Size(390, 844),
    WeftSurface surface = WeftSurface.touch,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          openChatsProvider.overrideWithValue(
            OpenChats(isForeground: () => foreground),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(surface: surface),
          home: TickerMode(
            enabled: inView,
            child: ChatView(chatId: repository.chatId, preview: preview),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  var arrivals = 0;
  Future<void> arrive(WidgetTester tester, {bool isOwn = false}) async {
    final n = ++arrivals;
    repository
      ..arrive(
        seededMessage(
          eventId: '\$new$n',
          body: 'new $n',
          isOwn: isOwn,
          timestamp: DateTime(2026, 8, 18, 15, n),
        ),
      )
      ..sync();
    await tester.pumpAndSettle();
  }

  int reads() => repository.calls.where((c) => c.method == 'markRead').length;

  for (final (name, size, surface) in [
    ('a phone', const Size(390, 844), WeftSurface.touch),
    ('a desktop', const Size(1280, 800), WeftSurface.mac),
  ]) {
    testWidgets('on $name, an arrival in the open chat is read', (
      tester,
    ) async {
      await pump(tester, size: size, surface: surface);
      expect(reads(), 1);

      await arrive(tester);
      expect(reads(), 2);
      await arrive(tester);
      expect(reads(), 3);

      // A sync that brings nothing new says nothing.
      repository.sync();
      await tester.pumpAndSettle();
      expect(reads(), 3);
    });
  }

  testWidgets('my own message from another device sends no receipt', (
    tester,
  ) async {
    await pump(tester);
    await arrive(tester, isOwn: true);
    expect(reads(), 1);
  });

  testWidgets('in the background it waits until the app is back', (
    tester,
  ) async {
    await pump(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    foreground = false;
    await arrive(tester);
    expect(reads(), 1);

    foreground = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(reads(), 2);
  });

  testWidgets('coming back to nothing new sends no receipt', (tester) async {
    await pump(tester);
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(reads(), 1);
  });

  testWidgets('scrolled up, it waits until the reader is back down', (
    tester,
  ) async {
    await pump(tester);
    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pumpAndSettle();
    await arrive(tester);
    expect(reads(), 1);

    await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
    await tester.pumpAndSettle();
    expect(reads(), 2);
  });

  testWidgets('behind another tab or the lock it waits to be shown', (
    tester,
  ) async {
    await pump(tester);
    await pump(tester, inView: false);
    await arrive(tester);
    expect(reads(), 1);

    await pump(tester);
    expect(reads(), 2);
  });

  testWidgets('under another page it waits until that is closed', (
    tester,
  ) async {
    await pump(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    await arrive(tester);
    expect(reads(), 1);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(reads(), 2);
  });

  testWidgets('a preview reads nothing', (tester) async {
    await pump(tester, preview: true);
    await arrive(tester);
    expect(reads(), 0);
  });

  testWidgets('a chat marked unread from a message stays unread', (
    tester,
  ) async {
    await pump(tester);
    await tester.longPress(
      find.text('message 2', findRichText: true).first,
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    final action = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text('Mark unread from here'),
    );
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();

    await arrive(tester);
    expect(reads(), 1);
  });
}

/// [GrowingChatRepository] whose chat list emits again on [sync], which is
/// what makes an open conversation re-read its timeline.
class _SyncingRepository extends GrowingChatRepository {
  _SyncingRepository(super.inner, {required super.messages});

  final _syncs = StreamController<List<Chat>>.broadcast();

  void sync() => _syncs.add([chat]);

  @override
  Stream<List<Chat>> watchChats() async* {
    yield [chat];
    yield* _syncs.stream;
  }
}
