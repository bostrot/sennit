import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/bridges/bridge_guides.dart';
import 'package:weft/l10n/gen/app_l10n_en.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';

/// The table that turns a bridge's flow ids into plain choices.
///
/// Data, so tested as data: each network's real flow list, as its bridge
/// reports it, in and the methods a person sees out.
void main() {
  final l10n = AppL10nEn();

  List<(String, LoginMethodKind, bool, bool)> methods(
    ChatNetwork network,
    List<String> ids, {
    bool browser = false,
  }) => [
    for (final m in loginMethodsFor(network, [
      for (final id in ids) BridgeLoginFlow(id: id, name: id),
    ], browser: browser))
      (m.flow.id, m.kind, m.recommended, m.advanced),
  ];

  test('WhatsApp: QR recommended, the phone flow is a pairing code', () {
    expect(methods(ChatNetwork.whatsapp, ['phone', 'qr']), [
      ('qr', LoginMethodKind.qr, true, false),
      ('phone', LoginMethodKind.pairingCode, false, false),
    ]);
  });

  test('SimpleX: the new profile is the only way in, named in words', () {
    expect(methods(ChatNetwork.simplex, ['new-profile']), [
      ('new-profile', LoginMethodKind.newProfile, false, false),
    ]);
    final method = loginMethodsFor(ChatNetwork.simplex, const [
      BridgeLoginFlow(id: 'new-profile', name: 'New SimpleX profile'),
    ]).single;
    expect(
      methodTitle(l10n, ChatNetwork.simplex, method),
      'New SimpleX profile',
    );
    expect(
      methodSubtitle(l10n, ChatNetwork.simplex, method),
      l10n.bridgeMethodNewProfileSubtitle,
    );
  });

  test('Steam: the QR code leads, the password is folded away', () {
    // As matrix-steam-bridge 1.5.0 lists its flows.
    final offered = loginMethodsFor(ChatNetwork.steam, const [
      BridgeLoginFlow(
        id: 'password',
        name: 'Username/Password',
        description: 'Log in with your Steam username and password',
      ),
      BridgeLoginFlow(
        id: 'qr',
        name: 'QR Code',
        description: 'Log in by scanning a QR code with your Steam mobile app',
      ),
    ]);
    expect(
      [for (final m in offered) (m.flow.id, m.kind, m.advanced)],
      [
        ('qr', LoginMethodKind.qr, false),
        ('password', LoginMethodKind.password, true),
      ],
    );
    expect(
      connectNeeds(l10n, ChatNetwork.steam, onPhone: false, browser: true),
      l10n.connectNeedsScan,
    );
  });

  group('on a phone', () {
    List<(String, bool, bool, bool)> onPhone(
      ChatNetwork network,
      List<String> ids, {
      bool browser = true,
    }) => [
      for (final m in loginMethodsFor(
        network,
        [for (final id in ids) BridgeLoginFlow(id: id, name: id)],
        browser: browser,
        onPhone: true,
      ))
        (m.flow.id, m.sameDevice, m.otherDevice, m.advanced),
    ];

    test('WhatsApp: the pairing code leads, the QR needs another device', () {
      expect(onPhone(ChatNetwork.whatsapp, ['qr', 'phone']), [
        ('phone', true, false, false),
        ('qr', false, true, false),
      ]);
    });

    test('Telegram: the phone number leads', () {
      expect(onPhone(ChatNetwork.telegram, ['phone', 'qr', 'bot']), [
        ('phone', true, false, false),
        ('qr', false, true, false),
        ('bot', false, false, true),
      ]);
    });

    test('Google Messages: the QR leads, the Google account beside it', () {
      // Google refuses most sign-ins inside an app, so it does not lead.
      expect(onPhone(ChatNetwork.gmessages, ['google']), [
        ('qr', false, true, false),
        ('google', false, false, false),
      ]);
      expect(
        onPhone(ChatNetwork.gmessages, ['google'], browser: false),
        [('qr', false, true, false), ('google', false, false, true)],
        reason: 'without a browser the Google sign-in is a dead end',
      );
    });

    test('LINE: e-mail and password lead', () {
      expect(
        onPhone(ChatNetwork.line, [
          'dev.highest.matrix.line.qr_login',
          'dev.highest.matrix.line.email_login',
        ]),
        [
          ('dev.highest.matrix.line.email_login', true, false, false),
          ('dev.highest.matrix.line.qr_login', false, true, false),
        ],
      );
    });

    test(
      'Signal: the QR is all there is, and is not started as same-phone',
      () {
        expect(onPhone(ChatNetwork.signal, ['qr']), [
          ('qr', false, true, false),
        ]);
      },
    );

    test('Steam: the QR leads, the password is beside it', () {
      expect(onPhone(ChatNetwork.steam, ['password', 'qr']), [
        ('qr', false, true, false),
        ('password', false, false, false),
      ]);
    });

    test('the QR says it needs another device', () {
      final qr = loginMethodsFor(ChatNetwork.whatsapp, const [
        BridgeLoginFlow(id: 'qr', name: 'QR'),
        BridgeLoginFlow(id: 'phone', name: 'Pairing code'),
      ], onPhone: true).last;
      expect(
        methodTitle(l10n, ChatNetwork.whatsapp, qr),
        l10n.bridgeMethodQrOtherDeviceTitle,
      );
    });
  });

  test('Signal: the one QR, nothing to recommend it over', () {
    expect(methods(ChatNetwork.signal, ['qr']), [
      ('qr', LoginMethodKind.qr, false, false),
    ]);
  });

  test('Telegram: manual hidden, bot token advanced', () {
    expect(methods(ChatNetwork.telegram, ['phone', 'qr', 'bot', 'manual']), [
      ('qr', LoginMethodKind.qr, true, false),
      ('phone', LoginMethodKind.phone, false, false),
      ('bot', LoginMethodKind.bot, false, true),
    ]);
  });

  test('Google Messages: QR added back, the Google sign-in advanced', () {
    expect(methods(ChatNetwork.gmessages, ['google']), [
      ('qr', LoginMethodKind.qr, false, false),
      ('google', LoginMethodKind.google, false, true),
    ]);
  });

  test('Google Messages through the chat: no unlisted QR', () {
    expect(
      loginMethodsFor(ChatNetwork.gmessages, const [
        BridgeLoginFlow(id: 'google', name: 'google'),
      ], withUnlisted: false).map((m) => m.flow.id),
      ['google'],
    );
  });

  test('Instagram without a browser: password only, the rest folded', () {
    expect(
      methods(ChatNetwork.instagram, [
        'instagram',
        'instagram-password',
        'android',
      ]),
      [
        ('instagram-password', LoginMethodKind.password, false, false),
        ('instagram', LoginMethodKind.browser, false, true),
        ('android', LoginMethodKind.password, false, true),
      ],
    );
  });

  test('Instagram with a browser: password first, the website beside it', () {
    final offered = loginMethodsFor(ChatNetwork.instagram, const [
      BridgeLoginFlow(id: 'instagram', name: 'Cookies'),
      BridgeLoginFlow(id: 'instagram-password', name: 'Native Web'),
      BridgeLoginFlow(id: 'android', name: 'Native Android'),
    ], browser: true);
    expect(
      [
        for (final m in offered)
          (m.flow.id, m.recommended, m.advanced, m.inAppBrowser),
      ],
      [
        ('instagram-password', true, false, false),
        ('instagram', false, false, true),
        ('android', false, true, false),
      ],
    );
    expect(
      methodSubtitle(l10n, ChatNetwork.instagram, offered[1]),
      l10n.bridgeMethodBrowserSubtitleInApp('Instagram'),
    );
  });

  test('Messenger with a browser: messenger.com is an everyday way', () {
    expect(
      methods(ChatNetwork.messenger, [
        'facebook',
        'messenger',
        'messenger-lite',
        'messenger-lite-android',
      ], browser: true).map((m) => (m.$1, m.$4)),
      [
        ('messenger-lite', false),
        ('messenger', false),
        ('messenger-lite-android', true),
        ('facebook', true),
      ],
    );
  });

  test('Messenger: the Lite password flow leads', () {
    expect(
      methods(ChatNetwork.messenger, [
        'facebook',
        'messenger',
        'messenger-lite',
        'messenger-lite-android',
      ]).first,
      ('messenger-lite', LoginMethodKind.password, false, false),
    );
  });

  test('Discord: QR first, token advanced', () {
    expect(methods(ChatNetwork.discord, ['qr', 'token']), [
      ('qr', LoginMethodKind.qr, false, false),
      ('token', LoginMethodKind.token, false, true),
    ]);
  });

  // The bridge's own order, as mautrix-mattermost lists its flows.
  const mmFlows = ['mm-login-pat', 'mm-login-password', 'mm-login-cookie'];

  test('Mattermost with a browser: its own page leads, tokens folded', () {
    expect(
      methods(ChatNetwork.mattermost, [
        ...mmFlows,
        'mm-login-webview',
      ], browser: true),
      [
        ('mm-login-webview', LoginMethodKind.browser, true, false),
        ('mm-login-password', LoginMethodKind.password, false, false),
        ('mm-login-pat', LoginMethodKind.other, false, true),
        ('mm-login-cookie', LoginMethodKind.other, false, true),
      ],
    );
  });

  test('Mattermost without a browser: the password, the page folded', () {
    expect(methods(ChatNetwork.mattermost, [...mmFlows, 'mm-login-webview']), [
      ('mm-login-webview', LoginMethodKind.browser, false, true),
      ('mm-login-password', LoginMethodKind.password, false, false),
      ('mm-login-pat', LoginMethodKind.other, false, true),
      ('mm-login-cookie', LoginMethodKind.other, false, true),
    ]);
  });

  test('Mattermost: the pasted cookie is not a second browser sign-in', () {
    final offered = loginMethodsFor(ChatNetwork.mattermost, const [
      BridgeLoginFlow(
        id: 'mm-login-pat',
        name: 'Login with Personal Access Token',
      ),
      BridgeLoginFlow(
        id: 'mm-login-cookie',
        name: 'Login with Browser Cookie (SSO)',
      ),
      BridgeLoginFlow(id: 'mm-login-webview', name: 'Browser Window (SSO)'),
    ], browser: true);
    expect(
      [for (final m in offered) methodTitle(l10n, ChatNetwork.mattermost, m)],
      [
        'Sign in on the Mattermost website',
        'Login with Personal Access Token',
        'Login with Browser Cookie (SSO)',
      ],
    );
    expect(offered.where((m) => m.inAppBrowser).map((m) => m.flow.id), [
      'mm-login-webview',
    ]);
  });

  // As mautrix-kleinanzeigen lists its flows.
  const kaFlows = ['browser', 'password', 'cookie'];

  test('Kleinanzeigen with a browser: its own page leads, cookie folded', () {
    expect(methods(ChatNetwork.kleinanzeigen, kaFlows, browser: true), [
      ('browser', LoginMethodKind.browser, true, false),
      ('password', LoginMethodKind.password, false, false),
      ('cookie', LoginMethodKind.other, false, true),
    ]);
  });

  test('Kleinanzeigen without a browser: the password, the page folded', () {
    expect(methods(ChatNetwork.kleinanzeigen, kaFlows), [
      ('browser', LoginMethodKind.browser, false, true),
      ('password', LoginMethodKind.password, false, false),
      ('cookie', LoginMethodKind.other, false, true),
    ]);
  });

  // As mautrix-linkedin lists its flows.
  const liFlows = ['cookies', 'password'];

  test('LinkedIn with a browser: its own page leads, password second', () {
    expect(methods(ChatNetwork.linkedin, liFlows, browser: true), [
      ('cookies', LoginMethodKind.browser, true, false),
      ('password', LoginMethodKind.password, false, false),
    ]);
  });

  test('LinkedIn without a browser: the password, the page folded', () {
    expect(methods(ChatNetwork.linkedin, liFlows), [
      ('cookies', LoginMethodKind.browser, false, true),
      ('password', LoginMethodKind.password, false, false),
    ]);
  });

  test('a network with only browser sign-ins still shows them', () {
    expect(methods(ChatNetwork.linkedin, ['cookies']), [
      ('cookies', LoginMethodKind.browser, false, true),
    ]);
  });

  // As mautrix-slack (v26.11) lists its flows.
  const slackFlows = ['email', 'token', 'app'];

  test('Slack with a browser: its own page leads, the app folded', () {
    expect(methods(ChatNetwork.slack, slackFlows, browser: true), [
      ('token', LoginMethodKind.browser, true, false),
      ('email', LoginMethodKind.email, false, false),
      ('app', LoginMethodKind.bot, false, true),
    ]);
  });

  test('Slack without a browser: the e-mailed code is the way in', () {
    expect(methods(ChatNetwork.slack, slackFlows), [
      ('token', LoginMethodKind.browser, false, true),
      ('email', LoginMethodKind.email, false, false),
      ('app', LoginMethodKind.bot, false, true),
    ]);
  });

  test('X: Google and Apple never offered, its own page first', () {
    expect(
      methods(ChatNetwork.twitter, [
        'cookies',
        'password',
        'google',
        'apple',
      ], browser: true),
      [
        ('cookies', LoginMethodKind.browser, true, false),
        ('password', LoginMethodKind.password, false, false),
      ],
    );
  });

  test('LINE: the QR scan leads, e-mail and password second', () {
    expect(
      methods(ChatNetwork.line, [
        'dev.highest.matrix.line.qr_login',
        'dev.highest.matrix.line.email_login',
      ]),
      [
        ('dev.highest.matrix.line.qr_login', LoginMethodKind.qr, true, false),
        (
          'dev.highest.matrix.line.email_login',
          LoginMethodKind.password,
          false,
          false,
        ),
      ],
    );
  });

  test('Bluesky: the one password flow', () {
    expect(methods(ChatNetwork.bluesky, ['password']), [
      ('password', LoginMethodKind.password, false, false),
    ]);
  });

  test('flows nobody named are classified from their words', () {
    LoginMethodKind kind(String name, [String? description]) => classifyFlow(
      BridgeLoginFlow(id: 'x', name: name, description: description),
    );
    expect(kind('QR code'), LoginMethodKind.qr);
    expect(kind('Cookies'), LoginMethodKind.browser);
    expect(kind('Phone number'), LoginMethodKind.phone);
    expect(kind('Password', 'Log in with username'), LoginMethodKind.password);
    expect(kind('Bot'), LoginMethodKind.bot);
    expect(
      kind('Email', 'Sign in with your email address'),
      LoginMethodKind.email,
    );
    expect(
      kind('Password', 'Your username or email and password'),
      LoginMethodKind.password,
    );
    expect(kind('Something new'), LoginMethodKind.other);
  });

  group('errors', () {
    String say({String? code, BridgeFailure? failure}) => friendlyLoginError(
      l10n,
      ChatNetwork.telegram,
      errorCode: code,
      failure: failure,
    );

    test('expired codes', () {
      expect(
        say(code: 'FI.MAU.WHATSAPP.LOGIN_TIMEOUT'),
        l10n.bridgeErrorExpired,
      );
      expect(
        say(code: 'FI.MAU.TELEGRAM.PHONE_CODE_EXPIRED'),
        l10n.bridgeErrorExpired,
      );
    });

    test('wrong input', () {
      expect(
        say(code: 'FI.MAU.TELEGRAM.PHONE_CODE_INVALID'),
        l10n.bridgeErrorCode,
      );
      expect(
        say(code: 'FI.MAU.WHATSAPP.PHONE_NUMBER_TOO_SHORT'),
        l10n.bridgeErrorPhoneNumber,
      );
      expect(
        say(code: 'FI.MAU.TELEGRAM.INVALID_PASSWORD'),
        l10n.bridgeErrorPassword,
      );
    });

    test('a Bluesky account that asks for an email code', () {
      String bluesky(String details) => friendlyLoginError(
        l10n,
        ChatNetwork.bluesky,
        errorCode: 'M_UNKNOWN',
        details: details,
      );
      expect(
        bluesky(
          'Internal error in login step: failed to create session: XRPC '
          'ERROR 401: AuthFactorTokenRequired: A sign in code has been sent '
          'to your email address',
        ),
        l10n.bridgeErrorAppPassword('Bluesky'),
      );
      expect(
        bluesky(
          'Internal error in login step: failed to create session: XRPC '
          'ERROR 401: AuthenticationRequired: Invalid identifier or password',
        ),
        l10n.bridgeErrorPassword,
      );
      expect(
        bluesky('Internal error in login step'),
        l10n.bridgeErrorGeneric('Bluesky'),
      );
    });

    test('limits and refusals', () {
      expect(
        say(code: 'FI.MAU.TELEGRAM.FLOOD_WAIT'),
        l10n.bridgeErrorRateLimited('Telegram'),
      );
      expect(
        say(code: BridgeCommandClient.errorTooManyLogins),
        l10n.bridgeErrorTooManyLogins('Telegram'),
      );
      expect(
        say(failure: BridgeFailure.rejected),
        l10n.bridgeErrorNotAllowed('Telegram'),
      );
    });

    test('a bridge that is down', () {
      expect(
        say(failure: BridgeFailure.unavailable),
        l10n.bridgeErrorOffline('Telegram'),
      );
    });

    test('no answer at all is not blamed on the server', () {
      for (final failure in [
        BridgeFailure.unreachable,
        BridgeFailure.timeout,
      ]) {
        expect(say(failure: failure), l10n.bridgeErrorNoConnection('Telegram'));
      }
    });

    test('anything else gets the generic sentence', () {
      expect(say(code: 'M_UNKNOWN'), l10n.bridgeErrorGeneric('Telegram'));
    });
  });

  test('every guided network has phone steps for its QR', () {
    for (final network in [
      ChatNetwork.whatsapp,
      ChatNetwork.signal,
      ChatNetwork.telegram,
      ChatNetwork.gmessages,
      ChatNetwork.discord,
    ]) {
      expect(phoneSteps(l10n, network, 'qr'), hasLength(greaterThan(1)));
    }
    expect(phoneSteps(l10n, ChatNetwork.slack, 'qr'), hasLength(1));
    expect(phoneSteps(l10n, ChatNetwork.slack, 'nothing'), isNull);
  });
}
