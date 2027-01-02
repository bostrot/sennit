import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/sample_chats.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/share_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/first_sync.dart';
import 'package:weft/data/room_joiner.dart';
import 'package:weft/features/auth/first_start_screen.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/schedule/scheduled_screen.dart';
import 'package:weft/features/search/search_screen.dart';
import 'package:weft/features/settings/backup_screen.dart';
import 'package:weft/main.dart';
import 'package:weft/services/share/staged_share_reader.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_share/weft_share.dart';
import 'package:weft_store/weft_store.dart';

import 'support/first_start_parts.dart';
import 'support/sample_chats.dart';

const _question = 'Join this room?';
const _note = 'This opens once you’re signed in.';
const _shareNote = 'You can send what you shared once you’re signed in.';
const _room = 'matrix:r/garden:example.org';

/// Links that come from outside while nobody is signed in, through the whole
/// app: kept, said so, and opened after the sign-in.
void main() {
  const channel = MethodChannel('com.bostrot.weft/intents');
  late Directory files;
  late sdk.DatabaseApi database;
  late WeftStores stores;
  late StreamController<WeftSessionState> states;
  late _Session session;
  late _Repository repository;
  late _Staged staged;
  Map<String, Object?>? initial;

  setUp(() async {
    files = Directory.systemTemp.createTempSync('signed-out-link');
    database = await sdk.MatrixSdkDatabase.init(
      'signed-out-link',
      database: await openWeftSqfliteDatabase('${files.path}/sdk.sqlite'),
    );
    stores = WeftStores.inMemory();
    FirstStart(stores.settings).finish(DateTime.now());
    states = StreamController<WeftSessionState>.broadcast();
    session = _Session(_Client(database: database));
    repository = _Repository();
    initial = null;
    staged = _Staged();
  });
  tearDown(() async {
    await repository.dispose();
    await states.close();
    stores.dispose();
    await database.close();
    files.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> start(WidgetTester tester, WeftSessionState state) async {
    tester.view
      ..physicalSize = const Size(1200, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'getInitialIntent' ? initial : null,
      );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesProvider.overrideWithValue(stores),
          storesBootstrapProvider.overrideWith((ref) => stores),
          sessionStateProvider.overrideWith((ref) async* {
            yield state;
            yield* states.stream;
          }),
          matrixSessionProvider.overrideWithValue(session),
          stagedSharesProvider.overrideWithValue(staged),
          // As the app's own: none until the session is up.
          chatRepositoryProvider.overrideWith((ref) {
            final now = ref.watch(sessionStateProvider).value;
            if (now == null ||
                state == now && now == WeftSessionState.connecting) {
              throw StateError('no session yet');
            }
            return repository;
          }),
          accountKeysSetupProvider.overrideWithValue(_Setup()),
          firstStartPartsProvider.overrideWithValue(fakeFirstStartParts()),
          sampleChatsProvider.overrideWithValue(sampleChats),
        ],
        child: const WeftApp(),
      ),
    );
    await settle(tester);
  }

  Future<void> emit(WidgetTester tester, WeftSessionState state) async {
    states.add(state);
    await settle(tester);
  }

  Future<void> intent(WidgetTester tester, Map<String, Object?> what) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('onIntent', what)),
      (_) {},
    );
    await settle(tester);
  }

  Future<void> comes(WidgetTester tester, String uri) =>
      intent(tester, {'type': 'link', 'url': uri});

  Future<void> shares(WidgetTester tester, String text) => intent(tester, {
    'type': 'share',
    'mimeType': 'text/plain',
    'text': text,
    'uris': <String>[],
  });

  NavigatorState navigator(WidgetTester tester) =>
      tester.state<NavigatorState>(find.byType(Navigator).first);

  String? selected(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(WeftApp)),
  ).read(selectedChatProvider);

  /// The text in the share sheet, or null while there is none.
  String? sharing(WidgetTester tester) => tester
      .widgetList(
        find.byWidgetPredicate(
          (w) => '${w.runtimeType}' == '_ShareTargetSheet',
        ),
      )
      .map((w) => (w as dynamic).payload.text as String?)
      .firstOrNull;

  Future<void> signIn(
    WidgetTester tester, {
    String account = '@ada:example.org',
  }) async {
    await emit(tester, WeftSessionState.connecting);
    session.client.account = account;
    await emit(tester, WeftSessionState.ready);
  }

  /// On Linux: links take the same way there, and the start after a sign-in
  /// asks nothing of plugins that a test does not have.
  void run(String what, Future<void> Function(WidgetTester tester) body) =>
      testWidgets(
        what,
        body,
        variant: TargetPlatformVariant.only(TargetPlatform.linux),
      );

  void seesNoQuestion() {
    expect(find.text(_question), findsNothing);
    expect(find.textContaining('Couldn’t join'), findsNothing);
  }

  for (final link in [_room, 'https://matrix.to/#/%23garden:example.org']) {
    run('$link waits for the sign-in, and is asked once', (tester) async {
      await start(tester, WeftSessionState.loggedOut);
      await comes(tester, link);
      seesNoQuestion();
      expect(find.text(_note), findsOneWidget);
      expect(find.text('Create account'), findsOneWidget);

      await signIn(tester);
      expect(find.text(_question), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);

      repository.emit();
      await settle(tester);
      seesNoQuestion();
    });
  }

  run('a start with a link while signed out says so too', (tester) async {
    initial = {'type': 'link', 'url': _room};
    await start(tester, WeftSessionState.connecting);
    expect(find.text(_note), findsNothing);
    await emit(tester, WeftSessionState.loggedOut);
    seesNoQuestion();
    expect(find.text(_note), findsOneWidget);
  });

  run('over the sample chats the link is explained and kept', (tester) async {
    await start(tester, WeftSessionState.loggedOut);
    await tester.tap(find.text('Look around with sample chats'));
    await settle(tester);
    await comes(tester, _room);
    seesNoQuestion();
    expect(find.text(_note), findsNothing);
    expect(
      find.textContaining('Create an account and your real chats sh'),
      findsOneWidget,
    );

    await signIn(tester);
    expect(find.text(_question), findsOneWidget);
  });

  run('a start with a link to a room one is in opens it', (tester) async {
    repository.known['#garden:example.org'] = repository.anyChat.id;
    initial = {'type': 'link', 'url': _room};
    await start(tester, WeftSessionState.connecting);
    await emit(tester, WeftSessionState.ready);
    seesNoQuestion();
    expect(find.text(_note), findsNothing);
    expect(repository.lookedFor, ['#garden:example.org']);
    expect(selected(tester), repository.anyChat.id);
  });

  run('a room link waits until the rooms are here', (tester) async {
    repository
      ..receivingFirstSync = true
      ..known['#garden:example.org'] = repository.anyChat.id;
    await start(tester, WeftSessionState.loggedOut);
    await comes(tester, _room);
    await signIn(tester);
    expect(repository.lookedFor, isEmpty);

    repository
      ..receivingFirstSync = false
      ..emit();
    await settle(tester);
    seesNoQuestion();
    expect(selected(tester), repository.anyChat.id);
  });

  run('a room link waits for the steps after a sign-in', (tester) async {
    stores.settings.remove(WeftSettings.onboardingDone);
    await start(tester, WeftSessionState.loggedOut);
    await comes(tester, _room);
    await signIn(tester);
    expect(find.byType(FirstStartScreen), findsOneWidget);
    repository.emit();
    await settle(tester);
    seesNoQuestion();

    ProviderScope.containerOf(
      tester.element(find.byType(WeftApp)),
    ).read(signInStepsDoneProvider.notifier).report(done: true);
    await settle(tester);
    expect(find.text(_question), findsOneWidget);
  });

  run('a link of one account is not opened in the next', (tester) async {
    session.endedSession = const EndedSession(
      userId: '@ada:example.org',
      homeserver: 'https://example.org',
    );
    await start(tester, WeftSessionState.softLoggedOut);
    await comes(tester, _room);
    expect(find.text(_note), findsOneWidget);
    // Signed out for good: the link was for that account.
    session.endedSession = null;
    await emit(tester, WeftSessionState.loggedOut);
    await signIn(tester, account: '@ben:example.org');
    seesNoQuestion();
    expect(repository.lookedFor, isEmpty);
  });

  run('a tap on a long task waits for the sign-in', (tester) async {
    await start(tester, WeftSessionState.loggedOut);
    await comes(tester, 'weft://backup');
    expect(find.text(_note), findsOneWidget);
    expect(find.byType(BackupScreen), findsNothing);

    await signIn(tester);
    expect(find.byType(BackupScreen), findsOneWidget);
  });

  run('a chat link opens after the sign-in if the chat is there', (
    tester,
  ) async {
    final chat = repository.anyChat.id;
    for (final (id, opens) in [('not-here', false), (chat, true)]) {
      await start(tester, WeftSessionState.loggedOut);
      await comes(tester, 'weft://chat/${Uri.encodeComponent(id)}');
      expect(find.text(_note), findsOneWidget);
      expect(find.byType(ChatView), findsNothing);
      await signIn(tester);
      expect(selected(tester), opens ? chat : isNull, reason: id);
      await tester.pumpWidget(const SizedBox());
    }
  });

  group('a share', () {
    run('waits for the sign-in and its steps, and says so', (tester) async {
      stores.settings.remove(WeftSettings.onboardingDone);
      await start(tester, WeftSessionState.loggedOut);
      await shares(tester, 'words to share');
      expect(find.text(_shareNote), findsOneWidget);
      expect(find.text(_note), findsNothing);

      await signIn(tester);
      expect(find.byType(FirstStartScreen), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);

      ProviderScope.containerOf(
        tester.element(find.byType(WeftApp)),
      ).read(signInStepsDoneProvider.notifier).report(done: true);
      await settle(tester);
      expect(sharing(tester), 'words to share');
    });

    run('of one account does not reach the next', (tester) async {
      session.endedSession = const EndedSession(
        userId: '@ada:example.org',
        homeserver: 'https://example.org',
      );
      await start(tester, WeftSessionState.softLoggedOut);
      await shares(tester, 'words of ada');
      session.endedSession = null;
      await emit(tester, WeftSessionState.loggedOut);
      await signIn(tester, account: '@ben:example.org');
      expect(sharing(tester), isNull);
    });

    run('is gone three days later', (tester) async {
      var now = DateTime(2030);
      await withClock(Clock(() => now), () async {
        await start(tester, WeftSessionState.loggedOut);
        await shares(tester, 'words of ada');
        now = now.add(const Duration(days: 3));
        await signIn(tester, account: '@ben:example.org');
      });
      expect(sharing(tester), isNull);
    });

    run('of somebody signed in still opens at once', (tester) async {
      await start(tester, WeftSessionState.connecting);
      await emit(tester, WeftSessionState.ready);
      await shares(tester, 'words to share');
      expect(sharing(tester), 'words to share');
    });
  });

  group('a share from the iPhone share sheet', () {
    run('is said and kept, and its file goes at sign-out', (tester) async {
      final file = (await tester.runAsync(
        () =>
            File('${files.path}/weft-share/one/a.txt').create(recursive: true),
      ))!;
      staged.add('one', at: DateTime.now(), file: file.path);
      session.endedSession = const EndedSession(
        userId: '@ada:example.org',
        homeserver: 'https://example.org',
      );
      await start(tester, WeftSessionState.softLoggedOut);
      expect(find.text(_shareNote), findsOneWidget);
      expect(file.existsSync(), isTrue);

      session.endedSession = null;
      await emit(tester, WeftSessionState.loggedOut);
      for (var i = 0; i < 20 && file.parent.existsSync(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(file.parent.existsSync(), isFalse);
      await signIn(tester, account: '@ben:example.org');
      expect(sharing(tester), isNull);
    });

    run('being read during the sign-out is thrown away', (tester) async {
      await start(tester, WeftSessionState.connecting);
      session.client.account = '@ada:example.org';
      await emit(tester, WeftSessionState.ready);
      staged
        ..slow = const Duration(milliseconds: 300)
        ..add('late', at: DateTime.now(), text: 'words of ada');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 50));
      expect(staged.blobs, isEmpty, reason: 'it is being read');
      await emit(tester, WeftSessionState.loggedOut);
      // Kept, it would be said, and be for whoever signs in next.
      expect(find.text(_shareNote), findsNothing);
      expect(sharing(tester), isNull);
    });

    run('not read before the sign-out is removed', (tester) async {
      // Still in the steps after the sign-in, where it waits.
      stores.settings.remove(WeftSettings.onboardingDone);
      await start(tester, WeftSessionState.connecting);
      await emit(tester, WeftSessionState.ready);
      staged.add('late', at: DateTime.now(), text: 'words of ada');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(staged.blobs, isNotEmpty);
      expect(sharing(tester), isNull);
      await emit(tester, WeftSessionState.loggedOut);
      expect(staged.blobs, isEmpty);
      expect(find.text(_shareNote), findsNothing);
      await signIn(tester, account: '@ben:example.org');
      expect(sharing(tester), isNull);
    });
  });

  for (final (uri, page) in [
    ('weft://search?q=tea', SearchScreen),
    ('weft://scheduled', ScheduledScreen),
    ('weft://companion', CompanionChatScreen),
  ]) {
    run('$uri waits for the sign-in', (tester) async {
      await start(tester, WeftSessionState.loggedOut);
      await comes(tester, uri);
      expect(find.byType(page), findsNothing);
      expect(find.text(_note), findsOneWidget);
      if (page == CompanionChatScreen) return;
      await signIn(tester);
      expect(find.byType(page), findsOneWidget);
    });
  }

  run('a kept link leaves the page the user is on alone', (tester) async {
    repository
      ..receivingFirstSync = true
      ..known['#garden:example.org'] = repository.anyChat.id;
    await start(tester, WeftSessionState.loggedOut);
    await comes(tester, _room);
    await signIn(tester);
    unawaited(
      navigator(tester).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: TextField()),
        ),
      ),
    );
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'half a code');

    repository
      ..receivingFirstSync = false
      ..emit();
    await settle(tester);
    expect(find.text('half a code'), findsOneWidget);
    expect(selected(tester), isNull);

    navigator(tester).pop();
    await settle(tester);
    expect(selected(tester), repository.anyChat.id);
  });

  group('while a link waits, another chat', () {
    /// Starts with the first sync running and a link to [_Repository.anyChat].
    Future<void> waiting(WidgetTester tester) async {
      repository
        ..receivingFirstSync = true
        ..known['#garden:example.org'] = repository.anyChat.id;
      await start(tester, WeftSessionState.loggedOut);
      await comes(tester, _room);
      await signIn(tester);
    }

    Future<void> syncEnds(WidgetTester tester) async {
      repository
        ..receivingFirstSync = false
        ..emit();
      await settle(tester);
    }

    Future<void> waitingUnderPage(WidgetTester tester) async {
      await waiting(tester);
      unawaited(
        navigator(
          tester,
        ).push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
      );
      await settle(tester);
      await syncEnds(tester);
    }

    run('tapped in a wide window stays', (tester) async {
      await waitingUnderPage(tester);
      await comes(tester, 'weft://chat/${repository.otherChat.id}');
      expect(selected(tester), repository.otherChat.id);
      repository.emit();
      await settle(tester);
      expect(selected(tester), repository.otherChat.id);
    });

    run('tapped on a phone leads back to the inbox', (tester) async {
      await waitingUnderPage(tester);
      tester.view.physicalSize = const Size(500, 844);
      await settle(tester);
      await comes(tester, 'weft://chat/${repository.otherChat.id}');
      expect(
        tester.widget<ChatView>(find.byType(ChatView)).chatId,
        repository.otherChat.id,
      );
      navigator(tester).pop();
      await settle(tester);
      expect(find.byType(ChatView), findsNothing);
    });

    run('open beside the inbox stays', (tester) async {
      await waiting(tester);
      ProviderScope.containerOf(
        tester.element(find.byType(WeftApp)),
      ).read(selectedChatProvider.notifier).select(repository.otherChat.id);
      await settle(tester);
      await syncEnds(tester);
      expect(selected(tester), repository.otherChat.id);
    });
  });

  run('a kept link waits for the list to have its rooms', (tester) async {
    repository.receivingFirstSync = true;
    await start(tester, WeftSessionState.loggedOut);
    await comes(tester, _room);
    stores.settings.remove(WeftSettings.onboardingDone);
    await signIn(tester);
    // The sync is through and the steps end, but the list is still the old
    // one: nothing is looked up in it.
    repository.receivingFirstSync = false;
    ProviderScope.containerOf(
      tester.element(find.byType(WeftApp)),
    ).read(signInStepsDoneProvider.notifier).report(done: true);
    await settle(tester);
    seesNoQuestion();
    expect(repository.lookedFor, isEmpty);

    repository
      ..known['#garden:example.org'] = repository.anyChat.id
      ..emit();
    await settle(tester);
    seesNoQuestion();
    expect(selected(tester), repository.anyChat.id);
  });

  run('a chat that is not in the account is said to be missing', (
    tester,
  ) async {
    // Also when the link comes in the seconds the sign-in takes.
    for (final late in [false, true]) {
      await start(tester, WeftSessionState.loggedOut);
      if (!late) await comes(tester, 'weft://chat/not-here');
      await emit(tester, WeftSessionState.connecting);
      if (late) await comes(tester, 'weft://chat/not-here');
      session.client.account = '@ada:example.org';
      await emit(tester, WeftSessionState.ready);
      expect(selected(tester), isNull);
      expect(find.text(_note), findsNothing);
      expect(
        find.text('That conversation is not in your inbox.'),
        findsOneWidget,
        reason: 'late: $late',
      );
      await tester.pumpWidget(const SizedBox());
    }
  });
}

