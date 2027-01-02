import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/shortcuts.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/read_points.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/jump_to_latest_button.dart';
import 'package:weft/features/chat/message_bubble.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/services/notifications/open_chats.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/paged_chat.dart';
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
    GlobalKey<NavigatorState>? navigatorKey,
    ChatRepository? chats,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(chats ?? repository),
          openChatsProvider.overrideWithValue(
            OpenChats(isForeground: () => true),
          ),
        ],
        child: MaterialApp(
          navigatorKey: navigatorKey,
          locale: locale,
          supportedLocales: AppL10n.supportedLocales,
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(surface: surface, brightness: brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: navigatorKey == null
                ? child!
                : WeftShortcuts(navigatorKey: navigatorKey, child: child!),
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

  // Two panes with the touch surface: the Mac one opens a chat before the row
  // is asked to, so the inbox had no part in it.
  for (final (name, size) in [
    ('a phone', const Size(390, 844)),
    ('two panes', const Size(1280, 800)),
  ]) {
    testWidgets('opened from the inbox on $name, which reads it first', (
      tester,
    ) async {
      await pump(tester, const InboxShell(), size: size);
      await tester.tap(find.text('Test Chat').first);
      await tester.pumpAndSettle();
      expectLineBetween(tester, 'message 3', 'message 2');
      expect(repository.readTo, r'$m0');
    });
  }

  testWidgets('clicking the open chat again leaves nothing behind', (
    tester,
  ) async {
    await pump(tester, const InboxShell(), size: const Size(1280, 800));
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
          .readTo
          .single
          .eventId,
      r'$m1',
    );
  });

  for (final (name, intent) in [
    ('next', const NextChatIntent()),
    ('next unread', const NextUnreadChatIntent()),
  ]) {
    testWidgets('opened with the key for the $name chat', (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await pump(
        tester,
        const InboxShell(),
        size: const Size(1280, 800),
        navigatorKey: navigatorKey,
      );
      expect(find.byType(ChatView), findsNothing);
      Actions.invoke(FocusManager.instance.primaryFocus!.context!, intent);
      await tester.pumpAndSettle();
      expectLineBetween(tester, 'message 3', 'message 2');
      expect(repository.readTo, r'$m0');
    });
  }

  testWidgets('when its message is deleted it goes to the next one', (
    tester,
  ) async {
    await pump(tester, ChatView(chatId: repository.chatId));
    repository.delete(r'$m2');
    await tester.pumpAndSettle();
    expectLineBetween(tester, 'message 3', 'message 1');
  });

  testWidgets('a late message with an older time does not pull it up', (
    tester,
  ) async {
    await pump(tester, ChatView(chatId: repository.chatId));
    repository.arriveAndSync('late', minutesAgo: 4);
    await tester.pumpAndSettle();
    expect(find.text('late', findRichText: true), findsOneWidget);
    expectLineBetween(tester, 'message 3', 'message 2');
  });

  group('the way to a line further up', () {
    const tooltip = 'Jump to new messages';
    final button = find.byTooltip(tooltip);

    _ReadingRepository long({int count = 80, required int readTo}) =>
        _ReadingRepository(
            demo,
            messages: [
              for (var i = 0; i < count; i++)
                seededMessage(
                  eventId: '\$m$i',
                  body: 'message $i',
                  minutesAgo: i,
                ),
            ],
          )
          ..readTo = '\$m$readTo'
          ..dated = true;

    void expectLineOnScreen(WidgetTester tester) {
      expect(line, findsOneWidget);
      final at = tester.getRect(line);
      final list = tester.getRect(find.byType(ListView));
      expect(at.top, greaterThanOrEqualTo(list.top));
      expect(at.bottom, lessThanOrEqualTo(list.bottom));
    }

    testWidgets('is a button, gone once the line was seen', (tester) async {
      repository = long(readTo: 50);
      await pump(tester, ChatView(chatId: repository.chatId));
      expect(line, findsNothing);
      expect(
        tester
            .getSize(
              find.descendant(
                of: find.byType(JumpToNewButton),
                matching: find.byType(IconButton),
              ),
            )
            .shortestSide,
        greaterThanOrEqualTo(kWeftMinTapTarget),
      );

      await tester.tap(button);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expectLineOnScreen(tester);
      expectLineBetween(tester, 'message 50', 'message 49');
      expect(button, findsNothing);

      await tester.tap(find.byTooltip('Jump to latest'));
      await tester.pumpAndSettle();
      expect(find.text('message 0', findRichText: true), findsOneWidget);
      expect(button, findsNothing);
    });

    testWidgets('goes when the reader scrolls there', (tester) async {
      repository = long(readTo: 14);
      await pump(tester, ChatView(chatId: repository.chatId));
      expect(button, findsOneWidget);
      for (var i = 0; i < 12 && tester.any(button); i++) {
        await tester.drag(find.byType(ListView), const Offset(0, 200));
        await tester.pumpAndSettle();
      }
      expect(button, findsNothing);
      expectLineOnScreen(tester);
    });

    testWidgets('is not offered while the line is on screen, or without one', (
      tester,
    ) async {
      await pump(tester, ChatView(chatId: repository.chatId));
      expect(line, findsOneWidget);
      expect(button, findsNothing);

      await pump(tester, const SizedBox());
      repository = long(readTo: 0);
      await pump(tester, ChatView(chatId: repository.chatId));
      expect(button, findsNothing);
    });

    testWidgets('loads what is missing up to it', (tester) async {
      final source = PagedSource(ChatNetwork.signal, [
        for (var page = 0; page < 6; page++)
          [
            for (var i = page * 30; i < page * 30 + 30; i++)
              _theirs(pagedMessage(ChatNetwork.signal, i)),
          ],
      ]);
      final paged = _ReadingPages([source], from: r'$signal_100');
      addTearDown(paged.dispose);
      await pump(tester, ChatView(chatId: PagedChat.id), chats: paged);
      expect(line, findsNothing);
      expect(source.loaded.length, lessThan(100));

      await tester.tap(button);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expectLineOnScreen(tester);
      expectLineBetween(tester, 'Signal 101', 'Signal 100');
      expect(button, findsNothing);
    });

    testWidgets(
      'leads to the next message when a thread holds the one marked',
      (tester) async {
        final source = PagedSource(ChatNetwork.matrix, [
          for (var page = 0; page < 6; page++)
            [
              for (var i = page * 30; i < page * 30 + 30; i++)
                _theirs(
                  pagedMessage(
                    ChatNetwork.matrix,
                    i,
                    threadRootId: i == 100 ? r'$matrix_110' : null,
                  ),
                ),
            ],
        ]);
        final paged = _ReadingPages([source], from: r'$matrix_100');
        addTearDown(paged.dispose);
        await pump(tester, ChatView(chatId: PagedChat.id), chats: paged);

        await tester.tap(button);
        await tester.pumpAndSettle(const Duration(seconds: 1));
        expectLineOnScreen(tester);
        expectLineBetween(tester, 'Matrix 101', 'Matrix 99');
        expect(find.text('Matrix 100', findRichText: true), findsNothing);
        expect(button, findsNothing);
        expect(source.hasMore, isTrue);
      },
    );

    testWidgets('is offered only once when the one marked is gone', (
      tester,
    ) async {
      final source = PagedSource(ChatNetwork.signal, [
        for (var page = 0; page < 80; page++)
          [
            for (var i = page * 10; i < page * 10 + 10; i++)
              _theirs(pagedMessage(ChatNetwork.signal, i)),
          ],
      ]);
      final paged = _ReadingPages([source], from: r'$gone');
      addTearDown(paged.dispose);
      await pump(tester, ChatView(chatId: PagedChat.id), chats: paged);

      await tester.tap(button);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(source.hasMore, isTrue);
      expect(line, findsNothing);
      expect(button, findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(button, findsNothing);
    });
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

  /// Whether the time of [readTo] is known, as it is for a receipt.
  bool dated = false;

  var _arrivals = 0;
  final _syncs = StreamController<List<Chat>>.broadcast();

  /// The newest message, or one that comes late and was sent [minutesAgo].
  void arriveAndSync(String body, {int? minutesAgo}) {
    arrive(
      seededMessage(
        eventId: '\$new${++_arrivals}',
        body: body,
        timestamp: minutesAgo == null
            ? DateTime(2026, 8, 18, 15, _arrivals)
            : DateTime(
                2026,
                8,
                18,
                14,
              ).subtract(Duration(minutes: minutesAgo - 1, seconds: 30)),
      ),
    );
    _syncs.add([chat]);
  }

  void delete(String eventId) {
    _deleted.add(eventId);
    _syncs.add([chat]);
  }

  final _deleted = <String>{};

  @override
  Chat get chat => super.chat.copyWith(unreadCount: 1);

  @override
  Future<MergedTimeline> timelineFor(String id) async => MergedTimeline(
    sources: [
      for (final source in (await super.timelineFor(id)).sources)
        _Without(source, _deleted),
    ],
  );

  @override
  Stream<List<Chat>> watchChats() async* {
    yield [chat];
    yield* _syncs.stream;
  }

  @override
  List<RoomRead> readPoints(String chatId) => [
    RoomRead(
      messages.first.roomId,
      readTo: [
        (
          eventId: readTo,
          at: dated
              ? messages.firstWhere((m) => m.eventId == readTo).timestamp
              : null,
        ),
      ],
    ),
  ];

  @override
  Future<void> markRead(String chatId) {
    readTo = _arrivals == 0 ? messages.first.eventId : '\$new$_arrivals';
    return super.markRead(chatId);
  }
}

/// [source] without the messages that were [deleted], or in time order with
/// one that came late.
class _Without extends TimelineSource {
  _Without(this.source, this.deleted);

  final TimelineSource source;
  final Set<String> deleted;

  @override
  String get roomId => source.roomId;

  @override
  ChatNetwork get network => source.network;

  @override
  bool get hasMore => source.hasMore;

  @override
  List<WeftMessage> get loaded => [
    for (final m in source.loaded)
      if (!deleted.contains(m.eventId)) m,
  ]..sort((a, b) => b.timestamp.compareTo(a.timestamp));

  @override
  Future<int> loadMore({int count = 30}) => source.loadMore(count: count);
}

/// A chat marked unread from the message [from], whose history comes in pages.
class _ReadingPages extends PagedChat implements ReadPointReader {
  _ReadingPages(super.sources, {required this.from});

  final String from;

  @override
  List<RoomRead> readPoints(String chatId) => [
    RoomRead(sources.single.roomId, unreadFrom: (eventId: from, at: null)),
  ];

  void dispose() => (inner as DemoChatRepository).dispose();
}

WeftMessage _theirs(WeftMessage message) => message.copyWith(isOwn: false);
