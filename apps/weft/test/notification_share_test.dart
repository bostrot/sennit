import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/lost_sign_in_providers.dart';
import 'package:weft/services/notifications/notification_share.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';

class _FakeGateway implements NotificationShareGateway {
  final calls = <String>[];
  String? directory;
  String? keys;
  bool accept = true;

  @override
  Future<bool> setSession({
    required String homeserver,
    required String userId,
    required String accessToken,
  }) async {
    calls.add('session $userId $accessToken');
    return accept;
  }

  @override
  Future<bool> setDirectory(String json) async {
    calls.add('directory');
    directory = json;
    return accept;
  }

  @override
  Future<bool> setKeys(String json) async {
    calls.add('keys');
    keys = json;
    return accept;
  }

  @override
  Future<void> clear() async => calls.add('clear');
}

const _anna = Chat(
  id: 'merged:anna',
  title: 'Anna',
  avatarUrl: 'https://hs.example/_matrix/client/v1/media/thumbnail/x/anna',
  sources: [
    ChatSource(roomId: '!wa:hs', network: ChatNetwork.whatsapp),
    ChatSource(roomId: '!sig:hs', network: ChatNetwork.signal),
  ],
);

const _climbing = Chat(
  id: '!climb:hs',
  title: 'Climbing',
  isGroup: true,
  sources: [ChatSource(roomId: '!climb:hs', network: ChatNetwork.matrix)],
);

