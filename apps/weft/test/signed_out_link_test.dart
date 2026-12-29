import 'dart:async';
import 'dart:io';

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
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/first_sync.dart';
import 'package:weft/data/room_joiner.dart';
import 'package:weft/features/auth/first_start_screen.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/main.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

import 'support/first_start_parts.dart';
import 'support/sample_chats.dart';

const _question = 'Join this room?';
const _note = 'The link opens once you’re signed in.';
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

  Future<void> comes(WidgetTester tester, String uri) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('onIntent', {'type': 'link', 'url': uri}),
      ),
      (_) {},
    );
    await settle(tester);
  }

  String? selected(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(WeftApp)),
  ).read(selectedChatProvider);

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
}

class _Repository extends DemoChatRepository
    implements RoomJoiner, FirstSyncState {
  _Repository() : super(uploadTick: Duration.zero);

  /// What room links lead to, of the rooms the account is in.
  final Map<String, String> known = {};
  final List<String> lookedFor = [];
  final _again = StreamController<void>.broadcast();

  late final Chat anyChat = chatForRoom('!sofia_tg_room:example.org')!;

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
