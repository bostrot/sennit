import 'package:flutter/material.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';

/// What a way of signing in asks of the person, which decides how it is
/// described and drawn. The bridge names its flows for developers — `qr`,
/// `phone`, `messenger-lite-android` — and this is the translation into
/// "scan a code with your phone" and "type your number".
enum LoginMethodKind {
  qr,

  /// Type your number, then type a code the *app* shows into the phone —
  /// WhatsApp's "link with phone number instead".
  pairingCode,

  /// Type your number, then type the code the network sends you.
  phone,

  /// Type your e-mail address, then the code the network mails you.
  email,

  password,

  /// A Google account sign-in that pairs by tapping an emoji.
  google,

  /// A sign-in that only works inside a web page.
  browser,

  /// A bot account, for developers.
  bot,

  /// A raw session token.
  token,

  /// A new account the bridge creates on the user's server, for a network
  /// whose accounts cannot be shared with another device (SimpleX).
  newProfile,

  other,
}

/// One way of signing in, as this app presents it.
@immutable
class LoginMethod {
  const LoginMethod({
    required this.flow,
    required this.kind,
    this.recommended = false,
    this.advanced = false,
    this.inAppBrowser = false,
    this.sameDevice = false,
    this.otherDevice = false,
  });

  final BridgeLoginFlow flow;
  final LoginMethodKind kind;

  /// Shown first, with a badge.
  final bool recommended;

  /// Kept behind "More ways to connect": real options, but not ones a person
  /// who just wants their chats should have to read past.
  final bool advanced;

  /// A browser sign-in this device can open, inside the app.
  final bool inAppBrowser;

  /// The way in that works on the phone that holds the account, started
  /// without asking: on that phone a QR code on this screen has nothing to
  /// scan it.
  final bool sameDevice;

  /// A QR code on a phone, where it needs a second device to scan it — or to
  /// be shown on, for the phone that holds the account.
  final bool otherDevice;

  IconData get icon => switch (kind) {
    LoginMethodKind.qr => Icons.qr_code_2_rounded,
    LoginMethodKind.pairingCode => Icons.pin_outlined,
    LoginMethodKind.phone => Icons.smartphone_rounded,
    LoginMethodKind.email => Icons.mail_outline_rounded,
    LoginMethodKind.password => Icons.password_rounded,
    LoginMethodKind.google => Icons.account_circle_outlined,
    LoginMethodKind.browser => Icons.public_rounded,
    LoginMethodKind.bot => Icons.smart_toy_outlined,
    LoginMethodKind.token => Icons.key_rounded,
    LoginMethodKind.newProfile => Icons.person_add_alt_1_rounded,
    LoginMethodKind.other => Icons.login_rounded,
  };
}

/// How one network's sign-in is presented: which of the bridge's flows lead,
/// which hide, which are added.
///
/// Data, not screens. A network this table does not know still works — every
/// flow is shown with the bridge's own name and description and classified
/// by [classifyFlow] — so a new bridge needs a row here only to read better,
/// never to work at all.
@immutable
class NetworkLoginGuide {
  const NetworkLoginGuide({
    this.order = const [],
    this.advanced = const {},
    this.hidden = const {},
    this.kinds = const {},
    this.extra = const [],
    this.phoneOrder,
    this.phoneAdvanced,
  });

  /// Flow ids in the order to offer them; the first present is recommended.
  final List<String> order;

  /// Flow ids kept behind "More ways to connect".
  final Set<String> advanced;

  /// Flow ids never offered: they exist for operators and debugging.
  final Set<String> hidden;

  /// Flow ids whose kind the name alone would get wrong.
  final Map<String, LoginMethodKind> kinds;

  /// Flows the bridge accepts but does not list.
  ///
  /// Google Messages is the case: its bridge stopped *listing* QR pairing in
  /// favour of a Google account sign-in that needs a browser, but still
  /// accepts `login qr` — and QR is the one of the two this app can do.
  final List<BridgeLoginFlow> extra;

