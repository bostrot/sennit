import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/localisation.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/features/call/external_call.dart';
import 'package:weft/features/contact/native_app_link.dart';
import 'package:weft/services/contacts/save_to_phone.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import 'support/bridged_group.dart';

/// Whose chat the address book names, against accounts whose ids end like a
/// saved number. All ids and numbers are invented.

/// The one saved number, and the person behind the account that is not theirs.
const savedNumber = '+4930151555123';
const saved = 'Wrong Person';

const hidden = '@whatsapp_lid-184320151555123:example.org';
const hiddenPortal = '184320151555123@lid';
const hiddenRoom = '!dm-hidden:example.org';
const numbered = '@whatsapp_4930151555123:example.org';
const moving = 'Migrating to LIDs';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BridgedGroup account;
  late MatrixChatRepository repository;
  var open = false;

  setUp(() async => account = await BridgedGroup.open());
  tearDown(() async {
    if (open) await repository.dispose();
    open = false;
  });

  Future<void> start({IdentityStore? store}) async {
    repository = await account.repository(store: store);
    open = true;
    repository.setDeviceContacts(
      ContactBook.fromEntries([
        ContactEntry(
          name: saved,
          photoPath: '/wrong.jpg',
          numbers: const [savedNumber],
          birthday: '--03-14',
        ),
      ]),
    );
    repository.debugRebuild();
    await BridgedGroup.settle();
    await BridgedGroup.settle();
    repository.debugRebuild();
  }

  Chat chat() => repository.chatForRoom(hiddenRoom)!;
  NetworkHandle handle([String id = hidden]) =>
      repository.identityGraph.handleFor(id)!;

  void isNobodySaved(String name) {
    expect(chat().title, name);
    expect(repository.contactBirthdayFor(chat()), isNull);
    expect('${chat().avatarUrl}', isNot(contains('wrong')));
  }

  group('an account id that ends like a saved number:', () {
    for (final (what, id) in [
      ('a hidden WhatsApp id', hidden),
      ('one without its prefix', '@whatsapp_184320151555123:example.org'),
      ('a Telegram account', '@telegram_30151555123:example.org'),
      ('a Facebook account', '@messenger_100030151555123:example.org'),
      (
        'a Signal account',
        '@signal_abcdefab-cdef-4aba-8bcd-ef0151555123:example.org',
      ),
      ('a number of another country', '@whatsapp_4350151555123:example.org'),
    ]) {
      test('$what keeps its own name', () async {
        account.direct(hiddenRoom, id, 'Robin Sample');
        await start();
        isNobodySaved('Robin Sample');
      });
    }

    test('gives no number to call, open, search or save', () async {
      account.direct(hiddenRoom, hidden, 'Robin Sample (WA)');
      await start();
      expect(handle().phoneE164, isNull);
      expect(nativeAppLink(handle(), ownId: me), isNull);
      expect(
        PhoneContactDraft.fromHandles('Robin', [handle()], ownId: me).phones,
        isEmpty,
      );
      expect(
        externalCallRouteFor(
          lookupAppL10n(const Locale('en')),
          chat(),
          repository.identityGraph.contacts().single,
          ownId: me,
        ),
        isNull,
      );
    });

    test('does not make a stranger somebody known', () async {
      account.direct(hiddenRoom, hidden, 'Robin Sample (WA)');
      await start();
      expect(chat().isPendingRequest, isTrue);
    });
  });

  group('a hidden id whose number the bridge states', () {
    test('in the profile is that person', () async {
      account
        ..bridged(hiddenRoom, hidden, 'Robin Sample (WA)')
        ..identifiers[hidden] = ['tel:$savedNumber'];
      await start();
      expect(handle().phoneE164, savedNumber);
      expect(chat().title, saved);
    });

    test('in the id of the chat is that person', () async {
      final room = account.direct(hiddenRoom, hidden, 'Robin Sample (WA)');
      account.portal(room, 'whatsapp', '4930151555123@s.whatsapp.net');
      await start();
      expect(chat().title, saved);
    });

    test('by moving the chat over from it is that person', () async {
      final room = account.direct(hiddenRoom, hidden, 'Robin Sample (WA)');
      account
        ..portal(room, 'whatsapp', hiddenPortal)
        ..left(room, numbered, reason: moving);
      await start();
      expect(chat().title, saved);
    });

    test('only for somebody else is not that person', () async {
      final room = account.direct(hiddenRoom, hidden, 'Robin Sample (WA)');
      account
        ..portal(room, 'whatsapp', '120363000000000000@g.us')
        ..left(room, numbered, reason: moving);
      await start();
      isNobodySaved('Robin Sample');
    });

    test('by leaving for another reason is not that person', () async {
      final room = account.direct(hiddenRoom, hidden, 'Robin Sample (WA)');
      account
        ..portal(room, 'whatsapp', hiddenPortal)
        ..left(room, numbered);
      await start();
      isNobodySaved('Robin Sample');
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
      if (open) await repository.dispose();
      open = false;
      db.dispose();
    });

    NetworkHandle stored(String phone) => NetworkHandle(
      id: hidden,
      network: ChatNetwork.whatsapp,
      remoteId: 'lid-184320151555123',
      matrixUserId: hidden,
      roomId: hiddenRoom,
      displayName: 'Robin Sample',
      phoneE164: phone,
      unifiedContactId: 'contact_hidden',
    );

    test('a wrong number heals, a merge made by hand stays', () async {
      store
        ..upsertHandle(stored('+184320151555123'))
        ..upsertHandle(
          const NetworkHandle(
            id: maraSignal,
            network: ChatNetwork.signal,
            remoteId: '0a1b2c3d',
            matrixUserId: maraSignal,
            roomId: maraSignalRoom,
            displayName: 'Robin S.',
            unifiedContactId: 'contact_hidden',
          ),
        )
        ..saveDecision((
          pair: pairKey(hidden, maraSignal),
          verdict: MergeVerdict.merged.name,
          source: MergeDecisionSource.user.name,
          decidedAt: DateTime.utc(2026, 12),
        ));
      account
        ..direct(hiddenRoom, hidden, 'Robin Sample (WA)')
        ..direct(maraSignalRoom, maraSignal, 'Robin S. (Signal)');
      await start(store: store);

      isNobodySaved('Robin Sample');
      expect(chat().roomIds.toSet(), {hiddenRoom, maraSignalRoom});
      expect(repository.personFor(hidden)!.name, 'Robin Sample');
      final row = store.loadHandles().firstWhere((h) => h.id == hidden);
      expect(row.phoneE164, isNull);
    });

    test('a stated number is known before it is asked for again', () async {
      store.upsertHandle(stored(savedNumber));
      account.bridged(hiddenRoom, hidden, 'Robin Sample (WA)');
      await start(store: store);
      expect(chat().title, saved);
    });
  });

  test('an account found out in a group brings no wrong name along', () async {
    const own = '@robinsample:example.org';
    const standIn = '@signal_abcdefab-cdef-4aba-8bcd-ef0151555123:example.org';
    account
      ..direct(hiddenRoom, standIn, 'Robin Sample (Signal)')
      ..swap(own, standIn, name: 'Robin Sample (Signal)');
    final room = account.group({own: 'robinsample', jule: 'Jule (Signal)'});
    await account.say(room, r'$one', own, 'Hello');
    await start();
    await repository.membersOf(groupRoom);
    await BridgedGroup.settle();

    final graph = repository.identityGraph;
    expect(graph.contactIdForUser(own), graph.contactIdForUser(standIn));
    expect(repository.personFor(own)!.name, 'Robin Sample');
    expect('${repository.personFor(own)!.avatarUrl}', isNot(contains('wrong')));
    expect(room.membership, sdk.Membership.join);
  });
}
