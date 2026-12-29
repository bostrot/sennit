import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import 'support/bridged_group.dart';

/// Somebody in a Signal group with their own Matrix account, which nobody has
/// merged with anything: Tom, whom the user knows from elsewhere.
const tomMatrix = '@tomexample:example.org';
const tomSignal = '@signal_70b1e2c3:example.org';
const tomWhatsApp = '@whatsapp_4915100098765:example.org';
const adaMatrix = '@adasample:example.org';
const tomSignalRoom = '!dm-tom-signal:example.org';
const tomWhatsAppRoom = '!dm-tom-whatsapp:example.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BridgedGroup account;
  late MatrixChatRepository repository;

  setUp(() async => account = await BridgedGroup.open());
  tearDown(() => repository.dispose());

  Future<void> openGroup({String? name = 'tomexample'}) async {
    final room = account.group({tomMatrix: name, jule: 'Jule (Signal)'});
    await account.say(room, r'$one', tomMatrix, 'Who brings the ladder?');
  }

  Future<void> start({IdentityStore? store}) async {
    repository = await account.repository(store: store);
    await BridgedGroup.settle();
    repository.debugRebuild();
  }

  Future<List<String>> members() async {
    final list = await repository.membersOf(groupRoom);
    await BridgedGroup.settle();
    return [
      for (final m in await repository.membersOf(groupRoom)) m.displayName,
    ]..length = list.length;
  }

  Future<String> sender() async {
    final timeline = await repository.timelineFor(groupRoom);
    var view = timeline.view();
    while (view.messages.every((m) => m.eventId != r'$one') &&
        timeline.hasMoreHistory) {
      view = await timeline.loadMoreUntilVisibleGrowth();
    }
    return view.messages.firstWhere((m) => m.eventId == r'$one').senderName;
  }

  Set<String> contactOf(String userId) {
    final graph = repository.identityGraph;
    final contact = graph.contactIdForUser(userId);
    return {
      if (contact != null)
        for (final h in graph.handlesInContact(contact)) h.id,
    };
  }

  test('merged without their own account: it joins the contact', () async {
    account
      ..bridged(tomSignalRoom, tomSignal, 'Tom Example (Signal)')
      ..swap(tomMatrix, tomSignal, name: 'Tom Example (Signal)');
    final signal = account.client.getRoomById(tomSignalRoom)!;
    final whatsApp = account.direct(
      tomWhatsAppRoom,
      tomWhatsApp,
      'Tom Example (WA)',
      picture: 'mxc://example.org/tom',
    );
    account.portal(whatsApp, 'whatsapp', '4915100098765@s.whatsapp.net');
    // Written to before, so neither is a message request.
    await account.say(signal, r'$signal', me, 'Hello');
    await account.say(whatsApp, r'$whatsapp', me, 'Hello');
    await openGroup();
    await start(store: BridgedGroup.mergedBefore(tomSignal, tomWhatsApp));

    expect(contactOf(tomMatrix), {tomMatrix, tomSignal, tomWhatsApp});
    expect(await members(), contains('Tom Example'));
    expect(await sender(), 'Tom Example');
    expect(
      repository.avatarUrlFor(tomMatrix, roomId: groupRoom),
      contains('tom'),
    );
    expect(repository.chatForRoom(tomSignalRoom)!.roomIds.toSet(), {
      tomSignalRoom,
      tomWhatsAppRoom,
    });
  });

  test('only the bridge on the own server says whose account it is', () async {
    const elsewhere = '@signalbot:elsewhere.example';
    account
      ..direct(tomSignalRoom, tomSignal, 'Tom Example (Signal)')
      ..swap(tomMatrix, tomSignal, name: 'Tom Example (Signal)');
    for (final change in account.memberHistory) {
      if (change['sender'] == signalBot) change['sender'] = elsewhere;
    }
    final room = account.group({tomMatrix: null, jule: 'Jule (Signal)'});
    room.setState(
      sdk.Event(
        type: 'm.bridge',
        stateKey: 'signal',
        content: const {
          'bridgebot': elsewhere,
          'protocol': {'id': 'signal'},
        },
        eventId: r'$bridge',
        senderId: elsewhere,
        originServerTs: DateTime(2026, 11),
        room: room,
      ),
    );
    await start();
    await repository.membersOf(groupRoom);
    await BridgedGroup.settle();
    expect(contactOf(tomMatrix), isNot(contains(tomSignal)));
  });

  test('what a group said stays, also with a chat of their own', () async {
    account
      ..bridged(tomSignalRoom, tomSignal, 'Tom Example (Signal)')
      ..direct('!dm-tom:example.org', tomMatrix, 'Tom Example')
      ..swap(tomMatrix, tomSignal, name: 'Tom Example (Signal)');
    await openGroup();
    await start();
    expect(contactOf(tomMatrix), {tomMatrix, tomSignal});
    expect(
      repository.identityGraph.decisions.single.source,
      MergeDecisionSource.bridge,
    );
    repository
      ..debugRebuild()
      ..debugRebuild();
    expect(contactOf(tomMatrix), {tomMatrix, tomSignal});
  });

  test('only a chat on Signal: the chat gives the name', () async {
    account
      ..direct(tomSignalRoom, tomSignal, 'Tom Example (Signal)')
      ..swap(tomMatrix, tomSignal, name: 'Tom Example (Signal)');
    await openGroup();
    await start();

    expect(contactOf(tomMatrix), {tomMatrix, tomSignal});
    expect(await members(), contains('Tom Example'));
    expect(await sender(), 'Tom Example');
    // Still the chat it was, not a merged one.
    expect(repository.chatForRoom(tomSignalRoom)!.id, tomSignalRoom);
  });

  test('no chat with them at all: the name the group had for them', () async {
    account.swap(tomMatrix, tomSignal, name: 'Tom Example (Signal)');
    await openGroup();
    await start();
    expect(await members(), contains('Tom Example'));
    expect(await sender(), 'Tom Example');
  });

  test('knowing whose account it is accepts no message request', () async {
    final room = account.direct(tomSignalRoom, tomSignal, 'Tom (Signal)');
    account.swap(tomMatrix, tomSignal);
    await openGroup();
    await start();
    expect(contactOf(tomMatrix), hasLength(2));
    final before = repository.chatForRoom(room.id)!.isPendingRequest;
    await repository.unmergeHandle(tomMatrix);
    expect(repository.chatForRoom(room.id)!.isPendingRequest, before);
  });

  group('no exchange to go by:', () {
    test('a chat with the same name is not enough', () async {
      account.direct(tomWhatsAppRoom, tomWhatsApp, 'Tomexample (WA)');
      await openGroup();
      await start();
      expect(contactOf(tomMatrix), isEmpty);
      expect(repository.personFor(tomMatrix), isNull);
    });

    test('two accounts in one exchange stay apart', () async {
      account
        ..direct(tomSignalRoom, tomSignal, 'Tom Example (Signal)')
        ..swap(tomMatrix, tomSignal)
        ..swap(adaMatrix, null, after: const Duration(hours: 1, seconds: 1));
      await openGroup();
      await start();
      expect(repository.personFor(tomMatrix), isNull);
    });

    test('the account name is written like a name', () async {
      await openGroup();
      await start();
      expect(await members(), contains('Tomexample'));
      expect(await sender(), 'Tomexample');
    });

    test('the profile has a better name than the group', () async {
      account.profiles[tomMatrix] = 'Tom E.';
      await openGroup(name: null);
      await start();
      expect(await members(), contains('Tom E.'));
      expect(await sender(), 'Tom E.');
    });

    test('the user says who it is, and can take it back', () async {
      account.direct(tomWhatsAppRoom, tomWhatsApp, 'Tom Example (WA)');
      await openGroup();
      await start();
      expect(await sender(), 'Tomexample');

      await repository.mergeHandles(tomWhatsApp, tomMatrix);
      expect(await members(), contains('Tom Example'));
      expect(await sender(), 'Tom Example');

      await repository.unmergeHandle(tomMatrix);
      expect(await members(), contains('Tomexample'));
      expect(await sender(), 'Tomexample');
    });
  });

  group('kept in the database:', () {
    late WeftDatabase db;
    late IdentityStore store;
    setUp(() {
      db = WeftDatabase.openAt(':memory:');
      store = IdentityStore(db);
    });
    tearDown(() async {
      await repository.dispose();
      db.dispose();
    });

    test('separating them is final', () async {
      account
        ..direct(tomSignalRoom, tomSignal, 'Tom Example (Signal)')
        ..swap(tomMatrix, tomSignal);
      await openGroup();
      await start(store: store);
      expect(contactOf(tomMatrix), hasLength(2));
      await repository.unmergeHandle(tomMatrix);
      await repository.dispose();

      await start(store: store);
      expect(account.historyReads, 2);
      expect(repository.personFor(tomMatrix), isNull);
    });

    test('a known account is not looked up again', () async {
      account
        ..direct(tomSignalRoom, tomSignal, 'Tom Example (Signal)')
        ..swap(tomMatrix, tomSignal);
      await openGroup();
      await start(store: store);
      await repository.dispose();
      await start(store: store);
      expect(account.historyReads, 1);
      expect(await sender(), 'Tom Example');
    });

    test('a choice made on another device names them here', () async {
      account.direct(tomWhatsAppRoom, tomWhatsApp, 'Tom Example (WA)');
      await openGroup();
      await start(store: store);
      expect(await sender(), 'Tomexample');
      store.saveDecision((
        pair: pairKey(tomWhatsApp, tomMatrix),
        verdict: MergeVerdict.merged.name,
        source: MergeDecisionSource.user.name,
        decidedAt: DateTime(2026, 12, 26),
      ));
      repository.reloadSyncedPreferences();
      expect(repository.personFor(tomMatrix)?.name, 'Tom Example');
      expect(await sender(), 'Tom Example');
    });
  });
}