  /// [order] for when Sennit runs on a phone, where the network's app most
  /// likely runs too. That phone cannot scan a QR code on its own screen, so
  /// a way that works on one device leads and is started at once. Null keeps
  /// [order].
  final List<String>? phoneOrder;

  /// [advanced] on a phone. Null keeps [advanced].
  final Set<String>? phoneAdvanced;
}

const Map<ChatNetwork, NetworkLoginGuide> networkLoginGuides = {
  // On one phone the pairing code leads: WhatsApp takes it under Linked
  // devices, where it would otherwise ask to scan.
  ChatNetwork.whatsapp: NetworkLoginGuide(
    order: ['qr', 'phone'],
    kinds: {'phone': LoginMethodKind.pairingCode},
    phoneOrder: ['phone', 'qr'],
  ),
  // Signal links only through its camera: the `sgnl://linkdevice` link in the
  // code is refused when opened, on Android and iOS alike, and the scanner
  // reads no pictures. A phone shows the code with a way to share it to
  // another screen.
  ChatNetwork.signal: NetworkLoginGuide(order: ['qr']),
  // Telegram sends the code into its own app, on the same phone; it refuses
  // its `tg://login` QR link when opened there.
  ChatNetwork.telegram: NetworkLoginGuide(
    order: ['qr', 'phone', 'bot'],
    phoneOrder: ['phone', 'qr', 'bot'],
    advanced: {'bot'},
    hidden: {'manual'},
    kinds: {'bot': LoginMethodKind.bot},
  ),
  // The Google account would pair on one phone — Google Messages there asks
  // to tap an emoji — but Google refuses most sign-ins inside an app's web
  // view. So a phone keeps the QR code first, with its way to share it, and
  // offers the Google account beside it rather than folded away.
  ChatNetwork.gmessages: NetworkLoginGuide(
    order: ['qr', 'google'],
    advanced: {'google'},
    phoneAdvanced: {},
    kinds: {'google': LoginMethodKind.google},
    extra: [BridgeLoginFlow(id: 'qr', name: 'QR')],
  ),
  ChatNetwork.discord: NetworkLoginGuide(
    order: ['qr', 'token'],
    advanced: {'token'},
  ),
  ChatNetwork.instagram: NetworkLoginGuide(
    order: ['instagram-password', 'instagram', 'android'],
    advanced: {'android'},
    kinds: {
      'instagram-password': LoginMethodKind.password,
      'android': LoginMethodKind.password,
      'instagram': LoginMethodKind.browser,
    },
  ),
  ChatNetwork.messenger: NetworkLoginGuide(
    order: [
      'messenger-lite',
      'messenger',
      'messenger-lite-android',
      'facebook',
    ],
    advanced: {'messenger-lite-android', 'facebook'},
    kinds: {
      'messenger-lite': LoginMethodKind.password,
      'messenger-lite-android': LoginMethodKind.password,
      'facebook': LoginMethodKind.browser,
      'messenger': LoginMethodKind.browser,
    },
  ),
  // Self-hosted, so most people sign in through their company's SSO: the
  // webview flow covers that and plain passwords alike. The token and pasted
  // cookie flows keep the bridge's own names — as two "paste a token" rows
  // they would read the same — and stay folded away.
  ChatNetwork.mattermost: NetworkLoginGuide(
    order: [
      'mm-login-webview',
      'mm-login-password',
      'mm-login-pat',
      'mm-login-cookie',
    ],
    advanced: {'mm-login-pat', 'mm-login-cookie'},
    kinds: {
      'mm-login-webview': LoginMethodKind.browser,
      'mm-login-password': LoginMethodKind.password,
      'mm-login-pat': LoginMethodKind.other,
      'mm-login-cookie': LoginMethodKind.other,
    },
  ),
  // The website's own login page handles captchas and second factors; the
  // password flow can run into both, and a pasted cookie is for experts.
  ChatNetwork.kleinanzeigen: NetworkLoginGuide(
    order: ['browser', 'password', 'cookie'],
    advanced: {'cookie'},
    kinds: {
      'browser': LoginMethodKind.browser,
      'password': LoginMethodKind.password,
      'cookie': LoginMethodKind.other,
    },
  ),
  // The only way in: the bridge creates a profile on the server. SimpleX
  // has no multi-device, so there is no account to sign in to.
  ChatNetwork.simplex: NetworkLoginGuide(
    order: ['new-profile'],
    kinds: {'new-profile': LoginMethodKind.newProfile},
  ),
  // matrix-steam-bridge. The QR code leads on a phone too: signing in with a
  // password means typing Steam's own password here. It stays beside the code
  // there, for who has no second screen.
  ChatNetwork.steam: NetworkLoginGuide(
    order: ['qr', 'password'],
    advanced: {'password'},
    phoneAdvanced: {},
    kinds: {'qr': LoginMethodKind.qr, 'password': LoginMethodKind.password},
  ),
  // LinkedIn's own page signs in past its captchas, e-mailed codes and app
  // approvals; the password flow knows some of those, not all.
  ChatNetwork.linkedin: NetworkLoginGuide(
    order: ['cookies', 'password'],
    kinds: {
      'cookies': LoginMethodKind.browser,
      'password': LoginMethodKind.password,
    },
  ),
  // Slack's own page handles SSO and second factors; the e-mailed code is
  // there for devices with no browser. A Slack app is for workspace admins.
  ChatNetwork.slack: NetworkLoginGuide(
    order: ['token', 'email', 'app'],
    advanced: {'app'},
    kinds: {
      'token': LoginMethodKind.browser,
      'email': LoginMethodKind.email,
      'app': LoginMethodKind.bot,
    },
  ),
  // Scanning with the LINE app needs no password typed here, but on the
  // phone that has LINE the e-mail sign-in leads: LINE confirms it with a
  // code on that same phone.
  ChatNetwork.line: NetworkLoginGuide(
    order: [
      'dev.highest.matrix.line.qr_login',
      'dev.highest.matrix.line.email_login',
    ],
    phoneOrder: [
      'dev.highest.matrix.line.email_login',
      'dev.highest.matrix.line.qr_login',
    ],
    kinds: {
      'dev.highest.matrix.line.qr_login': LoginMethodKind.qr,
      'dev.highest.matrix.line.email_login': LoginMethodKind.password,
    },
  ),
  // X's sign-in page passes its own checks; the password flow runs into
  // some of them. Google and Apple refuse to sign in inside an app's web
  // view, so those two would only ever fail here.
  ChatNetwork.twitter: NetworkLoginGuide(
    order: ['cookies', 'password'],
    hidden: {'google', 'apple'},
    kinds: {
      'cookies': LoginMethodKind.browser,
      'password': LoginMethodKind.password,
    },
  ),
};

