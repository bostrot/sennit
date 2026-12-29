import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/read_points.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/message_bubble.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/services/notifications/open_chats.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/seeded_repository.dart';

/// Opening a chat shows where the unread messages begin.
///
/// Opening is also what marks it read, and the inbox does that before the chat
/// is even built, so the place has to be taken first.
void main() {
  late DemoChatRepository demo;
  late _ReadingRepository repository;

  setUp(() {
    clearMessageDocumentCache();
    demo = DemoChatRepository(uploadTick: Duration.zero);
    repository = _ReadingRepository(
      demo,
      messages: [
        for (var i = 0; i < 8; i++)
          seededMessage(eventId: '\$m$i', body: 'message $i', minutesAgo: i),
      ],
    )..readTo = r'$m3';
  });
  tearDown(() => demo.dispose());

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    Size size = const Size(390, 844),
    WeftSurface surface = WeftSurface.touch,
    Brightness brightness = Brightness.light,
    double textScale = 1,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          openChatsProvider.overrideWithValue(
            OpenChats(isForeground: () => true),
          ),
        ],
        child: MaterialApp(
          locale: locale,
          supportedLocales: AppL10n.supportedLocales,
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(surface: surface, brightness: brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final line = find.byType(NewMessagesDivider);

  /// The line is between [above] and [below], and there is only one.
  void expectLineBetween(WidgetTester tester, String above, String below) {
    double y(String body) => tester
        .getCenter(
          find.descendant(
            of: find.byType(ChatView),
            matching: find.text(body, findRichText: true),
          ),
        )
        .dy;
    expect(line, findsOneWidget);
    final at = tester.getCenter(line).dy;
    expect(at, greaterThan(y(above)));
    expect(at, lessThan(y(below)));
  }

  testWidgets('it goes above the first unread message', (tester) async {
    await pump(tester, ChatView(chatId: repository.chatId));
    expectLineBetween(tester, 'message 3', 'message 2');
    expect(find.text('New messages'), findsOneWidget);
    // Opening read the chat, and the line is still there.
    expect(repository.readTo, r'$m0');
  });

  testWidgets('a chat with nothing unread has none, nor does an arrival', (
    tester,
  ) async {
    repository.readTo = r'$m0';
    await pump(tester, ChatView(chatId: repository.chatId));
    expect(line, findsNothing);
    repository.arriveAndSync('fresh');
    await tester.pumpAndSettle();
    expect(find.text('fresh', findRichText: true), findsOneWidget);
    expect(line, findsNothing);
  });

  testWidgets('it stays put when a message arrives, and is gone next time', (
    tester,
  ) async {
    await pump(tester, ChatView(chatId: repository.chatId));
    repository.arriveAndSync('fresh');
    await tester.pumpAndSettle();
    expectLineBetween(tester, 'message 3', 'message 2');

    await pump(tester, const SizedBox());
    await pump(tester, ChatView(chatId: repository.chatId));
    expect(line, findsNothing);
  });

  for (final (name, size, surface) in [
    ('a phone', const Size(390, 844), WeftSurface.touch),
    ('two panes', const Size(1280, 800), WeftSurface.mac),
  ]) {
    testWidgets('opened from the inbox on $name, which reads it first', (
      tester,
    ) async {
      await pump(tester, const InboxShell(), size: size, surface: surface);
      await tester.tap(find.text('Test Chat').first);
      await tester.pumpAndSettle();
      expectLineBetween(tester, 'message 3', 'message 2');
      expect(repository.readTo, r'$m0');
    });
  }

  testWidgets('clicking the open chat again leaves nothing behind', (
    tester,
  ) async {
    await pump(
      tester,
      const InboxShell(),
      size: const Size(1280, 800),
      surface: WeftSurface.mac,
    );
    await tester.tap(find.text('Test Chat').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test Chat').first);
    await tester.pumpAndSettle();
    expectLineBetween(tester, 'message 3', 'message 2');

    final container = ProviderScope.containerOf(
      tester.element(find.byType(InboxShell)),
    );
    await pump(tester, const SizedBox());
    // Read further on another device since: that is what counts now.
    repository.readTo = r'$m1';
    expect(
      container
          .read(openingReadPointsProvider)
          .take(repository, repository.chatId)
          .single
          .eventId,
      r'$m1',
    );
  });

  testWidgets('it is a heading to a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, ChatView(chatId: repository.chatId));
    expect(
      tester.getSemantics(line),
      matchesSemantics(label: 'New messages', isHeader: true),
    );
    handle.dispose();
  });

  for (final locale in AppL10n.supportedLocales) {
    for (final brightness in Brightness.values) {
      testWidgets('it fits a narrow phone at 2x text in $locale, '
          '${brightness.name}', (tester) async {
        await pump(
          tester,
          const Scaffold(body: NewMessagesDivider()),
          size: const Size(320, 640),
          brightness: brightness,
          textScale: 2,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        final text = tester.getRect(
          find.descendant(of: line, matching: find.byType(Text)),
        );
        expect(text.left, greaterThan(0));
        expect(text.right, lessThan(320));
        // A rule on each side, as long as the other.
        final rules = find.descendant(of: line, matching: find.byType(Divider));
        final left = tester.getRect(rules.first);
        final right = tester.getRect(rules.last);
        expect(left.width, greaterThan(16));
        expect(left.width, moreOrLessEquals(right.width, epsilon: 0.1));
        expect(left.left, moreOrLessEquals(320 - right.right, epsilon: 0.1));
      });
    }
  }
}

/// A chat that is read up to [readTo], which marking it read moves at once,
/// and whose messages can keep coming.
class _ReadingRepository extends GrowingChatRepository
    implements ReadPointReader {
  _ReadingRepository(super.inner, {required super.messages});

  String readTo = '';

  var _arrivals = 0;
  final _syncs = StreamController<List<Chat>>.broadcast();

  void arriveAndSync(String body) {
    arrive(
      seededMessage(
        eventId: '\$new${++_arrivals}',
        body: body,
        timestamp: DateTime(2026, 8, 18, 15, _arrivals),
      ),
    );
    _syncs.add([chat]);
  }

  @override
  Stream<List<Chat>> watchChats() async* {
    yield [chat];
    yield* _syncs.stream;
  }

  @override
  List<ReadPoint> readPoints(String chatId) => [
    (roomId: messages.first.roomId, eventId: readTo, at: null),
  ];

  @override
  Future<void> markRead(String chatId) {
    readTo = _arrivals == 0 ? messages.first.eventId : '\$new$_arrivals';
    return super.markRead(chatId);
  }
}
