/// Links that open a chat, or one message in it, in the messenger's own app.
///
/// Every link is put together here from ids that match the messenger's own
/// form. An id that does not match gives no link: ids come from bridge events,
/// and nothing a person wrote may decide what is opened. None of the links
/// sends a message, starts a call or joins anything.
library;

import 'dart:convert';

import 'package:weft_domain/weft_domain.dart';

/// How close to a message a link gets.
enum MessengerReach {
  /// The message itself.
  message,

  /// Its chat; the message has to be looked for there.
  chat,

  /// Only the messenger.
  app,
}

/// The kinds of device that differ in how an app is opened.
enum MessengerPlatform { android, iphone, desktop }

/// Where a message is in its own messenger, as the bridge describes it.
class MessengerPlace {
  const MessengerPlace({
    this.chatId,
    this.spaceId,
    this.phone,
    this.messageUrl,
    this.mediaUri,
  });

  /// The chat's id in the messenger, from the bridge's description of the
  /// room.
  final String? chatId;

  /// The server or workspace around the chat, where there is one.
  final String? spaceId;

  /// The other person's number in E.164, in a chat with one person.
  final String? phone;

  /// The message's own address, if the bridge gave one.
  final String? messageUrl;

  /// The attachment's `mxc://` address. With some bridges it names the
  /// message.
  final String? mediaUri;
}

/// One way into a messenger.
class MessengerLink {
  const MessengerLink(this.reach, this.uri, {this.web = false});

  final MessengerReach reach;

  /// Null opens the app as its icon does.
  final Uri? uri;

  /// Whether this opens in a browser. On a phone never true: there an
  /// `https` link is only ever handed to the messenger's app.
  final bool web;
}

/// What a messenger's app is called on each system.
class MessengerApp {
  const MessengerApp({
    this.packages = const [],
    this.iosScheme,
    this.desktopScheme,
  });

  /// Android package names, the main one first. Each is also declared under
  /// `<queries>` in the manifest; without that it reads as not installed.
  final List<String> packages;

  /// Tells whether the iPhone app is installed, and opens it. Listed under
  /// `LSApplicationQueriesSchemes` in `Info.plist`.
  final String? iosScheme;

  final String? desktopScheme;
}

/// The messengers that can be opened.
///
/// Mattermost has no scheme: its iPhone and desktop apps answer a link
/// without a server and a post with an error, and the bridge names neither.
const Map<ChatNetwork, MessengerApp> kMessengerApps = {
  ChatNetwork.signal: MessengerApp(
    packages: ['org.thoughtcrime.securesms'],
    iosScheme: 'sgnl',
    desktopScheme: 'sgnl',
  ),
  ChatNetwork.whatsapp: MessengerApp(
    packages: ['com.whatsapp', 'com.whatsapp.w4b'],
    iosScheme: 'whatsapp',
    desktopScheme: 'whatsapp',
  ),
  ChatNetwork.telegram: MessengerApp(
    packages: ['org.telegram.messenger', 'org.telegram.messenger.web'],
    iosScheme: 'tg',
    desktopScheme: 'tg',
  ),
  ChatNetwork.discord: MessengerApp(
    packages: ['com.discord'],
    iosScheme: 'discord',
    desktopScheme: 'discord',
  ),
  ChatNetwork.slack: MessengerApp(
    packages: ['com.Slack'],
    iosScheme: 'slack',
    desktopScheme: 'slack',
  ),
  ChatNetwork.mattermost: MessengerApp(
    packages: ['com.mattermost.rn', 'com.mattermost.rnbeta'],
  ),
  ChatNetwork.messenger: MessengerApp(
    packages: ['com.facebook.orca'],
    iosScheme: 'fb-messenger',
  ),
  ChatNetwork.instagram: MessengerApp(
    packages: ['com.instagram.android'],
    iosScheme: 'instagram',
  ),
  ChatNetwork.linkedin: MessengerApp(
    packages: ['com.linkedin.android'],
    iosScheme: 'linkedin',
  ),
  ChatNetwork.gmessages: MessengerApp(
    packages: ['com.google.android.apps.messaging'],
  ),
};