/// A flow's kind from its id, name and description, for flows no guide names.
LoginMethodKind classifyFlow(BridgeLoginFlow flow) {
  final text = '${flow.id} ${flow.name} ${flow.description ?? ''}'
      .toLowerCase();
  if (text.contains('qr')) return LoginMethodKind.qr;
  if (text.contains('cookie') || text.contains('browser')) {
    return LoginMethodKind.browser;
  }
  if (text.contains('bot')) return LoginMethodKind.bot;
  if (text.contains('token')) return LoginMethodKind.token;
  if (text.contains('pairing code')) return LoginMethodKind.pairingCode;
  if (text.contains('phone') || text.contains('sms')) {
    return LoginMethodKind.phone;
  }
  if (text.contains('password') || text.contains('username')) {
    return LoginMethodKind.password;
  }
  if (text.contains('email')) return LoginMethodKind.email;
  return LoginMethodKind.other;
}

/// The bridge's flows as the methods to offer, best first.
///
/// [withUnlisted] adds the guide's [NetworkLoginGuide.extra] flows, which only
/// a backend that starts unlisted flows can use. [onPhone] orders them for a
/// phone that holds the account itself ([NetworkLoginGuide.phoneOrder]).
List<LoginMethod> loginMethodsFor(
  ChatNetwork network,
  List<BridgeLoginFlow> flows, {
  bool withUnlisted = true,
  bool browser = false,
  bool onPhone = false,
}) {
  final guide = networkLoginGuides[network] ?? const NetworkLoginGuide();
  final order = (onPhone ? guide.phoneOrder : null) ?? guide.order;
  final folded = (onPhone ? guide.phoneAdvanced : null) ?? guide.advanced;
  final all = [
    ...flows,
    if (withUnlisted)
      for (final extra in guide.extra)
        if (!flows.any((flow) => flow.id == extra.id)) extra,
  ].where((flow) => !guide.hidden.contains(flow.id)).toList();

  int rank(BridgeLoginFlow flow) {
    final index = order.indexOf(flow.id);
    return index < 0 ? order.length : index;
  }

  // Stable: flows the guide does not rank keep the bridge's order.
  final indexed = all.indexed.toList()
    ..sort((a, b) {
      final byRank = rank(a.$2).compareTo(rank(b.$2));
      return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
    });

  final methods = <LoginMethod>[];
  for (final (_, flow) in indexed) {
    final kind = guide.kinds[flow.id] ?? classifyFlow(flow);
    // A browser sign-in is folded away where this device cannot open one:
    // listed beside a QR code, it would be a dead end. Google's account
    // sign-in is one too.
    final needsBrowser =
        kind == LoginMethodKind.browser || kind == LoginMethodKind.google;
    final advanced =
        folded.contains(flow.id) ||
        (needsBrowser && !browser) ||
        kind == LoginMethodKind.token;
    methods.add(
      LoginMethod(
        flow: flow,
        kind: kind,
        advanced: advanced,
        inAppBrowser: browser && needsBrowser,
        otherDevice: onPhone && kind == LoginMethodKind.qr,
      ),
    );
  }
  if (methods.every((method) => method.advanced)) {
    return methods;
  }
  final first = methods.indexWhere((method) => !method.advanced);
  final lead = methods[first];
  methods[first] = LoginMethod(
    flow: lead.flow,
    kind: lead.kind,
    inAppBrowser: lead.inAppBrowser,
    otherDevice: lead.otherDevice,
    recommended: methods.where((m) => !m.advanced).length > 1,
    sameDevice:
        onPhone && guide.phoneOrder != null && lead.kind != LoginMethodKind.qr,
  );
  return methods;
}

