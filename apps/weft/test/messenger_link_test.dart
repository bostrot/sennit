import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft/services/messenger_link/messenger_link.dart';
import 'package:weft/services/messenger_link/messenger_opener.dart';
import 'package:weft/services/notifications/call_apps.dart';
import 'package:weft_domain/weft_domain.dart';

/// The links into each messenger, and what is done with them. Every id and
/// number is invented.
const _android = MessengerPlatform.android;
const _iphone = MessengerPlatform.iphone;
const _desktop = MessengerPlatform.desktop;

const _phone = '+4915550001234';
const _signalPerson = '0a1b2c3d-0000-4000-8000-00000000abcd';
const _discordChat = '400000000000000001';
const _discordServer = '500000000000000002';
const _linkedInChat =
    'urn:li:msg_conversation:(urn:li:fsd_profile:ACoAAExample_-1,2-abc+/d==)';

/// The address the Discord bridge gives a file it does not copy.
String _discordFile({
  String chat = _discordChat,
  String message = '600000000000000003',
  int kind = 1,
}) {
  List<int> id(String value) {
    var rest = BigInt.parse(value);
    final bytes = List.filled(8, 0);
    for (var i = 7; i >= 0; i--) {
      bytes[i] = (rest & BigInt.from(255)).toInt();
      rest >>= 8;
    }
    return bytes;
  }

  final data = [
    ...utf8.encode('\u{1F408}DISCORD'),
    1,
    kind,
    ...id(chat),
    ...id(message),
    ...id('700000000000000004'),
    ...List.filled(16, 9),
  ];
  return 'mxc://media.example.org/'
      '${base64Url.encode(data).replaceAll('=', '')}';
}

/// Every link as `reach uri`, with `web` in front of one for the browser.
List<String> _links(
  ChatNetwork network,
  MessengerPlace place,
  MessengerPlatform platform,
) => [
  for (final link in messengerLinks(network, place, platform))
    '${link.web ? 'web ' : ''}${link.reach.name} ${link.uri ?? 'start'}',
];