/// The ways to [place] on [platform], the closest first.
///
/// Some links are not documented by their messengers. Those can only end on
/// the app's start page or its own "not found".
List<MessengerLink> messengerLinks(
  ChatNetwork network,
  MessengerPlace place,
  MessengerPlatform platform,
) {
  final app = kMessengerApps[network];
  if (app == null) return const [];
  return [
    ..._placeLinks(network, place, platform),
    ...switch (platform) {
      MessengerPlatform.android => [
        const MessengerLink(MessengerReach.app, null),
      ],
      MessengerPlatform.iphone => [
        if (app.iosScheme case final scheme?)
          MessengerLink(MessengerReach.app, Uri.parse('$scheme://')),
      ],
      MessengerPlatform.desktop => [
        if (network == ChatNetwork.signal)
          MessengerLink(MessengerReach.app, Uri.parse('sgnl://show-window'))
        else if (app.desktopScheme case final scheme?)
          MessengerLink(MessengerReach.app, Uri.parse('$scheme://')),
        if (network == ChatNetwork.gmessages)
          MessengerLink(
            MessengerReach.app,
            Uri.https('messages.google.com', '/web/conversations'),
            web: true,
          ),
      ],
    },
  ];
}

final _e164 = RegExp(r'^\+[1-9][0-9]{6,14}$');
final _digits = RegExp(r'^[1-9][0-9]{4,19}$');
final _snowflake = RegExp(r'^[1-9][0-9]{14,19}$');
final _signalPerson = RegExp(
  r'^(PNI:)?[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
);
final _whatsAppPerson = RegExp(r'^[0-9]{5,20}@(s\.whatsapp\.net|lid)$');
final _telegramChat = RegExp(
  r'^(user|chat|channel):([1-9][0-9]{0,18})(?::[0-9]{1,10})?$',
);
final _telegramPost = RegExp(
  r'^https://t\.me/c/([1-9][0-9]{0,18})(?:/([1-9][0-9]{0,9}))?/([1-9][0-9]{0,9})$',
);
final _slackChat = RegExp(r'^([TE][A-Z0-9]{5,20})-([CDG][A-Z0-9]{5,20})$');
final _linkedInChat = RegExp(
  r'^urn:li:msg_conversation:\(urn:li:fsd_profile:[A-Za-z0-9_-]{1,80},'
  r'(2-[A-Za-z0-9+/_-]{1,120}={0,2})\)$',
);

/// Ids of encrypted Messenger groups, which are WhatsApp's. No link knows
/// them.
final _whatsAppGroup = RegExp(r'^120363[0-9]{12}$');