/// What a method is called on the chooser.
String methodTitle(AppL10n l10n, ChatNetwork network, LoginMethod method) =>
    switch (method.kind) {
      LoginMethodKind.qr =>
        method.otherDevice
            ? l10n.bridgeMethodQrOtherDeviceTitle
            : l10n.bridgeMethodQrTitle,
      LoginMethodKind.pairingCode => l10n.bridgeMethodPairingCodeTitle,
      LoginMethodKind.phone => l10n.bridgeMethodPhoneTitle,
      LoginMethodKind.email => l10n.bridgeMethodEmailTitle,
      LoginMethodKind.password => l10n.bridgeMethodPasswordTitle,
      LoginMethodKind.google => l10n.bridgeMethodGoogleTitle,
      LoginMethodKind.browser => l10n.bridgeMethodBrowserTitle(network.label),
      LoginMethodKind.bot => l10n.bridgeMethodBotTitle,
      LoginMethodKind.token => l10n.bridgeMethodTokenTitle,
      LoginMethodKind.newProfile => l10n.bridgeMethodNewProfileTitle(
        network.label,
      ),
      LoginMethodKind.other => method.flow.name,
    };

/// The line under a method's title.
String? methodSubtitle(AppL10n l10n, ChatNetwork network, LoginMethod method) =>
    switch (method.kind) {
      LoginMethodKind.qr =>
        method.otherDevice
            ? l10n.bridgeMethodQrOtherDeviceSubtitle(network.label)
            : l10n.bridgeMethodQrSubtitle(network.label),
      LoginMethodKind.pairingCode => l10n.bridgeMethodPairingCodeSubtitle(
        network.label,
      ),
      LoginMethodKind.phone => l10n.bridgeMethodPhoneSubtitle(network.label),
      LoginMethodKind.email => l10n.bridgeMethodEmailSubtitle(network.label),
      LoginMethodKind.password => l10n.bridgeMethodPasswordSubtitle(
        network.label,
      ),
      LoginMethodKind.google =>
        method.inAppBrowser
            ? l10n.bridgeMethodGoogleSubtitleBrowser
            : l10n.bridgeMethodGoogleSubtitle,
      LoginMethodKind.browser =>
        method.inAppBrowser
            ? l10n.bridgeMethodBrowserSubtitleInApp(network.label)
            : l10n.bridgeMethodBrowserSubtitle,
      LoginMethodKind.bot => l10n.bridgeMethodBotSubtitle,
      LoginMethodKind.token => l10n.bridgeMethodTokenSubtitle,
      LoginMethodKind.newProfile => l10n.bridgeMethodNewProfileSubtitle,
      LoginMethodKind.other => method.flow.description,
    };