void main() {
  group('notificationShareDirectory', () {
    final now = DateTime.utc(2026, 12, 23, 12);

    Map<String, Object?> directoryUnder(NotificationPolicy policy) =>
        notificationShareDirectory(
          chats: [_anna, _climbing],
          showPreviews: true,
          words: WeftNotifyStrings.english,
          muteFor: (chat, source) => DeviceMute.of(
            chatId: chat.id,
            network: source.network,
            policy: policy,
            now: now,
          ),
          ownNames: () => {'Mia', '@me:hs'},
        );
    test('merged contacts are listed by account', () {
      const mara = KnownPerson(
        contactId: 'c',
        name: 'Mara',
        avatarUrl: 'https://hs/mara',
      );
      Map<String, Object?> listing(Map<String, KnownPerson> people) =>
          notificationShareDirectory(
            chats: [_climbing],
            showPreviews: true,
            words: WeftNotifyStrings.english,
            people: people,
          );
      expect(listing({'@mara:hs': mara})['people'], {
        '@mara:hs': {'name': 'Mara', 'avatar': 'https://hs/mara'},
      });
      expect(listing(const {}), isNot(contains('people')));
    });

    Object? muteOf(Map<String, Object?> directory, String roomId) =>
        ((directory['rooms']! as Map)[roomId] as Map)['mute'];

    test('lists the bridge bots with the words for a lost sign-in', () {
      expect(directoryUnder(NotificationPolicy()).containsKey('bots'), isFalse);
      final directory = notificationShareDirectory(
        chats: const [],
        showPreviews: true,
        words: WeftNotifyStrings.english,
        bots: shareBots(
          const {
            '@whatsappbot:hs': ChatNetwork.whatsapp,
            '@signalbot:hs': ChatNetwork.signal,
          },
          losses: null,
          policy: NotificationPolicy(
            disabledNetworks: const {ChatNetwork.signal},
          ),
        ),
      );
      final bots = directory['bots']! as Map;
      expect(bots['@whatsappbot:hs'], {
        'network': 'whatsapp',
        'title': 'WhatsApp is signed out',
        'body': 'Sign in again to keep getting messages.',
        // U+FFFC is what `WeftNotificationShare.Bot` looks for.
        'bodyAccount': '\uFFFC · Sign in again to keep getting messages.',
        'awayTitle': 'Open WhatsApp once',
        'awayBody': _awayBody,
        'awayBodyAccount': '\uFFFC · $_awayBody',
        'accounts': <String>[],
      });
      expect((bots['@signalbot:hs'] as Map)['off'], isTrue);
    });

    test('says nothing of mutes while there are none', () {
      final directory = directoryUnder(NotificationPolicy());
      expect(muteOf(directory, '!climb:hs'), isNull);
      expect(directory.containsKey('names'), isFalse);
    });

    // The homeserver pushes for these, and the extension shows whatever it
    // is not told to keep quiet.
    test('tells the extension of a mute with an end, for every leg', () {
      final until = now.add(const Duration(hours: 1));
      final directory = directoryUnder(
        NotificationPolicy().muteChat('merged:anna', until: until),
      );
      final mute = {'until': until.millisecondsSinceEpoch, 'mentions': true};
      expect(muteOf(directory, '!wa:hs'), mute);
      expect(muteOf(directory, '!sig:hs'), mute);
      expect(muteOf(directory, '!climb:hs'), isNull);
      expect(directory['names'], ['@me:hs', 'Mia']);
    });

    test('a muted network is a mute for its leg alone', () {
      final directory = directoryUnder(
        NotificationPolicy(
          mutedNetworks: const {ChatNetwork.whatsapp},
          mentionsBypassMute: false,
        ),
      );
      expect(muteOf(directory, '!wa:hs'), {'muted': true, 'mentions': false});
      expect(muteOf(directory, '!sig:hs'), isNull);
      // No mention gets through, so nobody needs the names.
      expect(directory.containsKey('names'), isFalse);
    });
    test('names the sound a chat plays, for the extension to play', () {
      final directory = notificationShareDirectory(
        chats: [_anna, _climbing],
        showPreviews: true,
        words: WeftNotifyStrings.english,
        soundFor: (chatId) =>
            chatId == 'merged:anna' ? 'bell-1a2b3c4d.wav' : null,
      );
      final rooms = directory['rooms']! as Map;
      // Every leg of the chat, as the extension looks rooms up.
      expect((rooms['!wa:hs'] as Map)['sound'], 'bell-1a2b3c4d.wav');
      expect((rooms['!sig:hs'] as Map)['sound'], 'bell-1a2b3c4d.wav');
      expect((rooms['!climb:hs'] as Map).containsKey('sound'), isFalse);
    });

    test('marks an archived chat quiet, when archived chats stay put', () {
      Map<String, Object?> room({required bool quietArchived}) =>
          ((notificationShareDirectory(
                        chats: [_climbing.copyWith(archived: true), _anna],
                        showPreviews: true,
                        words: WeftNotifyStrings.english,
                        quietArchived: quietArchived,
                      )['rooms']!
                      as Map)['!climb:hs']
                  as Map)
              .cast();

      expect(room(quietArchived: true)['quiet'], isTrue);
      expect(room(quietArchived: false).containsKey('quiet'), isFalse);
      final others =
          notificationShareDirectory(
                chats: [_anna],
                showPreviews: true,
                words: WeftNotifyStrings.english,
                quietArchived: true,
              )['rooms']!
              as Map;
      expect((others['!wa:hs'] as Map).containsKey('quiet'), isFalse);
    });

    test('lists every leg under its chat, as the extension decodes it', () {
      final directory = notificationShareDirectory(
        chats: [_anna, _climbing],
        showPreviews: false,
        words: WeftNotifyStrings.english,
      );
      // The field names are `WeftNotificationShare.Directory`'s, in
      // ios/NotificationService/Core/NotificationShare.swift.
      expect(directory['showPreviews'], false);
      final rooms = directory['rooms']! as Map;
      expect(rooms['!wa:hs'], {
        'chat': 'merged:anna',
        'title': 'Anna',
        'avatar': _anna.avatarUrl,
        'group': false,
      });
      expect(rooms['!sig:hs'], rooms['!wa:hs']);
      expect(rooms['!climb:hs'], {
        'chat': '!climb:hs',
        'title': 'Climbing',
        'group': true,
      });
      final labels = directory['labels']! as Map;
      expect(labels.keys, {
        'hiddenPreview',
        'image',
        'video',
        'audio',
        'voice',
        'file',
        'location',
        'sticker',
        'poll',
      });
      expect(labels['hiddenPreview'], WeftNotifyStrings.english.hiddenPreview);
      expect(
        labels['image'],
        WeftNotifyStrings.english.messageKind(MessageKind.image),
      );
    });
  });

  group('NotificationShareWriter', () {
    late _FakeGateway gateway;
    late List<Set<String>> exports;
    late NotificationShareWriter writer;

    setUp(() {
      gateway = _FakeGateway();
      exports = [];
      writer = NotificationShareWriter(
        gateway: gateway,
        keyInterval: Duration.zero,
        exportKeys: (rooms, previous) async {
          exports.add(rooms);
          return {'s1': const PushRoomKey(roomId: '!wa:hs', export: 'AQ')};
        },
      );
    });

    Future<void> refresh({bool showPreviews = true}) => writer.refresh(
      chats: const [_anna, _climbing],
      showPreviews: showPreviews,
      words: WeftNotifyStrings.english,
    );

    test('writes nothing before there is a session', () async {
      await refresh();
      expect(gateway.calls, isEmpty);
    });

    test(
      'writes the directory and the keys once, and again on change',
      () async {
        await writer.setSession(
          homeserver: 'https://hs',
          userId: '@me:hs',
          accessToken: 't1',
        );
        await refresh();
        await pumpEventQueue();
        await refresh();
        await pumpEventQueue();
        expect(gateway.calls, ['session @me:hs t1', 'directory', 'keys']);
        expect(exports.last, {'!wa:hs', '!sig:hs', '!climb:hs'});
        expect(jsonDecode(gateway.keys!), {
          'keys': {
            's1': {'room': '!wa:hs', 'key': 'AQ'},
          },
        });

        await refresh(showPreviews: false);
        expect(gateway.calls.last, 'directory');
        expect(jsonDecode(gateway.directory!)['showPreviews'], false);
      },
    );

    test('a new token is written; a new account rewrites the files', () async {
      await writer.setSession(
        homeserver: 'https://hs',
        userId: '@me:hs',
        accessToken: 't1',
      );
      await refresh();
      await pumpEventQueue();
      gateway.calls.clear();

      await writer.setSession(
        homeserver: 'https://hs',
        userId: '@me:hs',
        accessToken: 't2',
      );
      await refresh();
      await pumpEventQueue();
      expect(gateway.calls, ['session @me:hs t2']);

      await writer.setSession(
        homeserver: 'https://hs',
        userId: '@other:hs',
        accessToken: 't3',
      );
      await refresh();
      await pumpEventQueue();
      expect(gateway.calls, [
        'session @me:hs t2',
        'session @other:hs t3',
        'directory',
        'keys',
      ]);
    });

    test('a refused session writes nothing after it', () async {
      gateway.accept = false;
      await writer.setSession(
        homeserver: 'https://hs',
        userId: '@me:hs',
        accessToken: 't1',
      );
      await refresh();
      await pumpEventQueue();
      expect(gateway.calls, ['session @me:hs t1']);
    });

    test('clear empties the extension and forgets what it held', () async {
      await writer.setSession(
        homeserver: 'https://hs',
        userId: '@me:hs',
        accessToken: 't1',
      );
      await refresh();
      await pumpEventQueue();
      await writer.clear();
      expect(gateway.calls.last, 'clear');

      gateway.calls.clear();
      await refresh();
      expect(gateway.calls, isEmpty, reason: 'no session after sign-out');
    });
  });
}

const _awayBody =
    'Your phone hasn’t been online in WhatsApp for more than 12 days. If the '
    'app stays closed, WhatsApp soon signs Sennit out.';
