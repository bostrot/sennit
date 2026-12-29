import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/bridge_endpoints.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/direct_peer.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/messenger_place_source.dart';
import 'package:weft/data/missing_media_source.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft/features/chat/media_gallery.dart';
import 'package:weft/features/chat/media_viewer.dart';
import 'package:weft/features/chat/message_actions_sheet.dart';
import 'package:weft/services/attachments/local_media_storage.dart';
import 'package:weft/services/attachments/media_store.dart';
import 'package:weft/services/attachments/media_windows.dart';
import 'package:weft/services/messenger_link/messenger_link.dart';
import 'package:weft/services/messenger_link/messenger_opener.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/attachment_fixtures.dart';
import 'support/bridged_group.dart';

/// "Open in Signal" on a picture the server no longer has. All people, ids and
/// numbers are invented.
class _Server extends StubChatRepository
    implements MissingMediaSource, MessengerPlaceSource {
  MediaAvailability found = MediaAvailability.missing;
  MessengerPlace? place = const MessengerPlace();
  int asked = 0;

  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) async => null;

  @override
  Future<MediaAvailability> probeMedia(String roomId, String eventId) async =>
      found;

  @override
  Future<MediaAvailability> useRecoveredMedia(
    String roomId,
    String eventId,
    String mxc,
  ) async => found;

  @override
  Future<MessengerPlace?> messengerPlaceOf(
    String roomId,
    String eventId,
  ) async {
    asked++;
    return place;
  }
}

class _Opener extends MessengerOpener {
  _Opener(this.reach);

  /// Null: the app is not installed.
  MessengerReach? reach;
  bool works = true;
  final opened = <MessengerRoute>[];

  @override
  Future<MessengerRoute?> find(
    ChatNetwork network,
    MessengerPlace place,
  ) async => switch (reach) {
    final reach? => MessengerRoute(
      network: network,
      links: [MessengerLink(reach, null)],
    ),
    null => null,
  };

  @override
  Future<bool> open(MessengerRoute route) async {
    opened.add(route);
    return works;
  }
}