class _Repository extends DemoChatRepository
    implements RoomJoiner, FirstSyncState {
  _Repository() : super(uploadTick: Duration.zero);

  /// What room links lead to, of the rooms the account is in.
  final Map<String, String> known = {};
  final List<String> lookedFor = [];
  final _again = StreamController<void>.broadcast();

  late final Chat anyChat = chatForRoom('!sofia_tg_room:example.org')!;

  late final Chat otherChat = chatForRoom('!konrad_wa_room:example.org')!;

  /// The chat list once more, as after every sync.
  void emit() => _again.add(null);

  @override
  Stream<List<Chat>> watchChats() async* {
    final chats = await super.watchChats().first;
    yield [...chats];
    yield* _again.stream.map((_) => [...chats]);
  }

  @override
  bool receivingFirstSync = false;

  @override
  Chat? chatForRoomLink(String roomIdOrAlias) {
    lookedFor.add(roomIdOrAlias);
    final id = known[roomIdOrAlias];
    return id == null ? null : chatForRoom(id);
  }

  @override
  Future<String> joinRoom(
    String roomIdOrAlias, {
    List<String> via = const [],
  }) async => throw UnimplementedError();
}

/// The folder the iPhone share sheet leaves its shares in.
class _Staged extends WeftStagedShares {
  final Map<String, String> blobs = {};
  final Map<String, String> _files = {};