/// What connecting [network] will ask for, said before the first tap: a code,
/// a second screen, a password. Null for a network this table does not know.
///
/// From the way that leads ([NetworkLoginGuide]). [browser] is whether this
/// device can open a sign-in page.
String? connectNeeds(
  AppL10n l10n,
  ChatNetwork network, {
  required bool onPhone,
  required bool browser,
}) {
  // Its bridge has one way, a name and a password.
  if (network == ChatNetwork.bluesky) return l10n.connectNeedsPassword;
  return switch (_leadingKind(network, onPhone: onPhone)) {
    LoginMethodKind.pairingCode => l10n.connectNeedsSennitCode,
    LoginMethodKind.phone => l10n.connectNeedsNetworkCode(network.label),
    LoginMethodKind.qr =>
      onPhone ? l10n.connectNeedsSecondScreen : l10n.connectNeedsScan,
    LoginMethodKind.browser when browser => l10n.connectNeedsPage,
    LoginMethodKind.password => l10n.connectNeedsPassword,
    LoginMethodKind.newProfile => l10n.connectNeedsProfile,
    _ => null,
  };
}

/// The kind of way that leads for [network], or null for one
/// [networkLoginGuides] does not know.
LoginMethodKind? _leadingKind(ChatNetwork network, {required bool onPhone}) {
  final guide = networkLoginGuides[network];
  final lead =
      ((onPhone ? guide?.phoneOrder : null) ?? guide?.order)?.firstOrNull;
  if (guide == null || lead == null) return null;
  return guide.kinds[lead] ??
      classifyFlow(BridgeLoginFlow(id: lead, name: lead));
}

/// What [signInWay] shows for the way that leads for [network], `code` or
/// `qr`, or null when it takes neither.
String? leadingDisplayType(ChatNetwork network, {required bool onPhone}) =>
    switch (_leadingKind(network, onPhone: onPhone)) {
      LoginMethodKind.pairingCode => 'code',
      LoginMethodKind.qr => 'qr',
      _ => null,
    };

/// What is drawn beside a step in the network's own app.
enum WaySketch {
  /// The three dots in the top corner.
  menu,

  /// The last of the tabs at the bottom.
  tab,

  /// The person's own picture in the top corner.
  profile,

  /// One row of a list.
  row,

  /// A button under a picture of two devices.
  devices,

  /// A link under a QR code.
  code,
}

/// A step in the network's own app: what to tap, and a drawing of it with
/// [label], the button's own words there.
typedef WayStep = ({String text, WaySketch sketch, String? label});

/// Whether [network]'s own app has its menus elsewhere on an iPhone.
bool wayDependsOnPhone(ChatNetwork network) => network == ChatNetwork.whatsapp;

