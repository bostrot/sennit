import 'dart:async';

import 'package:test/test.dart';
import 'package:weft_bridges/weft_bridges.dart';

/// A bridge bot that answers commands with what mautrix-go writes.
///
/// The replies are copied from `bridgev2/commands/login.go` (and the legacy
/// `commands.go` of mautrix-discord), so what is asserted is that a real bot's
/// words become the right steps — not that a stub agrees with itself.
class _FakeBot implements BridgeBotChannel {
  _FakeBot(this.reply, {this.existing = true});

  /// What the bot says back to a command, in order.
  final List<BotMessage> Function(String command, _FakeBot bot) reply;

  bool existing;
  bool opened = false;
  final List<String> sent = [];
  final _messages = StreamController<BotMessage>.broadcast();
  int _ids = 0;

  String nextId() => '\$e${_ids++}';

  /// Says something unprompted, the way the bot follows up a QR scan.
  void say(List<BotMessage> messages) {
    for (final message in messages) {
      _messages.add(message);
    }
  }

  @override
  Future<bool> exists() async => existing;

  @override
  Future<void> open() async {
    opened = true;
    existing = true;
  }

  bool closed = false;

  @override
  Future<void> send(String text) async {
    if (closed) throw StateError('closed');
    sent.add(text);
    final answers = reply(text, this);
    // Asynchronously, as a homeserver would deliver them.
    scheduleMicrotask(() => say(answers));
  }

  @override
  Stream<BotMessage> get messages => _messages.stream;

  @override
  Future<void> close() {
    closed = true;
    return _messages.close();
  }
}

BotMessage _text(_FakeBot bot, String body, {String? html}) =>
    BotMessage(eventId: bot.nextId(), body: body, formattedBody: html);

BotMessage _image(_FakeBot bot, String data, {String? replaces}) => BotMessage(
  eventId: bot.nextId(),
  body: data,
  isImage: true,
  replaces: replaces,
);

BridgeCommandClient _client(_FakeBot bot) => BridgeCommandClient(
  channel: bot,
  replyTimeout: const Duration(milliseconds: 300),
  waitTimeout: const Duration(milliseconds: 300),
  settle: const Duration(milliseconds: 30),
);