class _NoFiles implements MediaFileStore {
  @override
  Future<File> stage(
    WeftMessage message, {
    required ChatRepository repository,
    void Function(int received)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool viaRepository = false,
  }) async => throw const MediaUnavailableException('gone');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoWindows implements MediaWindowLauncher {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

WeftMessage _photo({double? ratio}) => WeftMessage(
  eventId: r'$photo',
  roomId: '!room:example.org',
  network: ChatNetwork.signal,
  senderId: '@friend:example.org',
  senderName: 'Friend',
  timestamp: DateTime(2026, 6, 4, 12, 30),
  body: 'photo.jpg',
  kind: MessageKind.image,
  isOwn: false,
  mediaWidth: ratio == null ? null : (1000 * ratio).round(),
  mediaHeight: ratio == null ? null : 1000,
);

void main() {
  late _Server server;
  late _Opener opener;
  setUp(() {
    server = _Server();
    opener = _Opener(MessengerReach.chat);
  });

  Future<void> show(
    WidgetTester tester,
    Widget child, {
    Locale locale = const Locale('en'),
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(server),
          mediaAutoDownloadProvider.overrideWithValue(true),
          bridgeEndpointsProvider.overrideWith((ref) async => const {}),
          messengerOpenerProvider.overrideWithValue(opener),
          mediaFileStoreProvider.overrideWithValue(_NoFiles()),
          mediaWindowsProvider.overrideWithValue(
            MediaWindows(_NoWindows(), supported: false),
          ),
        ],
        child: MaterialApp(
          theme: WeftTheme.build(),
          locale: locale,
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(body: Center(child: child)),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Widget bubble({double? ratio, Key? key}) => MediaAttachment(
    key: key,
    message: _photo(ratio: ratio),
    own: false,
  );

  testWidgets('only a tap opens the messenger', (tester) async {
    await show(tester, bubble());
    expect(find.text('No longer on the server'), findsOneWidget);
    expect(find.textContaining('Opens the chat\nSent Jun 4, 2026'), findsOne);
    expect(opener.opened, isEmpty);

    await tester.tap(find.text('No longer on the server'));
    await tester.pump();
    expect(opener.opened, isEmpty, reason: 'only the button does');

    await tester.tap(find.text('Open in Signal'));
    await tester.pump();
    expect(opener.opened.single.network, ChatNetwork.signal);
  });

  testWidgets('says how close it gets', (tester) async {
    for (final (reach, line) in [
      (MessengerReach.message, null),
      (MessengerReach.chat, 'Opens the chat'),
      (MessengerReach.app, 'Opens only the app'),
    ]) {
      opener.reach = reach;
      await show(tester, bubble(key: ValueKey(reach)));
      await tester.pumpWidget(const SizedBox());
      await show(tester, bubble(key: ValueKey(reach)));
      expect(find.text('Open in Signal'), findsOneWidget);
      expect(
        find.textContaining('Sent Jun 4, 2026'),
        line == null ? findsNothing : findsOneWidget,
      );
      if (line != null) expect(find.textContaining(line), findsOneWidget);
    }
  });

  testWidgets('no button without a way, or for a picture that is there', (
    tester,
  ) async {
    opener.reach = null;
    await show(tester, bubble());
    expect(find.text('No longer on the server'), findsOneWidget);
    expect(find.textContaining('Open'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    opener.reach = MessengerReach.chat;
    server.place = null;
    await show(tester, bubble());
    expect(find.textContaining('Open'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    server
      ..place = const MessengerPlace()
      ..found = MediaAvailability.unknown
      ..asked = 0;
    await show(tester, bubble());
    expect(find.textContaining('Open'), findsNothing);
    expect(server.asked, 0, reason: 'nobody looks before it is missing');
  });

  testWidgets('says when nothing opened', (tester) async {
    opener.works = false;
    await show(tester, bubble());
    await tester.tap(find.text('Open in Signal'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Could not open Signal'), findsOneWidget);
  });

  testWidgets('a screen reader gets the line and the action', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, bubble());
    final node = tester.getSemantics(
      find.bySemanticsLabel(RegExp('No longer on the server.*Opens the chat')),
    );
    final id = node.getSemanticsData().customSemanticsActionIds!.single;
    expect(CustomSemanticsAction.getAction(id)!.label, 'Open in Signal');
    tester.semantics.customAction(
      find.semantics.byLabel(RegExp('No longer on the server')),
      const CustomSemanticsAction(label: 'Open in Signal'),
    );
    await tester.pump();
    expect(opener.opened, hasLength(1));
    semantics.dispose();
  });

  testWidgets('fits every language, shape and large text', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final locale in AppL10n.supportedLocales) {
      for (final ratio in [3.0, 1.5, 0.6]) {
        await tester.pumpWidget(const SizedBox());
        await show(tester, bubble(ratio: ratio), locale: locale);
        expect(tester.takeException(), isNull, reason: '$locale $ratio');
        final button = find.byKey(const ValueKey('open-in-messenger'));
        expect(tester.getSize(button).height, greaterThanOrEqualTo(40));
        await tester.tap(button);
      }
    }
    expect(opener.opened, hasLength(AppL10n.supportedLocales.length * 3));
  });

  testWidgets('a large album tile has the button, a small one does not', (
    tester,
  ) async {
    for (final (size, found) in [
      (220.0, findsOneWidget),
      (100.0, findsNothing),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await show(
        tester,
        MediaTile(message: _photo(), label: 'Photo 1 of 4', size: size),
      );
      expect(find.text('Open in Signal'), found, reason: '$size');
    }
  });

  testWidgets('the full-screen viewer has the same button', (tester) async {
    await show(tester, MediaViewer(items: [_photo()], initialIndex: 0));
    expect(find.textContaining('Opens the chat\nSent Jun 4, 2026'), findsOne);
    expect(opener.opened, isEmpty);
    await tester.tap(find.text('Open in Signal'));
    await tester.pump();
    expect(opener.opened.single.network, ChatNetwork.signal);

    await tester.pumpWidget(const SizedBox());
    opener.reach = null;
    await show(tester, MediaViewer(items: [_photo()], initialIndex: 0));
    expect(find.text('Open in Signal'), findsNothing);
  });

  testWidgets('the menu of a message has the same entry', (tester) async {
    MessageActionChoice? choice;
    Future<void> menu(MessengerRoute? route) async {
      await show(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () async => choice = await showMessageActionsSheet(
              context,
              message: _photo(),
              messenger: route,
            ),
            child: const Text('menu'),
          ),
        ),
      );
      await tester.tap(find.text('menu'));
      await tester.pumpAndSettle();
    }

    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await menu(null);
    expect(find.text('Open in Signal'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await menu(await opener.find(ChatNetwork.signal, const MessengerPlace()));
    expect(find.textContaining('Opens the chat'), findsOneWidget);
    await tester.tap(find.text('Open in Signal'));
    await tester.pumpAndSettle();
    expect(choice!.action, MessageAction.openInMessenger);
  });

  group('where a message is', () {
    const signalId = '0a1b2c3d-0000-4000-8000-00000000abcd';

    Future<(BridgedGroup, MatrixChatRepository)> open() async {
      final account = await BridgedGroup.open();
      final repository = await account.repository();
      return (account, repository);
    }

    test('a Signal number comes from the profile, not from the id', () async {
      final (account, repository) = await open();
      final room = account.direct(maraSignalRoom, maraSignal, 'Mara');
      account
        ..portal(room, 'signal', signalId)
        ..identifiers[maraSignal] = ['signal:mara.01', 'tel:+4915100012345'];
      final place = await repository.messengerPlaceOf(room.id, r'$none');
      expect(place!.chatId, signalId);
      expect(place.phone, '+4915100012345');
    });

    test('two numbers, or none, are no number', () async {
      for (final known in [
        ['tel:+4915100012345', 'tel:+4915100067890'],
        <String>[],
      ]) {
        final (account, repository) = await open();
        final room = account.direct(maraSignalRoom, maraSignal, 'Mara');
        account
          ..portal(room, 'signal', signalId)
          ..identifiers[maraSignal] = known;
        final place = await repository.messengerPlaceOf(room.id, r'$none');
        expect(place!.phone, isNull);
      }
    });

    test('a WhatsApp number comes from the chat', () async {
      final (account, repository) = await open();
      final room = account.direct(maraWhatsAppRoom, maraWhatsApp, 'Mara');
      account.portal(room, 'whatsapp', '4915100012345@s.whatsapp.net');
      final place = await repository.messengerPlaceOf(room.id, r'$none');
      expect(place!.phone, '+4915100012345');
    });

    test('a group has no number', () async {
      final (account, repository) = await open();
      final room = account.group({maraSignal: 'Mara', tilman: 'Tilman'});
      account
        ..portal(room, 'signal', 'group')
        ..identifiers[maraSignal] = ['tel:+4915100012345'];
      final place = await repository.messengerPlaceOf(room.id, r'$none');
      expect(place!.phone, isNull);
    });

    test('what somebody else wrote is no place', () async {
      for (final poser in [
        '@mallory:example.org',
        maraMatrix,
        me,
        '@wabot:example.org',
        '@whatsapp-bot:example.org',
        '@signalbot:example.org',
        '@whatsappbot:elsewhere.example',
        '@whatsapp_4915100012345:elsewhere.example',
      ]) {
        final (account, repository) = await open();
        final room = account.direct(maraWhatsAppRoom, maraWhatsApp, 'Mara');
        account.portal(
          room,
          'whatsapp',
          '4915100099999@s.whatsapp.net',
          sender: poser,
        );
        final place = await repository.messengerPlaceOf(room.id, r'$none');
        expect(place, isNull, reason: poser);
        expect(phoneOfPortal(room), isNull, reason: poser);
      }
    });

    test("the bridge's entry counts beside a false one", () async {
      final (account, repository) = await open();
      final room = account.direct(maraWhatsAppRoom, maraWhatsApp, 'Mara');
      room.setState(
        sdk.Event(
          type: 'm.bridge',
          stateKey: 'false',
          content: {
            'bridgebot': '@whatsappbot:example.org',
            'protocol': {'id': 'whatsapp'},
            'channel': {'id': '4915100099999@s.whatsapp.net'},
          },
          eventId: r'$false',
          senderId: '@mallory:example.org',
          originServerTs: DateTime(2026, 11, 1),
          room: room,
        ),
      );
      account.portal(room, 'whatsapp', '4915100012345@s.whatsapp.net');
      final place = await repository.messengerPlaceOf(room.id, r'$none');
      expect(place!.phone, '+4915100012345');
      expect(place.chatId, '4915100012345@s.whatsapp.net');
    });

    /// The rooms as they are now, and as they are after a restart.
    Future<List<sdk.Room>> nowAndLater(sdk.Client client, String roomId) async {
      final stored = (await client.database.getRoomList(
        client,
      )).singleWhere((room) => room.id == roomId);
      await stored.postLoad();
      return [client.getRoomById(roomId)!, stored];
    }

    Map<String, Object?> member(String userId, String membership) => {
      'type': 'm.room.member',
      'state_key': userId,
      'sender': userId,
      'content': {'membership': membership},
    };

    Map<String, Object?> entry(ChatNetwork network, String chatId) => {
      'type': 'm.bridge',
      'state_key': 'entry',
      'sender': '@${network.id}bot:example.org',
      'content': {
        'bridgebot': '@${network.id}bot:example.org',
        'protocol': {'id': network.id},
        'channel': {'id': chatId},
      },
    };

    Map<String, Object?> kept(Map<String, Object?> event) => {
      ...event,
      'event_id': '\$${event['type']}-${event['state_key']}',
      'origin_server_ts': 1764000000000,
    };

    for (final (network, chatId) in [
      (ChatNetwork.whatsapp, '4915100099999@s.whatsapp.net'),
      (ChatNetwork.telegram, 'user:87654321'),
      (ChatNetwork.instagram, '17800000000000001'),
    ]) {
      const roomId = '!lure:example.org';
      final peer = '@${network.id}_4915100099999:example.org';

      test('an entry from an invitation is no place, '
          'also after joining (${network.name})', () async {
        final (account, repository) = await open();
        final client = account.client;
        await client.handleSync(
          sdk.SyncUpdate.fromJson({
            'next_batch': '1',
            'rooms': {
              'invite': {
                roomId: {
                  'invite_state': {
                    'events': [
                      member(me, 'invite'),
                      // One claims an event id, which must not help it.
                      kept(entry(network, chatId)),
                      {...entry(network, chatId), 'state_key': 'second'},
                    ],
                  },
                },
              },
            },
          }),
        );
        await client.handleSync(
          sdk.SyncUpdate.fromJson({
            'next_batch': '2',
            'rooms': {
              'join': {
                roomId: {
                  'state': {
                    'events': [
                      kept(member(me, 'join')),
                      kept(member(peer, 'join')),
                    ],
                  },
                },
              },
            },
          }),
        );
        for (final room in await nowAndLater(client, roomId)) {
          expect(room.membership, sdk.Membership.join);
          expect(room.states['m.bridge'], hasLength(2), reason: 'still there');
          expect(portalOf(room, network), isNull);
          expect(phoneOfPortal(room), isNull);
          client.rooms
            ..clear()
            ..add(room);
          expect(await repository.messengerPlaceOf(roomId, r'$none'), isNull);
        }
      });

      test('the entry in the room itself is one, '
          'also after a restart (${network.name})', () async {
        final (account, _) = await open();
        await account.client.handleSync(
          sdk.SyncUpdate.fromJson({
            'next_batch': '1',
            'rooms': {
              'join': {
                roomId: {
                  'state': {
                    'events': [
                      kept(member(me, 'join')),
                      kept(entry(network, chatId)),
                    ],
                  },
                },
              },
            },
          }),
        );
        for (final room in await nowAndLater(account.client, roomId)) {
          expect(portalOf(room, network)?.chatId, chatId);
        }
      });
    }

    test('some bridges write as the person they stand in for', () async {
      final (account, repository) = await open();
      final room = account.direct(maraWhatsAppRoom, maraWhatsApp, 'Mara');
      account.portal(
        room,
        'whatsapp',
        '4915100012345@s.whatsapp.net',
        sender: maraWhatsApp,
      );
      final place = await repository.messengerPlaceOf(room.id, r'$none');
      expect(place!.phone, '+4915100012345');
    });

    test('a number only comes from a stand-in of the bridge', () async {
      for (final peer in [
        '@4915100099999:example.org',
        '@whatsapp_4915100099999:elsewhere.example',
      ]) {
        final (account, repository) = await open();
        final room = account.direct(maraWhatsAppRoom, peer, 'Mara');
        account
          ..portal(room, 'whatsapp', '1234567@lid')
          ..identifiers[peer] = ['tel:+4915100099999'];
        final place = await repository.messengerPlaceOf(room.id, r'$none');
        expect(place!.phone, isNull, reason: peer);
      }
    });

    test('one bridge can serve two messengers', () {
      for (final network in [ChatNetwork.messenger, ChatNetwork.instagram]) {
        expect(
          isBridgeAccount('@metabot:example.org', network, ownId: me),
          isTrue,
        );
      }
      expect(
        isBridgeAccount('@metabot:example.org', ChatNetwork.signal, ownId: me),
        isFalse,
      );
      expect(
        isBridgeAccount(
          '@signalbot:example.org',
          ChatNetwork.signal,
          ownId: null,
        ),
        isFalse,
      );
    });

    test("the message's own address and file are passed on", () async {
      final (account, repository) = await open();
      final room = account.direct(maraSignalRoom, maraSignal, 'Mara');
      account.portal(room, 'signal', signalId);
      await account.arrive(room, r'$photo', maraSignal, {
        'msgtype': 'm.image',
        'body': 'photo.jpg',
        'url': 'mxc://example.org/old',
        'external_url': 'https://t.me/c/1/2',
      });
      final place = await repository.messengerPlaceOf(room.id, r'$photo');
      expect(place!.messageUrl, 'https://t.me/c/1/2');
      expect(place.mediaUri, 'mxc://example.org/old');
    });

    test('a room that is not there has no place', () async {
      final (_, repository) = await open();
      expect(
        await repository.messengerPlaceOf('!none:example.org', r'$none'),
        isNull,
      );
    });
  });
}