Iterable<MessengerLink> _placeLinks(
  ChatNetwork network,
  MessengerPlace place,
  MessengerPlatform platform,
) sync* {
  final phone = place.phone;
  final number = phone != null && _e164.hasMatch(phone)
      ? phone.substring(1)
      : null;
  final chat = place.chatId ?? '';
  final android = platform == MessengerPlatform.android;
  final desktop = platform == MessengerPlatform.desktop;

  MessengerLink inChat(String uri, {bool web = false}) =>
      MessengerLink(MessengerReach.chat, Uri.parse(uri), web: web);

  switch (network) {
    // The number only stands for a chat with that person, not for a group
    // the two of them are left in.
    case ChatNetwork.signal when number != null && _signalPerson.hasMatch(chat):
      yield inChat('sgnl://signal.me/#p/+$number');

    case ChatNetwork.whatsapp
        when number != null && _whatsAppPerson.hasMatch(chat):
      yield inChat('whatsapp://send?phone=$number');
      if (desktop) yield inChat('https://wa.me/$number', web: true);

    case ChatNetwork.telegram:
      yield* _telegram(place, number, platform);

    case ChatNetwork.discord:
      final space = place.spaceId ?? '';
      if (!_snowflake.hasMatch(chat)) return;
      if (space.isNotEmpty && !_snowflake.hasMatch(space)) return;
      final message = _discordMessage(place.mediaUri, chat);
      final path =
          'channels/${space.isEmpty ? '@me' : space}/$chat'
          '${message == null ? '' : '/$message'}';
      final reach = message == null
          ? MessengerReach.chat
          : MessengerReach.message;
      final https = Uri.parse('https://discord.com/$path');
      if (!desktop) yield MessengerLink(reach, https);
      if (platform != MessengerPlatform.iphone) {
        yield MessengerLink(reach, Uri.parse('discord://-/$path'));
      }
      if (desktop) yield MessengerLink(reach, https, web: true);

    case ChatNetwork.slack:
      final match = _slackChat.firstMatch(chat);
      if (match == null) return;
      final (team, channel) = (match[1], match[2]);
      yield inChat('slack://channel?team=$team&id=$channel');
      if (desktop) {
        yield inChat('https://app.slack.com/client/$team/$channel', web: true);
      }

    case ChatNetwork.messenger
        when _digits.hasMatch(chat) && !_whatsAppGroup.hasMatch(chat):
      yield desktop
          ? inChat('https://www.facebook.com/messages/t/$chat/', web: true)
          : inChat('https://www.messenger.com/t/$chat');

    case ChatNetwork.instagram when _digits.hasMatch(chat):
      yield inChat('https://www.instagram.com/direct/t/$chat/', web: desktop);

    case ChatNetwork.linkedin:
      final thread = _linkedInChat.firstMatch(chat)?[1];
      if (thread == null) return;
      // The iPhone app claims the address LinkedIn uses in its mails, not the
      // plain one.
      final prefix = platform == MessengerPlatform.iphone ? '/comm' : '';
      yield inChat(
        'https://www.linkedin.com$prefix/messaging/thread/'
        '${Uri.encodeComponent(thread)}/',
        web: desktop,
      );

    case ChatNetwork.gmessages when android && number != null:
      yield inChat('smsto:+$number');

    default:
  }
}

Iterable<MessengerLink> _telegram(
  MessengerPlace place,
  String? number,
  MessengerPlatform platform,
) sync* {
  final match = _telegramChat.firstMatch(place.chatId ?? '');
  if (match == null) return;
  final id = match[2]!;
  final android = platform == MessengerPlatform.android;
  MessengerLink inChat(String uri) =>
      MessengerLink(MessengerReach.chat, Uri.parse(uri));

  switch (match[1]) {
    case 'channel':
      final post = _telegramPost.firstMatch(place.messageUrl ?? '');
      // Only for this chat: a message can carry any address.
      if (post != null && post[1] == id) {
        final thread = post[2] == null ? '' : '&thread=${post[2]}';
        yield MessengerLink(
          MessengerReach.message,
          Uri.parse('tg://privatepost?channel=$id&post=${post[3]}$thread'),
        );
      }
      if (android) yield inChat('tg://openmessage?chat_id=$id');
      if (platform == MessengerPlatform.desktop) {
        yield inChat('tg://privatepost?channel=$id');
      }
    case 'chat' when android:
      yield inChat('tg://openmessage?chat_id=$id');
    case 'user':
      if (android) {
        yield inChat('tg://openmessage?user_id=$id');
      } else if (number != null) {
        yield inChat('tg://resolve?phone=$number');
      }
  }
}

/// The message a Discord attachment belongs to, which the bridge writes into
/// the address of files it does not copy. Null for any other address, and for
/// one from another chat.
String? _discordMessage(String? mxc, String channel) {
  final uri = Uri.tryParse(mxc ?? '');
  if (uri == null || uri.scheme != 'mxc' || uri.pathSegments.length != 1) {
    return null;
  }
  final List<int> data;
  try {
    data = base64Url.decode(base64Url.normalize(uri.pathSegments.single));
  } on FormatException {
    return null;
  }
  // A mark, the version, the kind "attachment", then chat, message and file.
  final mark = [...utf8.encode('\u{1F408}DISCORD'), 1, 1];
  if (data.length < mark.length + 24) return null;
  for (final (index, byte) in mark.indexed) {
    if (data[index] != byte) return null;
  }
  String idAt(int offset) => data
      .skip(mark.length + offset)
      .take(8)
      .fold(BigInt.zero, (id, byte) => (id << 8) | BigInt.from(byte))
      .toString();
  final message = idAt(8);
  return idAt(0) == channel && _snowflake.hasMatch(message) ? message : null;
}