/// The way through [network]'s own app to where it takes a code or scans one,
/// or null where nobody has written it down.
///
/// Drawings of our own, no pictures of the other app: those age, and they are
/// not ours. Compare the steps with the apps before a release.
List<WayStep>? signInWay(
  AppL10n l10n,
  ChatNetwork network,
  String displayType, {
  required bool iphone,
}) {
  WayStep tap(String label, WaySketch sketch) =>
      (text: l10n.connectWayTap(label), sketch: sketch, label: label);
  switch ((network, displayType)) {
    case (ChatNetwork.whatsapp, 'code' || 'qr'):
      return [
        if (iphone)
          (text: l10n.connectWaySettings, sketch: WaySketch.tab, label: null)
        else
          (text: l10n.connectWayMenu, sketch: WaySketch.menu, label: null),
        tap(l10n.connectLabelWhatsappDevices, WaySketch.row),
        if (displayType == 'code') ...[
          tap(l10n.connectLabelWhatsappLink, WaySketch.devices),
          tap(l10n.connectLabelWhatsappNumber, WaySketch.code),
        ] else
          (
            text: l10n.bridgeStepWhatsappScan,
            sketch: WaySketch.devices,
            label: l10n.connectLabelWhatsappLink,
          ),
      ];
    case (ChatNetwork.signal, 'qr'):
      return [
        (
          text: l10n.bridgeStepSignalLinkedDevices,
          sketch: WaySketch.profile,
          label: l10n.connectLabelSignalDevices,
        ),
        (
          text: l10n.bridgeStepSignalScan,
          sketch: WaySketch.devices,
          label: l10n.connectLabelSignalLink,
        ),
      ];
    case (ChatNetwork.telegram, 'qr'):
      return [
        (
          text: l10n.bridgeStepTelegramDevices,
          sketch: WaySketch.row,
          label: l10n.connectLabelTelegramDevices,
        ),
        (
          text: l10n.bridgeStepTelegramScan,
          sketch: WaySketch.devices,
          label: l10n.connectLabelTelegramLink,
        ),
      ];
    case (ChatNetwork.gmessages, 'qr'):
      return [
        (
          text: l10n.bridgeStepGmessagesPairing,
          sketch: WaySketch.profile,
          label: l10n.connectLabelGmessagesPairing,
        ),
        (
          text: l10n.bridgeStepGmessagesScan,
          sketch: WaySketch.code,
          label: l10n.connectLabelGmessagesScanner,
        ),
      ];
    case (ChatNetwork.discord, 'qr'):
      return [
        (
          text: l10n.bridgeStepDiscordScan,
          sketch: WaySketch.row,
          label: l10n.connectLabelDiscordScan,
        ),
      ];
    case _:
      return null;
  }
}

/// Whether [network]'s bridge replaces a QR code on screen by a fresh one.
/// The Steam bridge gives one per attempt and fails when it runs out.
bool qrRenewsItself(ChatNetwork network) => network != ChatNetwork.steam;

/// What to do on the phone while a code is on screen, one line per step.
///
/// Null for a network this table does not know, and the screen then shows
/// the bridge's own instruction instead.
List<String>? phoneSteps(
  AppL10n l10n,
  ChatNetwork network,
  String displayType,
) {
  final type = displayType == 'code' ? 'code' : displayType;
  return switch ((network, type)) {
    (ChatNetwork.whatsapp, 'qr') => [
      l10n.bridgeStepWhatsappOpen,
      l10n.bridgeStepWhatsappLinkedDevices,
      l10n.bridgeStepWhatsappScan,
    ],
    // Its own notification leads straight to the field for the code;
    // [signInWay] is for when it did not come.
    (ChatNetwork.whatsapp, 'code') => [
      l10n.bridgeStepWhatsappOpen,
      l10n.connectCodeNotification,
      l10n.bridgeStepTypeCode,
    ],
    (ChatNetwork.signal, 'qr') => [
      l10n.bridgeStepSignalOpen,
      l10n.bridgeStepSignalLinkedDevices,
      l10n.bridgeStepSignalScan,
    ],
    (ChatNetwork.telegram, 'qr') => [
      l10n.bridgeStepTelegramOpen,
      l10n.bridgeStepTelegramDevices,
      l10n.bridgeStepTelegramScan,
    ],
    (ChatNetwork.gmessages, 'qr') => [
      l10n.bridgeStepGmessagesOpen,
      l10n.bridgeStepGmessagesPairing,
      l10n.bridgeStepGmessagesScan,
    ],
    (ChatNetwork.gmessages, 'emoji') => [
      l10n.bridgeStepGmessagesOpen,
      l10n.bridgeStepGmessagesEmoji,
    ],
    (ChatNetwork.discord, 'qr') => [
      l10n.bridgeStepDiscordOpen,
      l10n.bridgeStepDiscordScan,
      l10n.bridgeStepDiscordConfirm,
    ],
    (_, 'qr') => [l10n.bridgeStepGenericQr(network.label)],
    (_, 'code') => [l10n.bridgeStepGenericCode(network.label)],
    (_, 'emoji') => [l10n.bridgeStepGenericEmoji(network.label)],
    _ => null,
  };
}

