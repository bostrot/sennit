import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_topic_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_lens.dart';
import 'package:weft/features/chat/chat_thread.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/message_bubble.dart';
import 'package:weft/services/now/now_marks.dart';
import 'package:weft_ai/testing.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';
import 'support/now_fixtures.dart';
import 'support/phone_density.dart';
import 'support/recording_repository.dart';

/// The chips over a chat's messages and the mark at the open question.
void main() {
  setUpAll(loadGoldenFonts);

  const room = '!nora:example.org';

  WeftMessage message(
    String id,
    String body, {
    required int minutesAgo,
    bool own = false,
    MessageKind kind = MessageKind.text,
  }) => WeftMessage(
    eventId: '\$$id',
    roomId: room,
    network: ChatNetwork.signal,
    senderId: own ? '@me:example.org' : '@nora:example.org',
    senderName: own ? 'Me' : 'Nora Lind',
    timestamp: nowClock.subtract(Duration(minutes: minutesAgo)),
    kind: kind,
    isOwn: own,
    body: body,
  );

  List<WeftMessage> talk() => [
    message('ask', 'Can you send me the address?', minutesAgo: 20),
    message('fine', 'Sure, three works', minutesAgo: 30, own: true),
    message('photo', 'garden.jpg', minutesAgo: 40, kind: MessageKind.image),
    message('meet', 'Shall we meet on Thursday?', minutesAgo: 50),
  ];

  group('the lens', () {
    test('hands back the very list while everything is shown', () {
      final messages = talk();
      final lens = ChatLensView();
      expect(lens.through(messages), same(messages));
      expect(lens.offersPhotos, isTrue);
    });

    test('keeps one list while nothing changes', () {
      final messages = talk();
      final lens = ChatLensView()..choose(ChatLens.photos, messages);
      expect(lens.through(messages).single.eventId, r'$photo');
      expect(lens.through(messages), same(lens.through(messages)));
    });

    test('counts what it leaves out, and not older history', () {
      final messages = talk();
      final lens = ChatLensView()..choose(ChatLens.photos, messages);
      lens.through([
        message('new', 'Hello?', minutesAgo: 1),
        message('pic', 'b.jpg', minutesAgo: 2, kind: MessageKind.image),
        ...messages,
        message('old', 'Long ago', minutesAgo: 900),
      ]);
      expect(lens.news, 1);
      expect(lens.lens, ChatLens.photos);
    });

    test('counts one that comes late, with the time it was written', () {
      final messages = talk();
      final lens = ChatLensView()..choose(ChatLens.photos, messages);
      lens.through([
        messages.first,
        message('late', 'Sent before you asked', minutesAgo: 25),
        ...messages.skip(1),
        message('old', 'Long ago', minutesAgo: 900),
      ]);
      expect(lens.news, 1);
    });

    test('ends when the user writes, or the last photo goes', () {
      final messages = talk();
      final lens = ChatLensView()..choose(ChatLens.photos, messages);
      final sent = [
        message('me', 'Here', minutesAgo: 0, own: true),
        ...messages,
      ];
      expect(lens.through(sent), same(sent));
      expect(lens.lens, ChatLens.all);

      lens.choose(ChatLens.photos, messages);
      final none = [messages.first];
      expect(lens.through(none), same(none));
      expect(lens.lens, ChatLens.all);
    });
  });

  late _Chats repository;
  late WeftStores stores;

  setUp(() {
    repository = _Chats(talk());
    stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
  });

  Future<void> pump(
    WidgetTester tester, {
    WeftDesign design = WeftDesign.now,
    WeftThemeMode mode = WeftThemeMode.light,
    Locale locale = const Locale('en'),
    double textScale = 1,
    bool preview = false,
    LlmClient? llm,
    ValueNotifier<bool>? shown,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          clockProvider.overrideWithValue(() => nowClock),
          chatTopicClientProvider.overrideWithValue(llm),
          storesProvider.overrideWithValue(stores),
          storesBootstrapProvider.overrideWith((ref) async => stores),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftAppearance(
            design: design,
            mode: mode,
          ).themeFor(Brightness.light),
          locale: locale,
          supportedLocales: weftSupportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: ValueListenableBuilder<bool>(
            valueListenable: shown ?? ValueNotifier(true),
            builder: (context, shown, _) => shown
                ? ChatView(chatId: room, preview: preview)
                : const Scaffold(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder text(String text) => find.text(text, findRichText: true);

  for (final design in WeftDesign.values) {
    if (design == WeftDesign.now) continue;
    testWidgets('${design.name} has neither chips nor mark', (tester) async {
      await pump(tester, design: design);
      expect(text('Can you send me the address?'), findsOneWidget);
      expect(find.byType(ChatLensRow), findsNothing);
      expect(find.text('Waiting for you'), findsNothing);
    });
  }

  testWidgets('Photos shows them alone, All brings the rest back', (
    tester,
  ) async {
    await pump(tester);
    expect(text('Shall we meet on Thursday?'), findsOneWidget);
    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    expect(text('Shall we meet on Thursday?'), findsNothing);
    expect(text('Sure, three works'), findsNothing);
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(text('Shall we meet on Thursday?'), findsOneWidget);
  });

  testWidgets('a message that arrives meanwhile is told on All', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    repository.add(message('new', 'Are you there?', minutesAgo: 1));
    await tester.pumpAndSettle();
    expect(text('Are you there?'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('All.*1 new message')), findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(text('Are you there?'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('new message')), findsNothing);
  });

  testWidgets('without a photo there are no chips', (tester) async {
    repository = _Chats([talk().first]);
    await pump(tester);
    expect(find.byType(ChatLensRow), findsNothing);
    expect(find.text('Waiting for you'), findsOneWidget);
  });

  testWidgets('photos do not load the whole chat', (tester) async {
    await pump(tester);
    final rounds = repository.source!.rounds;
    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(repository.source!.rounds, rounds);
  });

  testWidgets('a jump to a message that is left out shows all again', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    (tester.state(find.byType(ChatView)) as ChatThread).showEvent(r'$meet');
    await tester.pumpAndSettle(const Duration(seconds: 4));
    expect(text('Shall we meet on Thursday?'), findsOneWidget);
    expect(text('Sure, three works'), findsOneWidget);
  });

  for (final scale in [1.0, 2.0]) {
    for (final photos in [false, true]) {
      testWidgets('the top of the chat is clear of the chips, at $scale, '
          '${photos ? 'photos' : 'all'}', (tester) async {
        // Enough of both to scroll.
        repository = _Chats([
          for (var i = 0; i < 40; i++)
            message(
              'm$i',
              i.isEven ? 'Message $i' : 'photo$i.jpg',
              minutesAgo: i,
              kind: i.isEven ? MessageKind.text : MessageKind.image,
            ),
        ], history: 0);
        await pump(tester, textScale: scale);
        if (photos) {
          await tester.tap(find.text('Photos'));
          await tester.pumpAndSettle();
        }
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(ListView),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        while (position.pixels < position.maxScrollExtent) {
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
        }
        expect(position.pixels, greaterThan(0));
        final chips = tester.getRect(find.byType(ChatLensRow)).bottom;
        final start = tester.getRect(
          find.textContaining('The messages in Sennit begin here.'),
        );
        final date = tester.getRect(find.byType(DayDivider).last);
        final first = tester.getRect(text('photo39.jpg'));
        expect(start.top, greaterThanOrEqualTo(chips));
        expect(date.top, greaterThanOrEqualTo(start.bottom));
        expect(first.top, greaterThanOrEqualTo(date.bottom));
      });
    }
  }

  testWidgets('a preview has none of it', (tester) async {
    await pump(tester, preview: true);
    expect(find.byType(ChatLensRow), findsNothing);
    expect(find.text('Waiting for you'), findsNothing);
  });

  group('the mark', () {
    testWidgets('is on the open question and goes with the answer', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('Waiting for you'), findsOneWidget);
      repository.add(message('me', 'Mill Lane 12', minutesAgo: 1, own: true));
      await tester.pumpAndSettle();
      expect(find.text('Waiting for you'), findsNothing);
    });

    testWidgets('is not on a message that asks nothing', (tester) async {
      repository = _Chats([message('thx', 'Thanks a lot', minutesAgo: 5)]);
      await pump(tester);
      expect(find.text('Waiting for you'), findsNothing);
    });

    testWidgets('is not in a group', (tester) async {
      repository = _Chats(talk(), group: true);
      await pump(tester);
      expect(find.text('Waiting for you'), findsNothing);
    });

    for (final (kind, marked) in [
      (NowMarkKind.noAnswer, false),
      (NowMarkKind.later, true),
    ]) {
      testWidgets('put away on the start tab as ${kind.name}', (tester) async {
        final asked = talk().first;
        NowMarkStore.put(
          stores.settings,
          room,
          NowMark(
            kind: kind,
            eventId: asked.eventId,
            sentAt: asked.timestamp,
            until: nowClock.add(const Duration(hours: 4)),
          ),
        );
        await pump(tester);
        expect(
          find.text('Waiting for you'),
          marked ? findsOneWidget : findsNothing,
        );
      });
    }
  });

  group('topics', () {
    late FakeLlmClient model;
    late List<Map<String, Object?>> answer;

    setUp(() {
      stores.settings
        ..setString(WeftSettings.aiSource, 'server')
        ..setString(WeftSettings.llmBaseUrl, 'http://llm.test/v1')
        ..setString(WeftSettings.llmModel, 'small');
      repository = _Chats([
        message('ask', 'Can you send me the address?', minutesAgo: 20),
        message('three', 'Sure, three works', minutesAgo: 30, own: true),
        message('meet', 'Shall we meet on Thursday?', minutesAgo: 50),
        message('hall', 'The hall is closed until Thursday', minutesAgo: 60),
        message('street', 'What was your old address?', minutesAgo: 70),
        message('hi', 'Good to have you back', minutesAgo: 80, own: true),
      ], history: 0);
      answer = [
        {
          'name': 'Address',
          'words': ['address'],
        },
        {
          'name': 'Meeting',
          'words': ['Thursday'],
        },
      ];
      model = FakeLlmClient(
        respond: (_) => FakeLlmReply.text(jsonEncode({'topics': answer})),
      );
    });

    testWidgets('are asked for with a tap and not before', (tester) async {
      await pump(tester, llm: model);
      expect(model.requests, isEmpty);
      // Without a photo there is no chip for one.
      expect(find.text('Photos'), findsNothing);
      final all = tester.getRect(find.text('All'));
      await tester.tap(find.text('Find topics'));
      await tester.pumpAndSettle();
      expect(model.requests, hasLength(1));
      expect(model.requests.single.body.keys, isNot(contains('tools')));
      expect(tester.getRect(find.text('All')), all);

      await tester.tap(find.text('Meeting'));
      await tester.pumpAndSettle();
      expect(text('Shall we meet on Thursday?'), findsOneWidget);
      expect(text('The hall is closed until Thursday'), findsOneWidget);
      expect(text('Can you send me the address?'), findsNothing);
      expect(repository.calls, isNot(contains(startsWith('send'))));
    });

    testWidgets('a chosen one at the edge comes into view', (tester) async {
      answer = [
        for (final (name, word) in [
          ('Quite a long name', 'address'),
          ('The second long name', 'Thursday'),
        ])
          {
            'name': name,
            'words': [word],
          },
      ];
      await pump(tester, llm: model);
      await tester.tap(find.text('Find topics'));
      await tester.pumpAndSettle();
      final chip = find.widgetWithText(ChoiceChip, 'The second long name');
      expect(tester.getRect(chip).right, greaterThan(390));
      await tester.tapAt(tester.getRect(chip).centerLeft + const Offset(20, 0));
      await tester.pumpAndSettle();
      expect(tester.getRect(chip).right, lessThanOrEqualTo(390));
      expect(text('Shall we meet on Thursday?'), findsOneWidget);
      expect(text('Can you send me the address?'), findsNothing);
    });

    testWidgets('are still there when the chat is opened again', (
      tester,
    ) async {
      final chat = ValueNotifier(true);
      await pump(tester, llm: model, shown: chat);
      await tester.tap(find.text('Find topics'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Meeting'));
      await tester.pumpAndSettle();
      chat.value = false;
      await tester.pumpAndSettle();
      chat.value = true;
      await tester.pumpAndSettle();
      expect(find.text('Meeting'), findsOneWidget);
      // With all of it, whatever was chosen last time.
      expect(text('Can you send me the address?'), findsOneWidget);
      expect(model.requests, hasLength(1));
    });

    testWidgets('a slow search can be stopped, and stops with the chat', (
      tester,
    ) async {
      final slow = _Slow();
      final chat = ValueNotifier(true);
      await pump(tester, llm: slow, shown: chat);
      await tester.tap(find.text('Find topics'));
      await tester.pumpAndSettle();
      expect(find.text('Looking…'), findsOneWidget);
      // A message meanwhile does not end it.
      repository.add(message('new', 'Hello?', minutesAgo: 1));
      await tester.pumpAndSettle();
      expect(slow.cancelled, 0);
      await tester.tap(find.text('Looking…'));
      await tester.pumpAndSettle();
      expect(slow.cancelled, 1);
      await tester.tap(find.text('Find topics'));
      await tester.pumpAndSettle();
      chat.value = false;
      await tester.pumpAndSettle();
      expect(slow.cancelled, 2);
    });

    testWidgets('nothing found says so and can be tried again', (tester) async {
      answer = [];
      await pump(tester, llm: model);
      await tester.tap(find.text('Find topics'));
      await tester.pumpAndSettle();
      answer = [
        {
          'name': 'Address',
          'words': ['address'],
        },
      ];
      await tester.tap(find.text('No topics found'));
      await tester.pumpAndSettle();
      expect(find.text('Address'), findsOneWidget);
    });

    testWidgets('looking again keeps the chosen one where it can', (
      tester,
    ) async {
      await pump(tester, llm: model);
      await tester.tap(find.text('Find topics'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Meeting'));
      await tester.pumpAndSettle();
      answer = [answer.first];
      await tester.tap(find.byTooltip('Look for topics again'));
      await tester.pumpAndSettle();
      expect(find.text('Meeting'), findsNothing);
      expect(text('Can you send me the address?'), findsOneWidget);
    });

    testWidgets('an excluded chat is not offered it', (tester) async {
      setTodoChatExcluded(stores.settings, room, excluded: true);
      await pump(tester, llm: model);
      expect(find.byType(ChatLensRow), findsNothing);
      expect(find.text('Waiting for you'), findsOneWidget);
    });

    testWidgets('nor a chat without a model', (tester) async {
      stores.settings.remove(WeftSettings.llmModel);
      await pump(tester, llm: model);
      expect(find.byType(ChatLensRow), findsNothing);
    });

    for (final locale in weftSupportedLocales) {
      testWidgets('fit in $locale at twice the size', (tester) async {
        await pump(tester, llm: model, locale: locale, textScale: 2);
        await tester.tap(find.byType(ActionChip));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Address'), findsOneWidget);
      });
    }
  });

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    testWidgets('chips and mark can be read and hit, ${mode.name}', (
      tester,
    ) async {
      // No message under the floating bar, which is veiled on purpose.
      repository = _Chats(talk(), history: 0);
      final semantics = tester.ensureSemantics();
      await pump(tester, mode: mode);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await atPhoneDensity(tester);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      expect(find.bySemanticsLabel(RegExp('Waiting for you')), findsWidgets);
      semantics.dispose();
    });
  }

  for (final locale in weftSupportedLocales) {
    testWidgets('fits in $locale at twice the size', (tester) async {
      await pump(tester, locale: locale, textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.byType(ChatLensRow), findsOneWidget);
    });
  }
}

/// A model that never answers.
class _Slow extends FakeLlmClient {
  _Slow() : super(respond: (_) => FakeLlmReply.text(''));

  int cancelled = 0;

  @override
  Future<LlmAnswer> complete(LlmRequest request) async {
    await request.cancel;
    cancelled++;
    throw StateError('cancelled');
  }
}

/// One chat whose messages the test adds to.
class _Chats extends RecordingChatRepository {
  _Chats(this.messages, {this.group = false, this.history = 60})
    : super(DemoChatRepository());

  List<WeftMessage> messages;
  final bool group;

  /// How many older messages there are to load.
  final int history;
  final _changes = StreamController<List<Chat>>.broadcast();
  _Source? source;
  MergedTimeline? _timeline;

  void add(WeftMessage message) {
    messages = [message, ...messages];
    source!.messages.insert(0, message);
    _changes.add([chat]);
  }

  Chat get chat => Chat(
    id: '!nora:example.org',
    title: 'Nora Lind',
    isGroup: group,
    sources: const [
      ChatSource(roomId: '!nora:example.org', network: ChatNetwork.signal),
    ],
    lastMessage: messages.first,
  );

  @override
  Stream<List<Chat>> watchChats() async* {
    yield [chat];
    yield* _changes.stream;
  }

  @override
  Chat? chatForRoom(String roomId) => roomId == chat.id ? chat : null;

  @override
  Future<MergedTimeline> timelineFor(String chatId) async =>
      _timeline ??= MergedTimeline(
        sources: [
          source = _Source([...messages], history),
        ],
      );
}

/// The messages at once, and before them a long history, one at a time.
class _Source extends TimelineSource {
  _Source(this.messages, this.history);

  final List<WeftMessage> messages;
  final int history;
  int rounds = 0;

  @override
  String get roomId => messages.first.roomId;

  @override
  ChatNetwork get network => ChatNetwork.signal;

  @override
  List<WeftMessage> get loaded => messages;

  @override
  bool get hasMore => rounds < history;

  @override
  Future<int> loadMore({int count = 30}) async {
    rounds++;
    messages.add(
      WeftMessage(
        eventId: '\$old$rounds',
        roomId: roomId,
        network: network,
        senderId: '@nora:example.org',
        senderName: 'Nora Lind',
        timestamp: messages.last.timestamp.subtract(const Duration(hours: 1)),
        kind: MessageKind.text,
        body: 'Long ago $rounds',
        isOwn: false,
      ),
    );
    return 1;
  }
}