void main() {
  group('dialect and status', () {
    test('looking at status never opens a chat that does not exist', () async {
      final bot = _FakeBot((_, _) => const [], existing: false);
      final client = _client(bot);
      addTearDown(client.dispose);

      final whoami = await client.whoami();

      expect(whoami.logins, isEmpty);
      expect(bot.opened, isFalse);
      expect(bot.sent, isEmpty);
    });

    test('bridgev2 list-logins becomes accounts with their state', () async {
      final bot = _FakeBot(
        (command, bot) => [
          if (command == 'list-logins')
            _text(
              bot,
              '\n\n* `4915112345678` (+4915112345678) - `CONNECTED`\n'
              '* `4917000000000` (+4917000000000) - `BAD_CREDENTIALS`',
            ),
        ],
      );
      final client = _client(bot);
      addTearDown(client.dispose);

      final whoami = await client.whoami();

      expect(client.dialect, BotDialect.bridgev2);
      expect(whoami.logins.map((l) => l.id), [
        '4915112345678',
        '4917000000000',
      ]);
      expect(whoami.logins.first.state, BridgeLoginState.connected);
      expect(whoami.logins.last.state, BridgeLoginState.badCredentials);
    });

    test('a first command the bot missed is sent once more', () async {
      final bot = _FakeBot(
        (command, bot) => [
          if (command == 'list-logins' && bot.sent.length > 1)
            _text(bot, "You're not logged in"),
        ],
      );
      final client = _client(bot);
      addTearDown(client.dispose);

      expect((await client.whoami()).logins, isEmpty);
      expect(bot.sent, ['list-logins', 'list-logins']);
    });

    test('a bot that stays silent is asked twice, then reported', () async {
      final bot = _FakeBot((_, _) => const []);
      final client = _client(bot);
      addTearDown(client.dispose);

      await expectLater(
        client.loginFlows(),
        throwsA(
          isA<BridgeException>().having(
            (e) => e.errorCode,
            'errorCode',
            BridgeCommandClient.errorNoReply,
          ),
        ),
      );
      expect(bot.sent, ['list-logins', 'list-logins']);
    });

    test(
      'the second answer of a slow bot is not taken for the flows',
      () async {
        final bot = _FakeBot(
          (command, bot) => [
            if (command.startsWith('login ')) ...[
              _text(bot, "You're not logged in"),
              _text(
                bot,
                'Invalid login flow `sennit-list-flows`. Available options:\n\n'
                '* `qr` - Scan a QR code',
              ),
            ] else if (bot.sent.length > 1)
              _text(bot, "You're not logged in"),
          ],
        );
        final client = _client(bot);
        addTearDown(client.dispose);

        expect((await client.loginFlows()).map((f) => f.id), ['qr']);
      },
    );

    test('list-logins tells the user signing out from the network', () async {
      final bot = _FakeBot(
        (command, bot) => [
          if (command == 'list-logins')
            _text(
              bot,
              '* `1` (+49 30 000001) - `LOGGED_OUT`\n'
              '* `2` (+49 30 000002) - `BAD_CREDENTIALS`',
            ),
        ],
      );
      final client = _client(bot);
      addTearDown(client.dispose);

      final logins = (await client.whoami()).logins;
      expect(logins.first.signedOutByUser, isTrue);
      expect(logins.last.signedOutByUser, isFalse);
    });

    test('"Unknown command" marks a legacy bot, asked with ping', () async {
      final bot = _FakeBot(
        (command, bot) => [
          if (command == 'list-logins')
            _text(bot, 'Unknown command, use the `help` command for help.'),
          if (command == 'ping')
            _text(bot, "You're logged in as @anna (`123456789`)"),
        ],
      );
      final client = _client(bot);
      addTearDown(client.dispose);

      final whoami = await client.whoami();

      expect(client.dialect, BotDialect.legacy);
      expect(whoami.logins.single.label, 'anna');
      expect(whoami.logins.single.state, BridgeLoginState.connected);
    });

    // Live, against mautrix-signal: the greeting lands first, the real
    // answer to `list-logins` a moment later — after the next command has
    // gone out, where it used to be read as that command's answer.
    test('the greeting in a new chat is not an answer', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          Timer(const Duration(milliseconds: 40), () {
            bot.say([_text(bot, "You're not logged in")]);
          });
          return [
            _text(
              bot,
              "Hello, I'm a Signal bridge bot.\n\nUse `help` for help or "
              '`login` to log in.\n\nThis room has been marked as your '
              'management room.',
            ),
          ];
        }
        Timer(const Duration(milliseconds: 80), () {
          bot.say([
            _text(
              bot,
              'Invalid login flow `sennit-list-flows`. Available options:\n\n'
              '* `qr` - Scan a QR code to pair the bridge to your Signal app',
            ),
          ]);
        });
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final flows = await client.loginFlows();
      expect(flows.map((f) => f.id), ['qr']);
    });

    test('a bot that never answers is a timeout, not a hang', () async {
      final bot = _FakeBot((_, _) => const []);
      final client = _client(bot);
      addTearDown(client.dispose);

      await expectLater(
        client.whoami(),
        throwsA(
          isA<BridgeException>().having(
            (e) => e.failure,
            'failure',
            BridgeFailure.timeout,
          ),
        ),
      );
    });
  });

  group('flows', () {
    test('listed without starting one', () async {
      final bot = _FakeBot(
        (command, bot) => [
          if (command == 'list-logins') _text(bot, "You're not logged in"),
          if (command.startsWith('login '))
            _text(
              bot,
              'Invalid login flow `sennit-list-flows`. Available options:\n\n'
              '* `qr` - Scan a QR code to pair the bridge to your WhatsApp account\n'
              '* `phone` - Input your phone number to get a pairing code, to '
              'pair the bridge to your WhatsApp account\n',
            ),
        ],
      );
      final client = _client(bot);
      addTearDown(client.dispose);

      final flows = await client.loginFlows();

      expect(flows.map((f) => f.id), ['qr', 'phone']);
      expect(flows.first.description, startsWith('Scan a QR code'));
      expect(bot.sent, ['list-logins', 'login sennit-list-flows']);
    });

    test('at the login limit, listed through relogin', () async {
      final bot = _FakeBot(
        (command, bot) => [
          if (command == 'list-logins')
            _text(bot, '* `111` (Anna) - `BAD_CREDENTIALS`'),
          if (command == 'login sennit-list-flows')
            _text(
              bot,
              'You have reached the maximum number of logins (1). Please '
              'logout from an existing login before creating a new one.',
            ),
          if (command == 'relogin 111 sennit-list-flows')
            _text(
              bot,
              'Invalid login flow `sennit-list-flows`. Available options:\n\n'
              '* `qr` - Scan a QR code to pair the bridge to your Signal app\n',
            ),
        ],
      );
      final client = _client(bot);
      addTearDown(client.dispose);

      expect((await client.loginFlows()).single.id, 'qr');
    });

    test('a legacy bot offers QR and token', () async {
      final bot = _FakeBot(
        (command, bot) => [
          _text(bot, 'Unknown command, use the `help` command for help.'),
        ],
      );
      final client = _client(bot);
      addTearDown(client.dispose);

      expect((await client.loginFlows()).map((f) => f.id), ['qr', 'token']);
    });
  });

  group('WhatsApp QR through the chat', () {
    test('QR, two refreshes by edit, scan, success', () async {
      late String qrEvent;
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command == 'login qr') {
          final image = _image(bot, '2@first');
          qrEvent = image.eventId;
          return [
            _text(
              bot,
              'Scan the QR code with the WhatsApp mobile app to log in',
            ),
            image,
          ];
        }
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final session = BridgeLoginSession(
        client: client,
        flowId: 'qr',
        pollInterval: const Duration(milliseconds: 10),
      );
      addTearDown(session.dispose);
      final shown = <String>[];
      session.updates.listen((s) {
        final data = s.currentStep?.displayData;
        if (data != null && (shown.isEmpty || shown.last != data)) {
          shown.add(data);
        }
      });

      final done = session.start();
      await _until(() => session.status == BridgeLoginStatus.waitingForRemote);
      expect(session.currentStep!.displayType, 'qr');
      expect(
        session.currentStep!.instructions,
        'Scan the QR code with the WhatsApp mobile app to log in',
      );

      bot.say([_image(bot, '2@second', replaces: qrEvent)]);
      await _until(() => shown.length == 2);
      bot.say([_image(bot, '2@third', replaces: qrEvent)]);
      await _until(() => shown.length == 3);
      bot.say([
        BotMessage(eventId: bot.nextId(), redacts: qrEvent),
        _text(bot, 'Successfully logged in as +4915112345678'),
      ]);
      await done;

      expect(shown, ['2@first', '2@second', '2@third']);
      expect(session.status, BridgeLoginStatus.complete);
      expect(session.refreshes, 2);
    });

    test('the QR expiring is a timeout error with WhatsApp\'s code', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command == 'login qr') return [_image(bot, '2@first')];
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);
      final session = BridgeLoginSession(client: client, flowId: 'qr');
      addTearDown(session.dispose);

      final done = session.start();
      await _until(() => session.status == BridgeLoginStatus.waitingForRemote);
      bot.say([
        _text(
          bot,
          'Login failed: Entering code or scanning QR timed out. Please try again.',
        ),
      ]);
      await done;

      expect(session.status, BridgeLoginStatus.failed);
      expect(session.errorCode, 'FI.MAU.WHATSAPP.LOGIN_TIMEOUT');
    });

    test('the Steam bridge\'s two ways to run out of time are one', () {
      for (final message in [
        'Login failed: QR code expired',
        'Login failed: QR authentication timed out',
      ]) {
        expect(
          BridgeCommandClient.knownErrorCode(message),
          'FI.MAU.BRIDGE.LOGIN_TIMED_OUT',
          reason: message,
        );
      }
    });
  });

  group('WhatsApp pairing code through the chat', () {
    test('phone prompt, code display, success', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command == 'login phone') {
          return [
            _text(
              bot,
              'Please enter your Phone number\nInclude the country code with +',
            ),
          ];
        }
        if (command == '+4915112345678') {
          return [
            _text(
              bot,
              'Input the pairing code in the WhatsApp mobile app to log in',
            ),
            _text(bot, 'ABCD-EFGH', html: '<code>ABCD-EFGH</code>'),
          ];
        }
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);
      final session = BridgeLoginSession(client: client, flowId: 'phone');
      addTearDown(session.dispose);

      await session.start();
      final field = session.currentStep!.fields.single;
      expect(field.type, 'phone_number');
      expect(field.name, 'Phone number');
      expect(field.description, 'Include the country code with +');

      final done = session.submitInput({field.id: '+49 151 12345678'});
      await _until(() => session.status == BridgeLoginStatus.waitingForRemote);
      expect(session.currentStep!.displayType, 'code');
      expect(session.currentStep!.displayData, 'ABCD-EFGH');
      expect(bot.sent.last, '+4915112345678');

      bot.say([_text(bot, 'Successfully logged in as +4915112345678')]);
      await done;
      expect(session.status, BridgeLoginStatus.complete);
    });
  });

  group('Telegram through the chat', () {
    test('phone, wrong code, right code, 2FA password', () async {
      var codeTries = 0;
      final bot = _FakeBot((command, bot) {
        switch (command) {
          case 'list-logins':
            return [_text(bot, "You're not logged in")];
          case 'login phone':
            return [_text(bot, 'Please enter your Phone number')];
          case '+4915112345678':
            return [
              _text(bot, 'Enter the login code Telegram sent you'),
              _text(bot, 'Please enter your Code'),
            ];
          case '11111' || '22222':
            codeTries++;
            if (codeTries == 1) {
              return [
                _text(bot, 'Incorrect code'),
                _text(bot, 'Please enter your Code'),
              ];
            }
            return [
              _text(bot, 'You have two-factor authentication enabled.'),
              _text(bot, 'Please enter your Password'),
            ];
          case 'hunter2':
            return [_text(bot, 'Successfully logged in as Anna (`777`)')];
        }
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);
      final session = BridgeLoginSession(client: client, flowId: 'phone');
      addTearDown(session.dispose);

      await session.start();
      await session.submitInput({'value': '+4915112345678'});
      final firstCode = session.currentStep!;
      expect(firstCode.fields.single.type, '2fa_code');
      expect(firstCode.instructions, 'Enter the login code Telegram sent you');

      await session.submitInput({'value': '11111'});
      expect(session.currentStep!.instructions, 'Incorrect code');
      expect(
        session.currentStep!.stepId,
        isNot(firstCode.stepId),
        reason: 'a repeated question is a new step, so the field clears',
      );

      await session.submitInput({'value': '22222'});
      expect(session.currentStep!.fields.single.isSecret, isTrue);
      expect(
        session.currentStep!.instructions,
        'You have two-factor authentication enabled.',
      );

      await session.submitInput({'value': 'hunter2'});
      expect(session.status, BridgeLoginStatus.complete);
    });

    test('"Invalid value" keeps the step open with the reason', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command == 'login phone') {
          return [_text(bot, 'Please enter your Phone number')];
        }
        return [_text(bot, 'Invalid value: phone number must start with +')];
      });
      final client = _client(bot);
      addTearDown(client.dispose);
      final session = BridgeLoginSession(client: client, flowId: 'phone');
      addTearDown(session.dispose);

      await session.start();
      final step = session.currentStep;
      await session.submitInput({'value': '0151 1234567'});

      expect(session.status, BridgeLoginStatus.waitingForUser);
      expect(session.problem, BridgeLoginProblem.invalidInput);
      expect(session.error, 'phone number must start with +');
      expect(session.currentStep, same(step));
    });
  });

  group('other steps', () {
    test('Google account cookies surface as a cookies step', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        return [
          _text(
            bot,
            'Enter a JSON object with your cookies, or a cURL command copied '
            'from browser devtools.',
          ),
          _text(bot, 'Login URL: <https://accounts.google.com/AccountChooser>'),
        ];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final step = await client.startLogin('google');

      expect(step.type, LoginStepType.cookies);
      expect(step.cookies!.url, 'https://accounts.google.com/AccountChooser');
      expect(client.supportsCookies, isFalse);
    });

    test('an emoji to tap is a display step', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        return [
          _text(bot, 'Tap the emoji on the Google Messages app on your phone'),
          _text(bot, '🦊'),
        ];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final step = await client.startLogin('qr');

      expect(step.type, LoginStepType.displayAndWait);
      expect(step.displayType, 'emoji');
      expect(step.displayData, '🦊');
    });

    test('already signed in and the login limit carry codes', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        return [
          _text(
            bot,
            'You have reached the maximum number of logins (1). Please logout '
            'from an existing login before creating a new one.',
          ),
        ];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      await expectLater(
        client.startLogin('qr'),
        throwsA(
          isA<BridgeException>().having(
            (e) => e.errorCode,
            'errorCode',
            BridgeCommandClient.errorTooManyLogins,
          ),
        ),
      );
    });

    test('a relogin names the account', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, '* `777` (Anna) - `BAD_CREDENTIALS`')];
        }
        return [_text(bot, 'Please enter your Phone number')];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      await client.startLogin('phone', reloginId: '777');

      expect(bot.sent.last, 'relogin 777 phone');
    });

    test('logout and cancel are the bot\'s own commands', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command.startsWith('logout')) return [_text(bot, 'Logged out')];
        return [_text(bot, 'Login cancelled.')];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      await client.logout('777');
      await client.cancelLogin('chat');

      expect(bot.sent, ['list-logins', 'logout 777', 'cancel']);
    });

    // Seen live against mautrix-whatsapp: the cancelled QR login reports its
    // own end a moment after "Login cancelled.", and that report clears the
    // chat's command state — so the next login has to start after it.
    // Live, mautrix-instagram's password flow through the chat.
    test('"Email or username" is a username field, not an email one', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        return [
          _text(bot, 'Enter your Instagram email or username and password.'),
          _text(
            bot,
            'Please enter your Email or username\n'
            'The email address or username for your Instagram account.',
          ),
        ];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final step = await client.startLogin('instagram-password');
      expect(step.fields.single.type, 'username');
      expect(step.fields.single.name, 'Email or username');
      expect(
        step.instructions,
        'Enter your Instagram email or username and password.',
      );
    });

    // bridgev2's words (bridgev2/commands/login.go) for a login left open,
    // e.g. by an app that closed while the bot waited for cookies.
    const ongoing =
        'You already have an ongoing login. You can use `cancel` to cancel it.';

    test('a login left open is cancelled, then this one starts', () async {
      var open = true;
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command == 'cancel') {
          open = false;
          return [_text(bot, 'Login cancelled.')];
        }
        if (command == 'login password') {
          return [
            _text(bot, open ? ongoing : 'Please enter your Email or phone'),
          ];
        }
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final step = await client.startLogin('password');

      expect(step.type, LoginStepType.userInput);
      expect(bot.sent, [
        'list-logins',
        'login password',
        'cancel',
        'login password',
      ]);
    });

    test('listing the flows also clears a login left open', () async {
      var open = true;
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command == 'cancel') {
          open = false;
          return [_text(bot, 'Login cancelled.')];
        }
        if (command.startsWith('login ')) {
          return [
            _text(
              bot,
              open
                  ? ongoing
                  : 'Invalid login flow `sennit-list-flows`. '
                        'Available options:\n\n'
                        '* `cookies` - Log in using cookies from linkedin.com\n'
                        '* `password` - Log in using your email and password',
            ),
          ];
        }
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final flows = await client.loginFlows();

      expect(flows.map((flow) => flow.id), ['cookies', 'password']);
      expect(bot.sent, [
        'list-logins',
        'login sennit-list-flows',
        'cancel',
        'login sennit-list-flows',
      ]);
    });

    test('a cancel sent as the sheet closes still reaches the bot', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'cancel') return [_text(bot, 'Login cancelled.')];
        return const [];
      });
      final client = _client(bot);

      unawaited(client.cancelLogin('chat'));
      client.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(bot.sent, ['cancel']);
    });

    test('a new login waits for a cancelled one to finish dying', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command == 'login qr') {
          return [
            _text(bot, 'Scan the QR code with the WhatsApp mobile app'),
            _image(bot, '2@abc'),
          ];
        }
        if (command == 'cancel') {
          Timer(const Duration(milliseconds: 20), () {
            bot.say([_text(bot, 'Login failed: context canceled')]);
          });
          return [_text(bot, 'Login cancelled.')];
        }
        if (command == 'login phone') {
          return [_text(bot, 'Please enter your Phone number')];
        }
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      await client.startLogin('qr');
      unawaited(client.cancelLogin('chat'));
      final step = await client.startLogin('phone');

      expect(step.type, LoginStepType.userInput);
      expect(step.fields.single.type, 'phone_number');
      expect(bot.sent, ['list-logins', 'login qr', 'cancel', 'login phone']);
    });

    test(
      'a late "context canceled" is not read as this login failing',
      () async {
        final bot = _FakeBot((command, bot) {
          if (command == 'list-logins') {
            return [_text(bot, "You're not logged in")];
          }
          return [
            _text(bot, 'Login failed: context canceled'),
            _text(bot, 'Please enter your Phone number'),
          ];
        });
        final client = _client(bot);
        addTearDown(client.dispose);

        final step = await client.startLogin('phone');
        expect(step.type, LoginStepType.userInput);
      },
    );

    test('"Unknown command" to an answer fails at once', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [_text(bot, "You're not logged in")];
        }
        if (command == 'login phone') {
          return [_text(bot, 'Please enter your Phone number')];
        }
        return [
          _text(bot, 'Unknown command, use the `help` command for help.'),
        ];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final step = await client.startLogin('phone');
      await expectLater(
        client.submitStep(
          loginId: step.loginId!,
          stepId: step.stepId,
          stepType: 'user_input',
          body: {'value': '+4915112345678'},
        ),
        throwsA(
          isA<BridgeException>().having(
            (e) => e.errorCode,
            'errorCode',
            BridgeCommandClient.errorLoginFailed,
          ),
        ),
      );
    });
  });

  group('legacy Discord', () {
    _FakeBot discord() => _FakeBot((command, bot) {
      if (command == 'list-logins') {
        return [
          _text(bot, 'Unknown command, use the `help` command for help.'),
        ];
      }
      if (command == 'login') {
        return [_image(bot, 'https://discord.com/ra/abc')];
      }
      if (command.startsWith('login-token user ')) {
        return [
          _text(bot, 'Connecting to Discord as user ID 123'),
          _text(bot, 'Successfully logged in as @anna'),
        ];
      }
      return const [];
    });

    // Live: mautrix-discord greets a new chat in three messages, the last
    // two arriving after the first command, and any of them taken as its
    // answer read the bot as bridgev2.
    test('the three-message greeting is not an answer', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [
            _text(bot, "Hello, I'm a Discord bridge bot."),
            _text(
              bot,
              'This room has been registered as your bridge '
              'management/status room.',
            ),
            _text(bot, 'Use `help` for help or `login` to log in.'),
            _text(bot, 'Unknown command, use the `help` command for help.'),
          ];
        }
        return const [];
      });
      final client = _client(bot);
      addTearDown(client.dispose);

      final flows = await client.loginFlows();
      expect(client.dialect, BotDialect.legacy);
      expect(flows.map((f) => f.id), ['qr', 'token']);
    });

    // Live: a chat the bridge does not have on record as the management room
    // drops bare commands without a word, and the screen waited 45 seconds
    // for "The bridge bot did not answer."
    test('with a prefix every command is heard in any chat', () async {
      final bot = _FakeBot((command, bot) {
        if (!command.startsWith('!discord ')) return const [];
        final bare = command.substring('!discord '.length);
        if (bare == 'list-logins') {
          return [
            _text(bot, 'Unknown command, use the `help` command for help.'),
          ];
        }
        if (bare == 'login') return [_image(bot, 'https://discord.com/ra/abc')];
        return const [];
      });
      final client = BridgeCommandClient(
        channel: bot,
        commandPrefix: '!discord',
        replyTimeout: const Duration(milliseconds: 300),
        settle: const Duration(milliseconds: 30),
      );
      addTearDown(client.dispose);

      final step = await client.startLogin('qr');

      expect(client.dialect, BotDialect.legacy);
      expect(step.displayData, 'https://discord.com/ra/abc');
      expect(bot.sent, ['!discord list-logins', '!discord login']);
    });

    test('silence is reported as no reply', () async {
      final bot = _FakeBot((_, _) => const []);
      final client = _client(bot);
      addTearDown(client.dispose);

      await expectLater(
        client.loginFlows(),
        throwsA(
          isA<BridgeException>()
              .having(
                (e) => e.errorCode,
                'errorCode',
                BridgeCommandClient.errorNoReply,
              )
              .having((e) => e.failure, 'failure', BridgeFailure.timeout),
        ),
      );
    });

    test('QR, then success after the scan', () async {
      final bot = discord();
      final client = _client(bot);
      addTearDown(client.dispose);
      final session = BridgeLoginSession(client: client, flowId: 'qr');
      addTearDown(session.dispose);

      final done = session.start();
      await _until(() => session.status == BridgeLoginStatus.waitingForRemote);
      expect(session.currentStep!.displayData, 'https://discord.com/ra/abc');
      bot.say([_text(bot, 'Successfully logged in as @anna')]);
      await done;

      expect(session.status, BridgeLoginStatus.complete);
      expect(bot.sent, ['list-logins', 'login']);
    });

    test('a token is asked for on screen and sent inline', () async {
      final bot = discord();
      final client = _client(bot);
      addTearDown(client.dispose);
      final session = BridgeLoginSession(client: client, flowId: 'token');
      addTearDown(session.dispose);

      await session.start();
      expect(session.currentStep!.fields.single.isSecret, isTrue);
      expect(bot.sent, ['list-logins'], reason: 'nothing typed yet');

      await session.submitInput({'token': 'mfa.secret'});

      expect(bot.sent.last, 'login-token user mfa.secret');
      expect(session.status, BridgeLoginStatus.complete);
    });

    test('a captcha refusal carries a code of its own', () async {
      final bot = _FakeBot((command, bot) {
        if (command == 'list-logins') {
          return [
            _text(bot, 'Unknown command, use the `help` command for help.'),
          ];
        }
        return [_image(bot, 'https://discord.com/ra/abc')];
      });
      final client = _client(bot);
      addTearDown(client.dispose);
      final session = BridgeLoginSession(client: client, flowId: 'qr');
      addTearDown(session.dispose);

      final done = session.start();
      await _until(() => session.status == BridgeLoginStatus.waitingForRemote);
      bot.say([
        _text(
          bot,
          'Error logging in: 400 captcha-required\n\nCAPTCHAs are currently '
          'not supported - use token login instead',
        ),
      ]);
      await done;

      expect(session.errorCode, 'CHAT.SENNIT.CAPTCHA');
    });
  });
}

/// Pumps the event loop until [condition] holds, for at most a second.
Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue, reason: 'condition never became true');
}