/// The network's own app on this phone, to open with a pairing code on the
/// clipboard, or null where it cannot be opened by a link.
///
/// The link only has to open the app: the steps on screen say where to go in
/// it. WhatsApp's app answers its scheme bare on iOS; on Android it only
/// registers it with the `send` host, which opens the app all the same.
Uri? phoneAppUri(ChatNetwork network, {required bool ios}) => switch (network) {
  ChatNetwork.whatsapp => Uri.parse(ios ? 'whatsapp://' : 'whatsapp://send'),
  // It sends its sign-in code into its own app.
  ChatNetwork.telegram => Uri.parse('tg://'),
  _ => null,
};

/// A line of help under an input field, where the bridge's own is too terse.
String? fieldHint(AppL10n l10n, ChatNetwork network, LoginInputField field) =>
    switch ((network, field.type)) {
      _ when field.isPin => l10n.bridgeHintChatPin(network.label),
      (ChatNetwork.whatsapp, 'phone_number') => l10n.bridgeHintWhatsappPhone,
      (_, 'phone_number') => l10n.bridgeHintPhoneNumber,
      (ChatNetwork.telegram, '2fa_code') => l10n.bridgeHintTelegramCode,
      (ChatNetwork.telegram, 'password') => l10n.bridgeHintTelegramPassword,
      (ChatNetwork.telegram, 'token') => l10n.bridgeHintTelegramBotToken,
      (ChatNetwork.slack, '2fa_code') => l10n.bridgeHintEmailCode(
        network.label,
      ),
      (ChatNetwork.bluesky, 'password') => l10n.bridgeHintBlueskyPassword,
      (ChatNetwork.simplex, 'username') => l10n.bridgeHintSimplexName,
      (_, '2fa_code') => l10n.bridgeHintCode(network.label),
      _ => null,
    };

/// [text] as a phone number a bridge takes, or null when it is none: a
/// handle, a name, a number without its country code.
String? phoneNumberIn(String? text) {
  final number = text?.replaceAll(RegExp(r'[\s()\-]'), '');
  if (number == null) return null;
  return RegExp(r'^\+[1-9]\d{6,14}$').hasMatch(number) ? number : null;
}

/// The phone number [login] was signed in with, when the bridge still knows
/// it: what signing in again asks for.
String? phoneNumberOf(BridgeLogin? login) =>
    phoneNumberIn(login?.phone) ?? phoneNumberIn(login?.name);

/// Whether an attempt failed only because its code ran out, so that a new code
/// is all it takes.
bool isExpiredCode({String? errorCode, BridgeLoginProblem? problem}) {
  final code = errorCode?.toUpperCase() ?? '';
  return problem == BridgeLoginProblem.timedOut ||
      code.endsWith('LOGIN_TIMEOUT') ||
      code.endsWith('LOGIN_TIMED_OUT') ||
      code.endsWith('PAIR_TIMEOUT') ||
      code.endsWith('PAIR_QR_TIMEOUT') ||
      code.endsWith('PHONE_CODE_EXPIRED') ||
      code.endsWith('DEVICE_LINK_CODE_INVALID');
}