void main() {
  void check(
    ChatNetwork network,
    MessengerPlace place, {
    required List<String> android,
    required List<String> iphone,
    required List<String> desktop,
  }) {
    expect(_links(network, place, _android), android, reason: 'Android');
    expect(_links(network, place, _iphone), iphone, reason: 'iPhone');
    expect(_links(network, place, _desktop), desktop, reason: 'desktop');
  }

  group('the link of', () {
    test('Signal opens the chat by number', () {
      const chat = 'chat sgnl://signal.me/#p/$_phone';
      check(
        ChatNetwork.signal,
        const MessengerPlace(chatId: _signalPerson, phone: _phone),
        android: [chat, 'app start'],
        iphone: [chat, 'app sgnl://'],
        desktop: [chat, 'app sgnl://show-window'],
      );
    });

    test('WhatsApp opens the chat by number', () {
      const chat = 'chat whatsapp://send?phone=4915550001234';
      for (final id in ['4915550001234@s.whatsapp.net', '99887766554433@lid']) {
        check(
          ChatNetwork.whatsapp,
          MessengerPlace(chatId: id, phone: _phone),
          android: [chat, 'app start'],
          iphone: [chat, 'app whatsapp://'],
          desktop: [
            chat,
            'web chat https://wa.me/4915550001234',
            'app whatsapp://',
          ],
        );
      }
    });

    test('Telegram opens the message in a group or channel', () {
      const message = 'message tg://privatepost?channel=1234567890&post=42';
      check(
        ChatNetwork.telegram,
        const MessengerPlace(
          chatId: 'channel:1234567890',
          messageUrl: 'https://t.me/c/1234567890/42',
        ),
        android: [
          message,
          'chat tg://openmessage?chat_id=1234567890',
          'app start',
        ],
        iphone: [message, 'app tg://'],
        desktop: [
          message,
          'chat tg://privatepost?channel=1234567890',
          'app tg://',
        ],
      );
      expect(
        _links(
          ChatNetwork.telegram,
          const MessengerPlace(
            chatId: 'channel:1234567890:7',
            messageUrl: 'https://t.me/c/1234567890/7/42',
          ),
          _iphone,
        ).first,
        '$message&thread=7',
        reason: 'a topic',
      );
    });

    test('Telegram opens the chat with a person', () {
      check(
        ChatNetwork.telegram,
        const MessengerPlace(chatId: 'user:87654321', phone: _phone),
        android: ['chat tg://openmessage?user_id=87654321', 'app start'],
        iphone: ['chat tg://resolve?phone=4915550001234', 'app tg://'],
        desktop: ['chat tg://resolve?phone=4915550001234', 'app tg://'],
      );
      check(
        ChatNetwork.telegram,
        const MessengerPlace(chatId: 'chat:87654321'),
        android: ['chat tg://openmessage?chat_id=87654321', 'app start'],
        iphone: ['app tg://'],
        desktop: ['app tg://'],
      );
    });

    test('Discord opens the message if the file names it, else the chat', () {
      const path = 'channels/$_discordServer/$_discordChat';
      check(
        ChatNetwork.discord,
        MessengerPlace(
          chatId: _discordChat,
          spaceId: _discordServer,
          mediaUri: _discordFile(),
        ),
        android: [
          'message https://discord.com/$path/600000000000000003',
          'message discord://-/$path/600000000000000003',
          'app start',
        ],
        iphone: [
          'message https://discord.com/$path/600000000000000003',
          'app discord://',
        ],
        desktop: [
          'message discord://-/$path/600000000000000003',
          'web message https://discord.com/$path/600000000000000003',
          'app discord://',
        ],
      );
      expect(
        _links(
          ChatNetwork.discord,
          const MessengerPlace(
            chatId: _discordChat,
            mediaUri: 'mxc://example.org/abcdef',
          ),
          _iphone,
        ).first,
        'chat https://discord.com/channels/@me/$_discordChat',
        reason: 'a private chat, and a file that says nothing',
      );
      for (final other in [
        _discordFile(chat: '400000000000000009'),
        _discordFile(kind: 2),
        _discordFile(message: '7'),
        'mxc://media.example.org/%%%',
      ]) {
        expect(
          _links(
            ChatNetwork.discord,
            MessengerPlace(chatId: _discordChat, mediaUri: other),
            _iphone,
          ).first,
          startsWith('chat '),
        );
      }
    });

    test('Slack opens the channel', () {
      const chat = 'chat slack://channel?team=T0EXAMPLE&id=C0EXAMPLE';
      check(
        ChatNetwork.slack,
        const MessengerPlace(chatId: 'T0EXAMPLE-C0EXAMPLE'),
        android: [chat, 'app start'],
        iphone: [chat, 'app slack://'],
        desktop: [
          chat,
          'web chat https://app.slack.com/client/T0EXAMPLE/C0EXAMPLE',
          'app slack://',
        ],
      );
    });

    test('Mattermost only starts the Android app', () {
      check(
        ChatNetwork.mattermost,
        const MessengerPlace(chatId: 'abcdefghijklmnopqrstuvwxyz'),
        android: ['app start'],
        iphone: [],
        desktop: [],
      );
    });

    test('Messenger opens the chat', () {
      const chat = 'chat https://www.messenger.com/t/100000000000001';
      check(
        ChatNetwork.messenger,
        const MessengerPlace(chatId: '100000000000001'),
        android: [chat, 'app start'],
        iphone: [chat, 'app fb-messenger://'],
        desktop: [
          'web chat https://www.facebook.com/messages/t/100000000000001/',
        ],
      );
      expect(
        _links(
          ChatNetwork.messenger,
          const MessengerPlace(chatId: '120363000000000001'),
          _android,
        ),
        ['app start'],
        reason: 'an encrypted group has an id no link knows',
      );
    });

    test('Instagram opens the chat', () {
      const chat = 'chat https://www.instagram.com/direct/t/17800000000000001/';
      check(
        ChatNetwork.instagram,
        const MessengerPlace(chatId: '17800000000000001'),
        android: [chat, 'app start'],
        iphone: [chat, 'app instagram://'],
        desktop: ['web $chat'],
      );
    });

    test('LinkedIn opens the chat', () {
      const thread = 'messaging/thread/2-abc%2B%2Fd%3D%3D/';
      check(
        ChatNetwork.linkedin,
        const MessengerPlace(chatId: _linkedInChat),
        android: ['chat https://www.linkedin.com/$thread', 'app start'],
        iphone: [
          'chat https://www.linkedin.com/comm/$thread',
          'app linkedin://',
        ],
        desktop: ['web chat https://www.linkedin.com/$thread'],
      );
    });

    test('Google Messages opens the chat by number', () {
      const web = 'web app https://messages.google.com/web/conversations';
      check(
        ChatNetwork.gmessages,
        const MessengerPlace(phone: _phone),
        android: ['chat smsto:$_phone', 'app start'],
        iphone: [],
        desktop: [web],
      );
    });
  });

  group('no link to a chat', () {
    /// The best reach on any device.
    Set<MessengerReach> reaches(ChatNetwork network, MessengerPlace place) => {
      for (final platform in MessengerPlatform.values)
        for (final link in messengerLinks(network, place, platform)) link.reach,
    };

    test('from an id that is not one', () {
      const bad = [
        '',
        'x',
        '../../login',
        '1?text=hello',
        '123456789012345/../../new',
        'user:1&text=hi',
        'channel:-5',
        'https://evil.example.org/',
        '１２３４５６７８９０１２３４５６',
        '400000000000000001\n',
        'T0EXAMPLE-C0EXAMPLE&text=hi',
        'urn:li:msg_conversation:(urn:li:fsd_profile:a,2-x/../../y?z)',
      ];
      for (final network in kMessengerApps.keys) {
        for (final id in bad) {
          expect(
            reaches(
              network,
              MessengerPlace(
                chatId: id,
                spaceId: id,
                phone: id,
                messageUrl: id,
                mediaUri: id,
              ),
            ).difference({MessengerReach.app}),
            isEmpty,
            reason: '${network.name} with "$id"',
          );
        }
      }
    });

    test('to a group on Signal or WhatsApp, also with a number', () {
      for (final (network, id) in [
        (ChatNetwork.signal, 'A' * 43 + '='),
        (ChatNetwork.whatsapp, '120363000000000001@g.us'),
        (ChatNetwork.whatsapp, 'status@broadcast'),
      ]) {
        expect(reaches(network, MessengerPlace(chatId: id, phone: _phone)), {
          MessengerReach.app,
        });
      }
    });

    test('to a person whose number is not known', () {
      expect(
        reaches(
          ChatNetwork.signal,
          const MessengerPlace(chatId: _signalPerson),
        ),
        {MessengerReach.app},
      );
      expect(
        reaches(
          ChatNetwork.whatsapp,
          const MessengerPlace(chatId: '99887766554433@lid'),
        ),
        {MessengerReach.app},
      );
    });

    test('to a Telegram message with the address of another chat', () {
      for (final url in [
        'https://t.me/c/999/42',
        'https://t.me/somebody/42',
        'https://t.me/+invitation',
        'https://t.me/c/1234567890/42?comment=1',
        'https://t.me.example.org/c/1234567890/42',
      ]) {
        expect(
          reaches(
            ChatNetwork.telegram,
            MessengerPlace(chatId: 'channel:1234567890', messageUrl: url),
          ),
          isNot(contains(MessengerReach.message)),
          reason: url,
        );
      }
    });

    test('at all for a network without an app of its own', () {
      for (final network in ChatNetwork.values) {
        if (kMessengerApps.containsKey(network)) continue;
        expect(reaches(network, const MessengerPlace(phone: _phone)), isEmpty);
      }
    });
  });

  test('no link writes, calls, joins or invites', () {
    final everything = [
      for (final network in kMessengerApps.keys)
        for (final platform in MessengerPlatform.values)
          for (final id in [
            _signalPerson,
            '4915550001234@s.whatsapp.net',
            'user:87654321',
            'channel:1234567890',
            _discordChat,
            'T0EXAMPLE-C0EXAMPLE',
            _linkedInChat,
          ])
            for (final link in messengerLinks(
              network,
              MessengerPlace(chatId: id, phone: _phone),
              platform,
            ))
              '${link.uri}',
    ];
    expect(everything, isNotEmpty);
    expect(
      everything.where(
        RegExp(r'text=|body=|call|join|invite|signal\.group|t\.me/\+').hasMatch,
      ),
      isEmpty,
    );
  });

  test('the systems are told about every app', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    final schemes = plist.substring(
      plist.indexOf('LSApplicationQueriesSchemes'),
      plist.indexOf('CFBundleURLTypes'),
    );
    for (final app in kMessengerApps.values) {
      for (final package in app.packages) {
        expect(manifest, contains('<package android:name="$package"/>'));
      }
      if (app.iosScheme case final scheme?) {
        expect(schemes, contains('<string>$scheme</string>'));
      }
    }
    for (final call in kCallApps) {
      final app = kMessengerApps[call.network];
      if (app == null) continue;
      expect(app.packages, call.packages);
      expect(app.iosScheme, call.scheme);
    }
  });

  group('opening', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.bostrot.weft/intents');
    const place = MessengerPlace(chatId: _signalPerson, phone: _phone);

    /// Runs [body] as on [platform], keeping what is written to the log.
    Future<List<String>> on(
      TargetPlatform platform,
      Future<void> Function() body,
    ) async {
      final log = <String>[];
      final print = debugPrint;
      debugPrint = (message, {wrapWidth}) => log.add(message ?? '');
      debugDefaultTargetPlatformOverride = platform;
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
        debugPrint = print;
      }
      return log;
    }

    void android(Object? Function(MethodCall call) answer) {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => answer(call));
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }

    MessengerOpener opener({
      Set<String> installed = const {},
      bool Function(Uri uri, LaunchMode mode)? launch,
    }) => MessengerOpener(
      canLaunch: (uri) async => installed.contains(uri.scheme),
      launch: (uri, mode) async => launch?.call(uri, mode) ?? true,
    );

    test(
      'on Android goes to the app by its name, never to a browser',
      () async {
        final calls = <MethodCall>[];
        android((call) {
          calls.add(call);
          return (call.arguments as Map)['package'] ==
              'org.thoughtcrime.securesms';
        });
        final launched = <Uri>[];
        final it = opener(
          launch: (uri, _) {
            launched.add(uri);
            return true;
          },
        );
        await on(TargetPlatform.android, () async {
          final route = await it.find(ChatNetwork.signal, place);
          expect(route!.reach, MessengerReach.chat);
          expect(
            calls.map((call) => call.method).toSet(),
            {'canOpenInApp'},
            reason: 'looking opens nothing',
          );
          calls.clear();
          expect(await it.open(route), isTrue);
          expect(await it.find(ChatNetwork.whatsapp, place), isNull);
        });
        expect(calls.first.method, 'openInApp');
        expect(calls.first.arguments, {
          'package': 'org.thoughtcrime.securesms',
          'uri': 'sgnl://signal.me/#p/$_phone',
        });
        expect(launched, isEmpty);
      },
    );

    test(
      'on Android takes the app that is there and a link it knows',
      () async {
        android((call) {
          final {'package': package, 'uri': uri} = call.arguments as Map;
          return package == 'com.whatsapp.w4b' && uri == null;
        });
        await on(TargetPlatform.android, () async {
          final route = await opener().find(
            ChatNetwork.whatsapp,
            const MessengerPlace(
              chatId: '4915550001234@s.whatsapp.net',
              phone: _phone,
            ),
          );
          expect(route!.package, 'com.whatsapp.w4b');
          expect(route.reach, MessengerReach.app);
        });
      },
    );

    test('on an iPhone a web address is only for the app', () async {
      final tried = <(String, LaunchMode)>[];
      final it = opener(
        installed: {'instagram'},
        launch: (uri, mode) {
          tried.add((uri.scheme, mode));
          return uri.scheme != 'https';
        },
      );
      await on(TargetPlatform.iOS, () async {
        const chat = MessengerPlace(chatId: '17800000000000001');
        expect(await it.find(ChatNetwork.messenger, chat), isNull);
        final route = await it.find(ChatNetwork.instagram, chat);
        expect(tried, isEmpty, reason: 'looking opens nothing');
        expect(await it.open(route!), isTrue);
      });
      expect(tried, [
        ('https', LaunchMode.externalNonBrowserApplication),
        ('instagram', LaunchMode.externalApplication),
      ]);
    });

    test('on a computer the web is only for what has no app', () async {
      const chat = MessengerPlace(chatId: 'T0EXAMPLE-C0EXAMPLE');
      for (final (installed, scheme) in [
        ({'slack'}, 'slack'),
        (<String>{}, 'https'),
      ]) {
        await on(TargetPlatform.linux, () async {
          final route = await opener(
            installed: installed,
          ).find(ChatNetwork.slack, chat);
          expect(route!.links.map((link) => link.web).toSet(), {
            installed.isEmpty,
          });
          expect(route.links.first.uri!.scheme, scheme);
          expect(await opener().find(ChatNetwork.signal, place), isNull);
        });
      }
    });

    test('a failure is reported without the number', () async {
      final it = MessengerOpener(
        canLaunch: (_) async => true,
        launch: (uri, _) async => throw PlatformException(
          code: 'open_error',
          message: 'no app for $uri',
        ),
      );
      late bool opened;
      final log = await on(TargetPlatform.iOS, () async {
        final route = await it.find(ChatNetwork.signal, place);
        opened = await it.open(route!);
      });
      expect(opened, isFalse);
      expect(log, isNotEmpty);
      expect(log.join(), isNot(contains('4915550001234')));
    });
  });
}