  /// How long reading one share takes.
  Duration? slow;

  void add(String id, {required DateTime at, String? text, String? file}) {
    const path = 'files/a.txt';
    if (file != null) _files[path] = file;
    blobs[id] = const ShareStagingCodec().encode(
      StagedShare(
        id: id,
        capturedAt: at,
        text: text,
        files: [
          if (file != null)
            const StagedFile(
              relativePath: path,
              name: 'a.txt',
              mimeType: 'text/plain',
              sizeBytes: 0,
            ),
        ],
      ),
    );
  }

  @override
  Future<List<StagedShareBlob>> readStagedShares({
    required Duration ttl,
  }) async => [
    for (final MapEntry(:key, :value) in blobs.entries)
      StagedShareBlob(id: key, json: value),
  ];

  @override
  Future<Map<String, String>> ingestStagedShare(
    String id,
    List<StagedFile> files,
  ) async {
    blobs.remove(id);
    if (slow case final slow?) await Future<void>.delayed(slow);
    return _files;
  }

  @override
  Future<void> removeStagedShare(String id) async => blobs.remove(id);
}

class _Setup implements AccountKeysSetup {
  @override
  Future<void> start() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The account [account], with no server behind it.
class _Session extends WeftMatrixSession {
  _Session(this.client);

  @override
  final _Client client;

  @override
  EndedSession? endedSession;

  @override
  bool get isInitialized => true;

  @override
  Future<RegistrationOffer> registrationOffer() async => RegistrationOffer.open;
}

class _Client extends sdk.Client {
  _Client({required super.database}) : super('signed-out-link');

  String? account;

  @override
  String? get userID => account;
}