/// A friendly sentence for why an attempt failed.
///
/// Keyed by the bridge's error code first — those are stable and specific —
/// then by what the session itself knows. The bridge's own sentence is never
/// thrown away: the screen keeps it under "Details".
String friendlyLoginError(
  AppL10n l10n,
  ChatNetwork network, {
  String? errorCode,
  BridgeFailure? failure,
  BridgeLoginProblem? problem,
  String? details,
}) {
  final code = errorCode?.toUpperCase() ?? '';
  final name = network.label;
  // Some bridges answer every failed step with one generic code and keep
  // the network's reason in the text, so that is read too.
  final said = details ?? '';
  if (said.contains('AuthFactorTokenRequired')) {
    return l10n.bridgeErrorAppPassword(name);
  }
  if (said.contains('Invalid identifier or password')) {
    return l10n.bridgeErrorPassword;
  }
  if (isExpiredCode(errorCode: errorCode, problem: problem)) {
    return l10n.bridgeErrorExpired;
  }
  if (code.contains('RATE_LIMIT') || code.contains('FLOOD')) {
    return l10n.bridgeErrorRateLimited(name);
  }
  if (code.contains('PHONE_NUMBER')) return l10n.bridgeErrorPhoneNumber;
  if (code.endsWith('PHONE_CODE_INVALID')) return l10n.bridgeErrorCode;
  if (code.endsWith('INVALID_PASSWORD')) return l10n.bridgeErrorPassword;
  if (code.endsWith('DEVICE_LIMIT_REACHED')) {
    return l10n.bridgeErrorDeviceLimit(name);
  }
  if (code.endsWith('PAIR_INCORRECT_EMOJI')) return l10n.bridgeErrorWrongEmoji;
  if (code.endsWith('PAIR_NO_DEVICES') ||
      code.endsWith('PAIR_PHONE_NOT_FOUND') ||
      code.endsWith('PAIR_PHONE_INACTIVE') ||
      code.endsWith('PAIR_INIT_TIMEOUT')) {
    return l10n.bridgeErrorNoPhone(name);
  }
  if (code == BridgeCommandClient.errorTooManyLogins ||
      code == 'FI.MAU.BRIDGE.TOO_MANY_LOGINS') {
    return l10n.bridgeErrorTooManyLogins(name);
  }
  if (code == BridgeCommandClient.errorAlreadyLoggedIn) {
    return l10n.bridgeErrorAlreadyConnected(name);
  }
  if (code == BridgeCommandClient.errorNeedsBrowser) {
    return l10n.bridgeFlowCookiesBody;
  }
  if (code.contains('CAPTCHA') || code.contains('CHECKPOINT')) {
    return l10n.bridgeErrorCaptcha(name);
  }
  if (code == BridgeCommandClient.errorNoPermission ||
      failure == BridgeFailure.rejected) {
    return l10n.bridgeErrorNotAllowed(name);
  }
  // Silence in the bot's chat is not the same as a server that cannot be
  // reached: the bot may be up and ignoring that chat.
  if (code == BridgeCommandClient.errorNoReply) {
    return l10n.bridgeErrorNoReply(name);
  }
  // No answer at all is as likely the phone's connection as the server, so
  // it is not blamed on either.
  if (failure == BridgeFailure.unreachable ||
      failure == BridgeFailure.timeout) {
    return l10n.bridgeErrorNoConnection(name);
  }
  if (problem == BridgeLoginProblem.ended) return l10n.bridgeErrorEnded;
  if (failure == BridgeFailure.unavailable ||
      failure == BridgeFailure.notFound) {
    return l10n.bridgeErrorOffline(name);
  }
  if (problem == BridgeLoginProblem.unsupportedStep) {
    return l10n.bridgeErrorUnsupported(name);
  }
  return l10n.bridgeErrorGeneric(name);
}
