import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'package:weft/features/bridges/bridge_browser_sign_in.dart';
import 'package:weft/features/bridges/bridge_external_sign_in.dart';
import 'package:weft/features/bridges/bridge_login_flow.dart';
import 'package:weft/features/bridges/sign_in_way_screen.dart';
import 'package:weft/app/localisation.dart';

/// Connecting a messenger, end to end, once per network.
///
/// What is asserted is the journey a person takes who has never heard of a
/// bridge: which ways in are offered and which one leads, what to tap on the
/// phone while a code is on screen, where a wrong code or an expired QR is
/// explained, and that it ends somewhere that says it worked. The bridge is a
/// scripted [BridgeLoginBackend] — the same interface the provisioning API and
/// the bot chat both stand behind — so each network's real step sequence can
/// be replayed, refusals and timeouts included.
class _FakeBridge implements BridgeLoginBackend {
  _FakeBridge(this.script, {this.flows = const []});

  /// One entry per start, submit or wait, in order: a [LoginStep] to return,
  /// a [BridgeException] to throw, or a [Completer] the test finishes itself.
  final List<Object> script;
  final List<BridgeLoginFlow> flows;

  /// Thrown by [loginFlows] when set.
  BridgeException? flowsError;

  final List<String> calls = [];
  final List<Map<String, Object?>?> bodies = [];
  final List<String> stepTypes = [];
  String? reloginId;
  int _next = 0;

  Future<LoginStep> _take() {
    if (_next >= script.length) return Completer<LoginStep>().future;
    final entry = script[_next++];
    return switch (entry) {
      final LoginStep step => Future.value(step),
      final BridgeException error => Future.error(error),
      final Completer<LoginStep> later => later.future,
      _ => throw StateError('bad script entry $entry'),
    };
  }

  /// What [whoami] answers: the accounts, or an exception to throw.
  Object accounts = const <BridgeLogin>[];

  @override
  Future<BridgeWhoami> whoami() async => switch (accounts) {
    final List<BridgeLogin> logins => BridgeWhoami(logins: logins),
    final BridgeException error => throw error,
    final other => throw StateError('bad accounts $other'),
  };

  @override
  Future<List<BridgeLoginFlow>> loginFlows() async {
    calls.add('flows');
    if (flowsError != null) throw flowsError!;
    return flows;
  }

  @override
  Future<LoginStep> startLogin(String flowId, {String? reloginId}) {
    calls.add('start $flowId');
    this.reloginId = reloginId;
    return _take();
  }

  @override
  Future<LoginStep> submitStep({
    required String loginId,
    required String stepId,
    required String stepType,
    String? txnId,
    Map<String, Object?>? body,
  }) {
    calls.add('submit $stepId');
    stepTypes.add(stepType);
    bodies.add(body);
    return _take();
  }

  @override
  Future<LoginStep> waitForStep({
    required String loginId,
    required String stepId,
    String? txnId,
  }) {
    calls.add('wait $stepId');
    return _take();
  }

  @override
  Future<void> cancelLogin(String loginId) async => calls.add('cancel');

  @override
  Future<void> logout(String loginId) async {}

  @override
  bool supportsCookies = false;

  @override
  bool acceptsUnlistedFlows = true;

  @override
  bool waitsOverRequest = false;

  @override
  void dispose() {}
}

LoginStep _input(
  String id,
  List<LoginInputField> fields, {
  String? instructions,
}) => LoginStep(
  stepId: id,
  type: LoginStepType.userInput,
  loginId: 'lg1',
  instructions: instructions,
  fields: fields,
);

LoginStep _display(String id, String type, String data) => LoginStep(
  stepId: id,
  type: LoginStepType.displayAndWait,
  loginId: 'lg1',
  displayType: type,
  displayData: data,
);

const _complete = LoginStep(
  stepId: 'done',
  type: LoginStepType.complete,
  loginId: 'lg1',
);

const _phoneField = LoginInputField(
  id: 'phone',
  type: 'phone_number',
  name: 'Phone number',
  pattern: r'^\+[1-9]\d{6,14}$',
);

const _codeField = LoginInputField(id: 'code', type: '2fa_code', name: 'Code');

const _passwordField = LoginInputField(
  id: 'password',
  type: 'password',
  name: 'Password',
);

const _waFlows = [
  BridgeLoginFlow(id: 'qr', name: 'QR'),
  BridgeLoginFlow(id: 'phone', name: 'Pairing code'),
];

const _tgFlows = [
  BridgeLoginFlow(id: 'phone', name: 'Phone Number'),
  BridgeLoginFlow(id: 'qr', name: 'QR Code'),
  BridgeLoginFlow(id: 'bot', name: 'Bot token'),
  BridgeLoginFlow(id: 'manual', name: 'Manual'),
];

const _igFlows = [
  BridgeLoginFlow(id: 'instagram', name: 'instagram.com'),
  BridgeLoginFlow(id: 'instagram-password', name: 'Instagram password'),
  BridgeLoginFlow(id: 'android', name: 'Instagram Android'),
];

Future<void> _pump(
  WidgetTester tester,
  _FakeBridge bridge,
  ChatNetwork network, {
  List<BridgeLoginFlow>? flows,
  String? reloginId,
  String? reloginPhone,
  BrowserSignIn? browserSignIn,
  ExternalSignIn? externalSignIn,
  bool onPhone = false,
  VoidCallback? onUseAdminRoom,
  Future<bool> Function(Uri url)? openUrl,
}) async {
  // Tall enough that a QR step's every line is built, as on a phone held
  // upright; the default test window is a landscape 800×600.
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: weftLocalizationsDelegates,
      theme: WeftTheme.build(),
      home: BridgeLoginFlowScreen(
        client: bridge,
        network: network,
        flows: flows,
        reloginId: reloginId,
        reloginPhone: reloginPhone,
        browserSignIn: browserSignIn,
        externalSignIn: externalSignIn,
        onPhone: onPhone,
        onUseAdminRoom: onUseAdminRoom,
        openUrl: openUrl,
      ),
    ),
  );
  await _settle(tester);
}

/// The text in the field the step shows first.
String _fieldText(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField).first).controller!.text;

/// Taps the link reading [text] inside whatever rich text holds it.
void _tapLink(WidgetTester tester, String text) {
  for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
    TapGestureRecognizer? found;
    rich.text.visitChildren((span) {
      if (span is TextSpan &&
          span.text == text &&
          span.recognizer is TapGestureRecognizer) {
        found = span.recognizer! as TapGestureRecognizer;
        return false;
      }
      return true;
    });
    if (found != null) {
      found!.onTap!();
      return;
    }
  }
  fail('no link reading "$text"');
}

/// The person's browser, scripted: offers [found] and signs in with
/// [result], or throws it when it is an exception.
class _FakeExternal implements ExternalSignIn {
  _FakeExternal(this.found, {this.result, this.confirmAs});

  final List<ExternalSignInProvider> found;
  final Object? result;
  final List<String> opened = [];

  /// The account to have the person confirm first, as a callback another
  /// app could have sent would; none for the sign-in's own sheet.
  final String? confirmAs;

  @override
  Future<List<ExternalSignInProvider>> providers(
    LoginCookiesParams params,
  ) async => found;

  @override
  Future<Map<String, String>?> signIn(
    LoginCookiesParams params,
    ExternalSignInProvider provider, {
    required ConfirmExternalAccount confirmAccount,
  }) async {
    opened.add(provider.id);
    final account = confirmAs;
    if (account != null &&
        !await confirmAccount(account, Uri.parse('https://mm.example.com'))) {
      return null;
    }
    final result = this.result;
    if (result is Exception) throw result;
    return result as Map<String, String>?;
  }
}

/// Lets the scripted bridge answer and the screen redraw. Not
/// `pumpAndSettle`: a step that waits on the phone spins until it is told
/// otherwise, and so never settles.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField).first, text);
  // "Get the code" under a number, "Continue" under anything else.
  await tester.tap(find.byType(FilledButton));
  await _settle(tester);
}

void main() {
  group('SimpleX', () {
    // As the SimpleX bridge lists its one flow and asks for a display name.
    const sxFlows = [
      BridgeLoginFlow(
        id: 'new-profile',
        name: 'New SimpleX profile',
        description: 'Create a SimpleX profile on this server.',
      ),
    ];
    final nameStep = _input(
      'com.bostrot.sennit.simplex.profile',
      const [
        LoginInputField(
          id: 'display_name',
          type: 'username',
          name: 'Display name',
        ),
      ],
      instructions: 'Choose the name your SimpleX contacts will see.',
    );

    testWidgets('says where messages are decrypted before anything exists', (
      tester,
    ) async {
      final bridge = _FakeBridge([nameStep, _complete], flows: sxFlows);
      await _pump(tester, bridge, ChatNetwork.simplex);

      // One way in, so no chooser: straight to the name, with both notes.
      expect(bridge.calls, ['flows', 'start new-profile']);
      expect(find.text('Your SimpleX name'), findsOneWidget);
      expect(
        find.textContaining('decrypted on your server, not on this device'),
        findsOneWidget,
      );
      expect(
        find.textContaining('creates a new SimpleX profile'),
        findsOneWidget,
      );

      await _type(tester, 'Ada');
      expect(bridge.bodies.single, {'display_name': 'Ada'});
      expect(find.text('SimpleX is connected'), findsOneWidget);
      expect(find.textContaining('Share your address'), findsOneWidget);
    });
  });

  group('Steam', () {
    const flows = [
      BridgeLoginFlow(id: 'password', name: 'Username/Password'),
      BridgeLoginFlow(id: 'qr', name: 'QR Code'),
    ];

    testWidgets('signs in with the QR code, approved in the app', (
      tester,
    ) async {
      final approved = Completer<LoginStep>();
      final bridge = _FakeBridge([
        _display('qr_display', 'qr', 'https://steam.example/q/1/2'),
        approved,
      ]);
      await _pump(tester, bridge, ChatNetwork.steam, flows: flows);
      if (bridge.calls.length == 1) {
        await tester.tap(find.text('Scan a QR code'));
      }
      await _settle(tester);

      expect(bridge.calls, contains('start qr'));
      expect(find.text('Scan this code with Steam'), findsOneWidget);
      expect(
        find.text('The code renews itself — just keep this screen open.'),
        findsNothing,
        reason: 'the bridge gives one code per attempt',
      );

      approved.complete(_complete);
      await _settle(tester);
      expect(find.text('Steam is connected'), findsOneWidget);
    });
  });

  group('WhatsApp', () {
    testWidgets('leads with the QR code and offers the pairing code', (
      tester,
    ) async {
      final bridge = _FakeBridge(const []);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);

      expect(find.text('How do you want to connect WhatsApp?'), findsOneWidget);
      expect(find.text('Scan a QR code'), findsOneWidget);
      expect(find.text('Recommended'), findsOneWidget);
      expect(find.text('Use a code instead of scanning'), findsOneWidget);
      expect(bridge.calls, isEmpty, reason: 'nothing starts until picked');
    });

    testWidgets('the QR code comes with what to tap on the phone', (
      tester,
    ) async {
      final refreshed = Completer<LoginStep>();
      final bridge = _FakeBridge([
        _display('fi.mau.whatsapp.login.qr', 'qr', '2@first'),
        refreshed,
      ]);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);
      await tester.tap(find.text('Scan a QR code'));
      await _settle(tester);

      expect(find.text('Scan this code with WhatsApp'), findsOneWidget);
      expect(find.text('Open WhatsApp on your phone'), findsOneWidget);
      expect(
        find.text('Tap Link a device and point your phone at this code'),
        findsOneWidget,
      );
      expect(
        find.text('The code renews itself — just keep this screen open.'),
        findsOneWidget,
      );

      // WhatsApp replaces its code every twenty seconds or so.
      refreshed.complete(_display('fi.mau.whatsapp.login.qr', 'qr', '2@next'));
      await tester.pump();
      await tester.pump();
      expect(find.text('New code — scan this one.'), findsOneWidget);
    });

    testWidgets('the pairing code is shown big and can be copied', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
        _display('fi.mau.whatsapp.login.code', 'code', 'ABCD-EFGH'),
      ]);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);
      await tester.tap(find.text('Use a code instead of scanning'));
      await _settle(tester);

      expect(find.text('Your WhatsApp number'), findsOneWidget);
      expect(
        find.text(
          'The number your WhatsApp uses, with the country code — like '
          '+49 151 1234567.',
        ),
        findsOneWidget,
      );

      await _type(tester, '+4915112345678');
      expect(bridge.bodies.single, {'phone': '+4915112345678'});
      expect(find.text('Enter this code in WhatsApp'), findsOneWidget);
      expect(find.text('ABCD-EFGH'), findsOneWidget);
      expect(find.text('Copy code'), findsOneWidget);
      expect(find.text('Tap its notification “Enter code”'), findsOneWidget);
      expect(
        find.text('Copied'),
        findsNothing,
        reason: 'WhatsApp is on another phone: this clipboard is not its',
      );
    });

    testWidgets('a number without a country code is explained in place', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
      ]);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);
      await tester.tap(find.text('Use a code instead of scanning'));
      await _settle(tester);

      await _type(tester, '0151 123');
      expect(
        find.textContaining('doesn’t look like a full phone number'),
        findsOneWidget,
      );
      expect(
        bridge.calls.where((c) => c.startsWith('submit')),
        isEmpty,
        reason: 'a value the bridge would refuse is never sent',
      );
    });

    testWidgets('an unscanned code that expires offers a fresh one', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _display('fi.mau.whatsapp.login.qr', 'qr', '2@first'),
        const BridgeException(
          'Entering code or scanning QR timed out. Please try again.',
          errorCode: 'FI.MAU.WHATSAPP.LOGIN_TIMEOUT',
        ),
        _display('fi.mau.whatsapp.login.qr', 'qr', '2@again'),
      ]);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);
      await tester.tap(find.text('Scan a QR code'));
      await _settle(tester);

      expect(find.text('That code ran out'), findsOneWidget);
      expect(
        find.text(
          'The code expired before it was used. Get a new one and use it right '
          'away.',
        ),
        findsOneWidget,
      );
      // The bridge's own words stay one tap away, not on the main screen.
      expect(find.textContaining('scanning QR timed out'), findsNothing);
      await tester.tap(find.text('Details'));
      await _settle(tester);
      expect(find.textContaining('scanning QR timed out'), findsOneWidget);

      await tester.tap(find.text('Get a new code'));
      await _settle(tester);
      expect(find.text('Scan this code with WhatsApp'), findsOneWidget);
      expect(bridge.calls.where((c) => c == 'start qr'), hasLength(2));
    });
  });

  group('Signal', () {
    testWidgets('one way in skips the choice and shows the QR', (tester) async {
      final bridge = _FakeBridge(
        [_display('fi.mau.signal.login.qr', 'qr', 'sgnl://linkdevice?x')],
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
      );
      await _pump(tester, bridge, ChatNetwork.signal);

      expect(bridge.calls.first, 'flows');
      expect(find.textContaining('How do you want'), findsNothing);
      expect(find.text('Scan this code with Signal'), findsOneWidget);
      expect(
        find.text('Tap Link new device and scan this code'),
        findsOneWidget,
      );
      expect(
        find.text('Try another way'),
        findsNothing,
        reason: 'there is no other way to offer',
      );
    });

    testWidgets('a full device list says what to remove', (tester) async {
      final bridge = _FakeBridge(
        [
          _display('fi.mau.signal.login.qr', 'qr', 'sgnl://linkdevice?x'),
          const BridgeException(
            'You have reached the maximum number of linked devices.',
            errorCode: 'FI.MAU.SIGNAL.DEVICE_LIMIT_REACHED',
          ),
        ],
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
      );
      await _pump(tester, bridge, ChatNetwork.signal);

      expect(
        find.textContaining('already has the most linked devices'),
        findsOneWidget,
      );
    });

    testWidgets('a scan completes the connection', (tester) async {
      final bridge = _FakeBridge(
        [
          _display('fi.mau.signal.login.qr', 'qr', 'sgnl://linkdevice?x'),
          _complete,
        ],
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
      );
      await _pump(tester, bridge, ChatNetwork.signal);

      expect(find.text('Signal is connected'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
    });
  });

  group('Telegram', () {
    testWidgets('hides the operator-only way and folds away the bot one', (
      tester,
    ) async {
      await _pump(
        tester,
        _FakeBridge(const []),
        ChatNetwork.telegram,
        flows: _tgFlows,
      );

      expect(find.text('Scan a QR code'), findsOneWidget);
      expect(find.text('Sign in with your phone number'), findsOneWidget);
      expect(find.text('Connect a bot account'), findsNothing);
      expect(find.textContaining('Manual'), findsNothing);

      await tester.tap(find.text('More ways to connect'));
      await _settle(tester);
      expect(find.text('Connect a bot account'), findsOneWidget);
      expect(find.textContaining('Manual'), findsNothing);
    });

    testWidgets('number, wrong code, right code, two-step password', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.telegram.login.phone_number', [_phoneField]),
        _input('fi.mau.telegram.login.code', [_codeField]),
        _input(
          'fi.mau.telegram.login.code_retry',
          [_codeField],
          instructions: 'Incorrect code, please try again.',
        ),
        _input('fi.mau.telegram.login.password', [_passwordField]),
        _complete,
      ]);
      await _pump(tester, bridge, ChatNetwork.telegram, flows: _tgFlows);
      await tester.tap(find.text('Sign in with your phone number'));
      await _settle(tester);

      await _type(tester, '+4917012345678');
      expect(find.text('Enter the code you were sent'), findsOneWidget);
      expect(find.textContaining('look for a message from'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
        reason: 'the phone number must not carry over into the code field',
      );

      await _type(tester, '11111');
      expect(
        find.text('Incorrect code, please try again.'),
        findsOneWidget,
        reason: 'a refused code is called out, not left as small print',
      );

      await _type(tester, '22222');
      expect(find.text('Enter your password'), findsOneWidget);
      expect(find.textContaining('two-step verification'), findsOneWidget);
      final password = tester.widget<TextField>(find.byType(TextField));
      expect(password.obscureText, isTrue);

      await _type(tester, 'hunter2');
      expect(find.text('Telegram is connected'), findsOneWidget);
      expect(bridge.bodies.last, {'password': 'hunter2'});
    });

    testWidgets('a flood wait is said in words', (tester) async {
      final bridge = _FakeBridge([
        const BridgeException(
          'FLOOD_WAIT_300',
          errorCode: 'FI.MAU.TELEGRAM.FLOOD_WAIT',
        ),
      ]);
      await _pump(tester, bridge, ChatNetwork.telegram, flows: _tgFlows);
      await tester.tap(find.text('Sign in with your phone number'));
      await _settle(tester);

      expect(
        find.text(
          'Telegram wants us to slow down. Wait a few minutes, then try again.',
        ),
        findsOneWidget,
      );
      expect(find.text('Try another way'), findsOneWidget);
    });
  });

  group('Instagram', () {
    testWidgets('leads with the password and keeps the browser way back', (
      tester,
    ) async {
      await _pump(
        tester,
        _FakeBridge(const []),
        ChatNetwork.instagram,
        flows: _igFlows,
      );

      // One everyday way in: straight to it, without a chooser.
      expect(find.textContaining('How do you want'), findsNothing);
      expect(find.text('Username'), findsNothing, reason: 'not started yet');
    });

    testWidgets('username and password, then the 2FA code', (tester) async {
      final bridge = _FakeBridge([
        _input('fi.mau.meta.instagram.credentials', const [
          LoginInputField(id: 'username', type: 'username', name: 'Username'),
          _passwordField,
        ]),
        _input('fi.mau.meta.instagram.web_two_factor', [_codeField]),
        _complete,
      ], flows: _igFlows);
      await _pump(tester, bridge, ChatNetwork.instagram);

      expect(bridge.calls, ['flows', 'start instagram-password']);
      await tester.enterText(find.byType(TextField).at(0), 'someone');
      await tester.enterText(find.byType(TextField).at(1), 'secret');
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await _settle(tester);
      expect(bridge.bodies.single, {
        'username': 'someone',
        'password': 'secret',
      });

      expect(find.text('Enter the code you were sent'), findsOneWidget);
      await _type(tester, '123456');
      expect(find.text('Instagram is connected'), findsOneWidget);
    });

    testWidgets('a checkpoint challenge points at another way', (tester) async {
      final bridge = _FakeBridge([
        const BridgeException(
          'checkpoint_required',
          errorCode: 'FI.MAU.META.INSTAGRAM.CHECKPOINT_REQUIRED',
        ),
      ], flows: _igFlows);
      await _pump(tester, bridge, ChatNetwork.instagram);

      expect(
        find.textContaining('wants to check you’re human'),
        findsOneWidget,
      );
      expect(find.text('Try another way'), findsOneWidget);
    });

    testWidgets('the browser way says plainly it cannot be done here', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.meta.instagram.credentials', [_passwordField]),
        const LoginStep(
          stepId: 'fi.mau.meta.cookies',
          type: LoginStepType.cookies,
          loginId: 'lg1',
          cookies: LoginCookiesParams(url: 'https://www.instagram.com/'),
        ),
      ]);
      await _pump(tester, bridge, ChatNetwork.instagram, flows: _igFlows);
      await tester.tap(find.text('Try another way'));
      await _settle(tester);
      await tester.tap(find.text('More ways to connect'));
      await _settle(tester);
      await tester.tap(find.text('Sign in on the Instagram website'));
      await _settle(tester);

      expect(find.text('This way needs a web browser'), findsOneWidget);
      expect(find.text('Try another way'), findsOneWidget);
    });
  });

  group('browser sign-in', () {
    const igCookies = LoginStep(
      stepId: 'fi.mau.meta.cookies',
      type: LoginStepType.cookies,
      loginId: 'lg1',
      cookies: LoginCookiesParams(
        url: 'https://www.instagram.com/accounts/login/',
        fieldIds: ['sessionid', 'csrftoken', 'ds_user_id'],
      ),
    );

    testWidgets('the website is offered beside the password', (tester) async {
      final bridge = _FakeBridge(const [])..supportsCookies = true;
      await _pump(
        tester,
        bridge,
        ChatNetwork.instagram,
        flows: _igFlows,
        browserSignIn: (_, _, _) async => null,
      );

      expect(find.text('Sign in with username and password'), findsOneWidget);
      expect(find.text('Recommended'), findsOneWidget);
      expect(find.text('Sign in on the Instagram website'), findsOneWidget);
      expect(
        find.text('Sign in on Instagram’s own page, right here in Sennit.'),
        findsOneWidget,
      );
    });

    testWidgets('says whose page opens, then hands the session over', (
      tester,
    ) async {
      final bridge = _FakeBridge([igCookies, _complete])
        ..supportsCookies = true;
      LoginCookiesParams? opened;
      await _pump(
        tester,
        bridge,
        ChatNetwork.instagram,
        flows: _igFlows,
        browserSignIn: (_, params, name) async {
          opened = params;
          expect(name, 'Instagram');
          return {'sessionid': 's', 'csrftoken': 'c', 'ds_user_id': '42'};
        },
      );
      await tester.tap(find.text('Sign in on the Instagram website'));
      await _settle(tester);

      expect(find.textContaining('never reads your password'), findsOneWidget);
      expect(opened, isNull, reason: 'the page opens only when asked');
      await tester.tap(find.text('Continue to Instagram'));
      await _settle(tester);

      expect(opened?.url, 'https://www.instagram.com/accounts/login/');
      expect(bridge.calls, contains('submit fi.mau.meta.cookies'));
      expect(bridge.stepTypes.last, 'cookies');
      expect(bridge.bodies.last, {
        'sessionid': 's',
        'csrftoken': 'c',
        'ds_user_id': '42',
      });
      expect(find.text('Instagram is connected'), findsOneWidget);
    });

    testWidgets('closing the page sends nothing and stays put', (tester) async {
      final bridge = _FakeBridge([igCookies])..supportsCookies = true;
      await _pump(
        tester,
        bridge,
        ChatNetwork.instagram,
        flows: _igFlows,
        browserSignIn: (_, _, _) async => null,
      );
      await tester.tap(find.text('Sign in on the Instagram website'));
      await _settle(tester);
      await tester.tap(find.text('Continue to Instagram'));
      await _settle(tester);

      expect(bridge.calls.where((c) => c.startsWith('submit')), isEmpty);
      expect(find.text('Continue to Instagram'), findsOneWidget);
    });

    testWidgets('through the bot chat it still says it needs a browser', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.meta.instagram.credentials', [_passwordField]),
        igCookies,
      ]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.instagram,
        flows: _igFlows,
        browserSignIn: (_, _, _) async => fail('no browser without cookies'),
      );
      await tester.tap(find.text('Try another way'));
      await _settle(tester);
      await tester.tap(find.text('More ways to connect'));
      await _settle(tester);
      await tester.tap(find.text('Sign in on the Instagram website'));
      await _settle(tester);
      expect(find.text('This way needs a web browser'), findsOneWidget);
    });
  });

  group('Mattermost', () {
    const mmFlows = [
      BridgeLoginFlow(id: 'mm-login-pat', name: 'Personal Access Token'),
      BridgeLoginFlow(id: 'mm-login-password', name: 'Email & Password'),
      BridgeLoginFlow(id: 'mm-login-cookie', name: 'Browser Cookie (SSO)'),
      BridgeLoginFlow(id: 'mm-login-webview', name: 'Browser Window (SSO)'),
    ];
    const serverUrl = LoginInputField(
      id: 'server_url',
      type: 'url',
      name: 'Server URL (e.g. https://mattermost.example.com)',
    );
    // What mautrix-mattermost answers once it has the server URL.
    const mmCookies = LoginStep(
      stepId: 'com.bostrot.mattermost.webview_cookie',
      type: LoginStepType.cookies,
      loginId: 'lg1',
      cookies: LoginCookiesParams(
        url: 'https://mm.example.com/login',
        fieldIds: ['token'],
        fields: [
          LoginCookieField(
            id: 'token',
            required: true,
            sources: [
              LoginCookieSource(
                type: 'cookie',
                name: 'MMAUTHTOKEN',
                cookieDomain: 'mm.example.com',
              ),
            ],
          ),
        ],
        waitForUrlPattern:
            r'^https://mm\.example\.com/[^/]+/(channels|messages)/',
      ),
    );

    testWidgets('the server first, then its own page hands over the token', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('com.bostrot.mattermost.enter_server_url', [serverUrl]),
        mmCookies,
        _complete,
      ])..supportsCookies = true;
      LoginCookiesParams? opened;
      await _pump(
        tester,
        bridge,
        ChatNetwork.mattermost,
        flows: mmFlows,
        browserSignIn: (_, params, name) async {
          opened = params;
          expect(name, 'Mattermost');
          // As the page would collect it from the web view's cookie store.
          return params.collect({'MMAUTHTOKEN': 'sess', 'MMUSERID': 'u1'});
        },
      );

      expect(find.text('Recommended'), findsOneWidget);
      await tester.tap(find.text('Sign in on the Mattermost website'));
      await _settle(tester);
      expect(bridge.calls, contains('start mm-login-webview'));

      await _type(tester, 'mm.example.com');
      expect(bridge.bodies.last, {'server_url': 'mm.example.com'});

      await tester.tap(find.text('Continue to Mattermost'));
      await _settle(tester);

      expect(opened?.url, 'https://mm.example.com/login');
      expect(bridge.stepTypes.last, 'cookies');
      expect(bridge.bodies.last, {'token': 'sess'});
      expect(find.text('Mattermost is connected'), findsOneWidget);
    });
    group('in the browser', () {
      final gitlab = ExternalSignInProvider(
        id: 'gitlab',
        label: 'GitLab',
        url: Uri.parse(
          'https://mm.example.com/oauth/gitlab/mobile_login?redirect_to=mmauth://callback',
        ),
      );
      final saml = ExternalSignInProvider(
        id: 'saml',
        label: 'Company SSO',
        url: Uri.parse('https://mm.example.com/login/sso/saml?action=mobile'),
      );

      Future<_FakeBridge> toCookies(
        WidgetTester tester,
        _FakeExternal external, {
        BrowserSignIn? browserSignIn,
      }) async {
        final bridge = _FakeBridge([
          _input('com.bostrot.mattermost.enter_server_url', [serverUrl]),
          mmCookies,
          _complete,
        ])..supportsCookies = true;
        await _pump(
          tester,
          bridge,
          ChatNetwork.mattermost,
          flows: mmFlows,
          // Never the platform's own: that exists on a Mac or a phone only,
          // and these tests are about the browser outside Sennit.
          browserSignIn:
              browserSignIn ??
              (_, _, _) async => fail('the in-app page opened'),
          externalSignIn: external,
        );
        await tester.tap(find.text('Sign in on the Mattermost website'));
        await _settle(tester);
        await _type(tester, 'mm.example.com');
        return bridge;
      }

      testWidgets('the server\'s SSO leads, and its token goes to the bridge', (
        tester,
      ) async {
        final external = _FakeExternal(
          [gitlab, saml],
          result: const {'token': 'sso-sess'},
        );
        final bridge = await toCookies(
          tester,
          external,
          browserSignIn: (_, _, _) async => fail('the in-app page opened'),
        );

        expect(
          find.text('Sign in with GitLab in your browser'),
          findsOneWidget,
        );
        expect(
          find.text('Sign in with Company SSO in your browser'),
          findsOneWidget,
        );
        // The page inside Sennit stays, for a password.
        expect(find.text('Open the sign-in page in Sennit'), findsOneWidget);

        await tester.tap(find.text('Sign in with GitLab in your browser'));
        await _settle(tester);

        expect(external.opened, ['gitlab']);
        expect(bridge.stepTypes.last, 'cookies');
        expect(bridge.bodies.last, {'token': 'sso-sess'});
        expect(find.text('Mattermost is connected'), findsOneWidget);
      });

      testWidgets('closing the browser leaves the step as it was', (
        tester,
      ) async {
        final external = _FakeExternal([gitlab]);
        final bridge = await toCookies(tester, external);

        await tester.tap(find.text('Sign in with GitLab in your browser'));
        await _settle(tester);

        expect(external.opened, ['gitlab']);
        expect(bridge.stepTypes, isNot(contains('cookies')));
        expect(
          find.text('Sign in with GitLab in your browser'),
          findsOneWidget,
        );
      });

      testWidgets('an answer another app could have sent asks whose it is', (
        tester,
      ) async {
        final external = _FakeExternal(
          [gitlab],
          result: const {'token': 'sso-sess'},
          confirmAs: '@mallory',
        );
        final bridge = await toCookies(tester, external);

        await tester.tap(find.text('Sign in with GitLab in your browser'));
        await _settle(tester);

        expect(find.text('Continue as @mallory?'), findsOneWidget);
        expect(
          find.textContaining('mm.example.com as @mallory'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await _settle(tester);
        expect(bridge.stepTypes, isNot(contains('cookies')));

        await tester.tap(find.text('Sign in with GitLab in your browser'));
        await _settle(tester);
        await tester.tap(find.text('Continue'));
        await _settle(tester);
        expect(bridge.bodies.last, {'token': 'sso-sess'});
        expect(find.text('Mattermost is connected'), findsOneWidget);
      });

      testWidgets('a callback without a session says so and stays', (
        tester,
      ) async {
        final external = _FakeExternal([
          gitlab,
        ], result: const ExternalSignInException('no token'));
        final bridge = await toCookies(tester, external);

        await tester.tap(find.text('Sign in with GitLab in your browser'));
        await _settle(tester);

        expect(bridge.stepTypes, isNot(contains('cookies')));
        expect(
          find.textContaining('through your browser didn’t work'),
          findsOneWidget,
        );
      });

      testWidgets('a server without SSO keeps the page inside Sennit', (
        tester,
      ) async {
        await toCookies(
          tester,
          _FakeExternal(const []),
          browserSignIn: (_, params, _) async =>
              params.collect({'MMAUTHTOKEN': 'sess'}),
        );

        expect(find.textContaining('in your browser'), findsNothing);
        expect(find.text('Continue to Mattermost'), findsOneWidget);
      });
    });
  });

  group('Google Messages', () {
    testWidgets('offers the QR code the bridge stopped listing', (
      tester,
    ) async {
      final bridge = _FakeBridge(
        [_display('fi.mau.gmessages.qr', 'qr', 'https://support.google.com/x')],
        flows: const [BridgeLoginFlow(id: 'google', name: 'Google account')],
      );
      await _pump(tester, bridge, ChatNetwork.gmessages);

      expect(bridge.calls.take(2), ['flows', 'start qr']);
      expect(find.text('Scan this code with Google Messages'), findsOneWidget);
      expect(
        find.text('Tap your profile picture, then Device pairing'),
        findsOneWidget,
      );
    });

    testWidgets('through the bot chat, only what the bot lists', (
      tester,
    ) async {
      final bridge = _FakeBridge(
        [
          const LoginStep(
            stepId: 'fi.mau.gmessages.google_account',
            type: LoginStepType.cookies,
            loginId: 'lg1',
            cookies: LoginCookiesParams(url: 'https://accounts.google.com/'),
          ),
        ],
        flows: const [BridgeLoginFlow(id: 'google', name: 'Google account')],
      )..acceptsUnlistedFlows = false;
      await _pump(tester, bridge, ChatNetwork.gmessages);

      // The one way left needs a browser, and the screen says so plainly
      // rather than offering a QR the bot would refuse.
      expect(find.text('Scan a QR code'), findsNothing);
      expect(bridge.calls, ['flows', 'start google']);
      expect(find.text('This way needs a web browser'), findsOneWidget);
    });

    testWidgets('the emoji to tap is shown large', (tester) async {
      final bridge = _FakeBridge([
        _display('fi.mau.gmessages.emoji', 'emoji', '🦊'),
      ]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.gmessages,
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
      );

      expect(find.text('Tap this emoji on your phone'), findsOneWidget);
      expect(find.text('🦊'), findsOneWidget);
    });
  });

  group('X', () {
    testWidgets('asks for the chat PIN as a PIN, not a sent code', (
      tester,
    ) async {
      // The X bridge sends its PIN field as a 2FA code on some versions and
      // as a password on others; the id is the same on both.
      const pinField = LoginInputField(
        id: 'pin',
        type: '2fa_code',
        name: 'Create your PIN code',
        pattern: r'^[0-9]{4}$',
        minLength: 4,
        maxLength: 4,
      );
      final bridge = _FakeBridge([
        _input('fi.mau.twitter.login.juicebox_pin', [pinField]),
        _complete,
      ]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.twitter,
        flows: const [BridgeLoginFlow(id: 'password', name: 'Password')],
      );

      expect(find.text('Enter your chat PIN'), findsOneWidget);
      expect(
        find.text(
          'The 4-digit PIN for your encrypted X chats. '
          'No PIN yet? Choose one now.',
        ),
        findsOneWidget,
      );
      expect(find.text('Enter the code you were sent'), findsNothing);
      expect(find.textContaining('text messages'), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.keyboardType, TextInputType.number);
      expect(field.autofillHints, isNull, reason: 'not a code from an SMS');
      expect(field.obscureText, isTrue);

      await _type(tester, '12');
      expect(find.text('The PIN has 4 digits.'), findsOneWidget);
      expect(bridge.calls.where((c) => c.startsWith('submit')), isEmpty);
    });
  });

  group('Discord', () {
    testWidgets('QR first, the token kept behind the fold', (tester) async {
      final bridge = _FakeBridge([
        _display('chat.sennit.qr', 'qr', 'https://discord.com/ra/abc'),
      ]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.discord,
        flows: const [
          BridgeLoginFlow(id: 'qr', name: 'QR code'),
          BridgeLoginFlow(id: 'token', name: 'Token'),
        ],
      );

      expect(find.text('Scan this code with Discord'), findsOneWidget);
      expect(
        find.text('Scan this code and confirm with Yes, log me in'),
        findsOneWidget,
      );
      await tester.tap(find.text('Try another way'));
      await _settle(tester);
      expect(find.text('Paste a login token'), findsNothing);
      await tester.tap(find.text('More ways to connect'));
      await _settle(tester);
      expect(find.text('Paste a login token'), findsOneWidget);
    });

    testWidgets('a session the bridge already has reads as connected', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        const BridgeException(
          "You're already logged in",
          errorCode: BridgeCommandClient.errorAlreadyLoggedIn,
        ),
      ]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.discord,
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR code')],
      );

      expect(find.text('Discord is connected'), findsOneWidget);
      expect(
        find.textContaining('already signed in to Discord'),
        findsOneWidget,
      );
      expect(find.text('Could not sign in'), findsNothing);
    });

    testWidgets('a bot that stays silent offers its chat', (tester) async {
      var opened = false;
      final bridge = _FakeBridge(const [])
        ..flowsError = const BridgeException(
          'The bridge bot did not answer.',
          errorCode: BridgeCommandClient.errorNoReply,
          failure: BridgeFailure.timeout,
        );
      await _pump(
        tester,
        bridge,
        ChatNetwork.discord,
        onUseAdminRoom: () => opened = true,
      );

      expect(
        find.textContaining('The Discord bot on your server didn’t reply'),
        findsOneWidget,
      );
      await tester.tap(find.text('Open the Discord bridge chat'));
      expect(opened, isTrue);
    });
  });

  group('on the phone that holds the account', () {
    testWidgets('WhatsApp starts the pairing code, the QR one tap away', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
        _display('fi.mau.whatsapp.login.phone_code', 'code', 'ABCD-EFGH'),
      ], flows: _waFlows);
      await _pump(tester, bridge, ChatNetwork.whatsapp, onPhone: true);

      expect(bridge.calls.take(2), ['flows', 'start phone']);
      expect(find.textContaining('How do you want'), findsNothing);
      expect(find.text('WhatsApp is on another phone'), findsOneWidget);
      expect(
        find.text('Try another way'),
        findsNothing,
        reason: 'the QR code is the only other way, and has its own button',
      );

      await _type(tester, '+491701234567');
      expect(find.text('ABCD-EFGH'), findsOneWidget);
      expect(find.text('Use a QR code from another device'), findsOneWidget);
    });

    testWidgets('the QR fallback says why and offers to share it', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
        _display('fi.mau.whatsapp.login.qr', 'qr', 'https://wa.me/x'),
      ], flows: _waFlows);
      await _pump(tester, bridge, ChatNetwork.whatsapp, onPhone: true);
      await tester.tap(find.text('WhatsApp is on another phone'));
      await _settle(tester);

      expect(bridge.calls, contains('start qr'));
      expect(find.text('Scan this code with WhatsApp'), findsOneWidget);
      expect(find.textContaining('only with its camera'), findsOneWidget);
      expect(find.text('Share QR code'), findsOneWidget);
      // Back to the chooser, where the pairing code still leads.
      await tester.tap(find.text('Try another way'));
      await _settle(tester);
      expect(find.text('Recommended'), findsOneWidget);
      expect(find.text('Use a QR code from another device'), findsOneWidget);
    });

    testWidgets('Telegram starts with the phone number', (tester) async {
      final bridge = _FakeBridge([
        _input('fi.mau.telegram.login.phone_number', [_phoneField]),
      ], flows: _tgFlows);
      await _pump(tester, bridge, ChatNetwork.telegram, onPhone: true);

      expect(bridge.calls.take(2), ['flows', 'start phone']);
      expect(find.text('Telegram is on another phone'), findsOneWidget);
      expect(
        find.text('Try another way'),
        findsOneWidget,
        reason: 'the bot token is a third way',
      );
    });

    testWidgets('Signal has only the QR, and offers to share it', (
      tester,
    ) async {
      final bridge = _FakeBridge(
        [_display('fi.mau.signal.login.qr', 'qr', 'sgnl://linkdevice?x')],
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
      );
      await _pump(tester, bridge, ChatNetwork.signal, onPhone: true);

      expect(bridge.calls.take(2), ['flows', 'start qr']);
      expect(
        find.text(
          'Signal scans this only with its camera, so the phone it is on '
          'can’t read it from its own screen. Share the code to a computer '
          'or tablet and scan it there.',
        ),
        findsOneWidget,
      );
      expect(find.text('Share QR code'), findsOneWidget);
      expect(find.text('Use a QR code from another device'), findsNothing);
    });

    testWidgets('Google Messages offers the QR first, Google beside it', (
      tester,
    ) async {
      final bridge = _FakeBridge(
        [_display('fi.mau.gmessages.qr', 'qr', 'https://support.google.com/x')],
        flows: const [BridgeLoginFlow(id: 'google', name: 'Google account')],
      )..supportsCookies = true;
      await _pump(
        tester,
        bridge,
        ChatNetwork.gmessages,
        onPhone: true,
        browserSignIn: (context, params, name) async => null,
      );

      expect(bridge.calls, ['flows']);
      expect(find.text('Use a QR code from another device'), findsOneWidget);
      expect(find.text('Sign in with your Google account'), findsOneWidget);
      expect(find.textContaining('Google may refuse'), findsOneWidget);

      await tester.tap(find.text('Use a QR code from another device'));
      await _settle(tester);
      expect(bridge.calls.take(2), ['flows', 'start qr']);
      expect(find.text('Share QR code'), findsOneWidget);
    });

    testWidgets('a computer keeps the QR code first', (tester) async {
      final bridge = _FakeBridge(const [], flows: _waFlows);
      await _pump(tester, bridge, ChatNetwork.whatsapp);

      expect(bridge.calls, ['flows']);
      expect(find.text('Scan a QR code'), findsOneWidget);
      expect(find.text('Use a QR code from another device'), findsNothing);
    });
  });

  test('the shared QR code is a picture', () async {
    final png = await qrPng('sgnl://linkdevice?uuid=x', size: 120);
    expect(png.take(4), [0x89, 0x50, 0x4E, 0x47]);
  });

  group('signing in again', () {
    const number = '+4930000001';
    final ask = _input('fi.mau.whatsapp.login.phone', [_phoneField]);
    LoginStep code(String code) =>
        _display('fi.mau.whatsapp.login.code', 'code', code);
    const expired = BridgeException(
      'Entering code or scanning QR timed out. Please try again.',
      errorCode: 'FI.MAU.WHATSAPP.LOGIN_TIMEOUT',
    );
    Future<void> again(
      WidgetTester tester,
      _FakeBridge bridge, {
      String? phone = number,
      ChatNetwork network = ChatNetwork.whatsapp,
    }) => _pump(
      tester,
      bridge,
      network,
      onPhone: true,
      reloginId: '4930000001',
      reloginPhone: phone,
    );

    testWidgets('goes straight to the code with the known number', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        ask,
        code('ABCD-EFGH'),
        Completer<LoginStep>(),
      ], flows: _waFlows);
      await again(tester, bridge);
      expect(find.text('ABCD-EFGH'), findsOneWidget);
      expect(bridge.reloginId, '4930000001');
      expect(bridge.bodies.single, {'phone': number});
      expect(find.text('For $number'), findsOneWidget);
      expect(find.text('Welcome back'), findsOneWidget);
      expect(find.text('Your chats and settings stay.'), findsOneWidget);
    });

    testWidgets('Change goes back to the number, filled in, and stays there', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        ask,
        code('ABCD-EFGH'),
        Completer<LoginStep>(),
        ask,
        code('WXYZ-1234'),
        Completer<LoginStep>(),
      ], flows: _waFlows);
      await again(tester, bridge);
      await tester.tap(find.text('Change'));
      await _settle(tester);
      expect(find.text('Your WhatsApp number'), findsOneWidget);
      expect(_fieldText(tester), number);
      await _type(tester, '+4930000002');
      expect(find.text('WXYZ-1234'), findsOneWidget);
      expect(bridge.bodies.last, {'phone': '+4930000002'});
      expect(find.text('Change'), findsNothing, reason: 'typed just now');
    });

    testWidgets('without a number the bridge takes, it is asked for', (
      tester,
    ) async {
      for (final phone in [null, 'anna', '030 000001']) {
        await tester.pumpWidget(const SizedBox());
        final bridge = _FakeBridge([ask], flows: _waFlows);
        await again(tester, bridge, phone: phone);
        expect(find.text('Your WhatsApp number'), findsOneWidget);
        expect(bridge.bodies, isEmpty, reason: '$phone');
        expect(
          tester
              .widget<TextField>(find.byType(TextField))
              .decoration
              ?.errorText,
          isNull,
          reason: 'nobody has typed anything wrong',
        );
      }
    });

    testWidgets('a number the bridge refuses is shown to be put right', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        ask,
        const BridgeException(
          'phone number is not registered',
          errorCode: BridgeException.invalidInputCode,
        ),
      ], flows: _waFlows);
      await again(tester, bridge);
      expect(_fieldText(tester), number);
      expect(find.text('Phone number is not registered'), findsOneWidget);
      expect(find.text('Change'), findsNothing);
      expect(bridge.bodies, hasLength(1), reason: 'not sent over and over');
    });

    testWidgets('an expired code gives a new one with one tap', (tester) async {
      final bridge = _FakeBridge([
        ask,
        code('ABCD-EFGH'),
        expired,
        ask,
        code('WXYZ-1234'),
        Completer<LoginStep>(),
      ], flows: _waFlows);
      // A first sign-in: the number is the one typed a moment ago.
      await _pump(tester, bridge, ChatNetwork.whatsapp, onPhone: true);
      await _type(tester, number);
      expect(find.text('That code ran out'), findsOneWidget);
      expect(find.textContaining('your number is still here'), findsOneWidget);
      await tester.tap(find.text('Get a new code'));
      await _settle(tester);
      expect(find.text('WXYZ-1234'), findsOneWidget);
      expect(bridge.bodies, [
        {'phone': number},
        {'phone': number},
      ]);
    });

    testWidgets('any other failure asks for the number again', (tester) async {
      final bridge = _FakeBridge([
        ask,
        const BridgeException(
          'no',
          errorCode: 'FI.MAU.WHATSAPP.PHONE_NUMBER_NOT_INTERNATIONAL',
        ),
        ask,
      ], flows: _waFlows);
      await again(tester, bridge);
      await tester.tap(find.text('Try again'));
      await _settle(tester);
      expect(find.text('Your WhatsApp number'), findsOneWidget);
      expect(_fieldText(tester), number);
    });

    testWidgets('Telegram goes to its code, and says for which number', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.telegram.login.phone_number', [_phoneField]),
        _input('fi.mau.telegram.login.code', [_codeField]),
        _input('fi.mau.telegram.login.phone_number', [_phoneField]),
      ], flows: _tgFlows);
      await again(tester, bridge, network: ChatNetwork.telegram);
      expect(find.text('For $number'), findsOneWidget);
      await tester.tap(find.text('Change'));
      await _settle(tester);
      expect(_fieldText(tester), number);
    });
  });

  group('back and start over', () {
    testWidgets('back from the pairing code returns to the number, kept', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
        _display('fi.mau.whatsapp.login.code', 'code', 'ABCD-EFGH'),
        Completer<LoginStep>(),
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
      ]);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);
      await tester.tap(find.text('Use a code instead of scanning'));
      await _settle(tester);
      await _type(tester, '+4915112345678');
      expect(find.text('ABCD-EFGH'), findsOneWidget);
      expect(find.text('Start over'), findsNothing);

      await tester.tap(find.byType(BackButton));
      await _settle(tester);

      expect(
        bridge.calls,
        containsAllInOrder(['start phone', 'cancel', 'start phone']),
        reason: 'the bridge only goes forward: back is a fresh attempt',
      );
      expect(find.text('Your WhatsApp number'), findsOneWidget);
      expect(_fieldText(tester), '+4915112345678');
    });

    testWidgets('three steps in, it starts over without the code', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.telegram.login.phone_number', [_phoneField]),
        _input('fi.mau.telegram.login.code', [_codeField]),
        _input('fi.mau.telegram.login.password', [_passwordField]),
        _input('fi.mau.telegram.login.phone_number', [_phoneField]),
      ]);
      await _pump(tester, bridge, ChatNetwork.telegram, flows: _tgFlows);
      await tester.tap(find.text('Sign in with your phone number'));
      await _settle(tester);

      await _type(tester, '+4917012345678');
      expect(find.text('Start over'), findsNothing);
      await _type(tester, '22222');
      expect(find.text('Enter your password'), findsOneWidget);

      await tester.tap(find.text('Start over'));
      await _settle(tester);

      expect(bridge.calls.where((c) => c == 'cancel'), hasLength(1));
      expect(bridge.calls.last, 'start phone');
      expect(find.text('Your Telegram number'), findsOneWidget);
      expect(_fieldText(tester), '+4917012345678');
    });

    testWidgets('back from the first step goes to the ways in', (tester) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
      ]);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);
      await tester.tap(find.text('Use a code instead of scanning'));
      await _settle(tester);
      await tester.tap(find.byType(BackButton));
      await _settle(tester);

      expect(bridge.calls, contains('cancel'));
      expect(find.text('Use a code instead of scanning'), findsOneWidget);
    });

    testWidgets('the system back goes one step back, not out', (tester) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
        _display('fi.mau.whatsapp.login.code', 'code', 'ABCD-EFGH'),
        Completer<LoginStep>(),
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
      ]);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);
      await tester.tap(find.text('Use a code instead of scanning'));
      await _settle(tester);
      await _type(tester, '+4915112345678');

      await tester.binding.handlePopRoute();
      await _settle(tester);

      expect(find.byType(BridgeLoginFlowScreen), findsOneWidget);
      expect(find.text('Your WhatsApp number'), findsOneWidget);
    });
  });

  group('pairing code', () {
    testWidgets('on the phone it is copied at once, and again on the way out', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final opened = <Uri>[];
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
        _display('fi.mau.whatsapp.login.phone_code', 'code', 'ABCD-EFGH'),
      ], flows: _waFlows);
      await _pump(
        tester,
        bridge,
        ChatNetwork.whatsapp,
        onPhone: true,
        openUrl: (url) async {
          opened.add(url);
          return true;
        },
      );
      await _type(tester, '+491701234567');

      expect(copied, 'ABCD-EFGH');
      expect(find.text('Copied'), findsOneWidget);
      expect(find.text('Paste the code'), findsOneWidget);

      copied = 'something else';
      await tester.tap(find.widgetWithText(FilledButton, 'Open WhatsApp'));
      await _settle(tester);
      expect(copied, 'ABCD-EFGH');
      expect(opened, [Uri.parse('whatsapp://send')]);
    });

    testWidgets('without its notification, the way there is drawn', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
        _display('fi.mau.whatsapp.login.phone_code', 'code', 'ABCD-EFGH'),
      ], flows: _waFlows);
      await _pump(tester, bridge, ChatNetwork.whatsapp, onPhone: true);
      await _type(tester, '+491701234567');
      await tester.tap(find.text('No notification? Show the way'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byType(SignInWayScreen), findsOneWidget);
      expect(find.text('Tap the three dots at the top right'), findsOneWidget);
      await tester.tap(find.text('I have an iPhone'));
      await tester.pump();
      expect(find.text('Tap Settings at the bottom'), findsOneWidget);
      expect(find.text('Tap the three dots at the top right'), findsNothing);

      await tester.tap(find.byType(BackButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('ABCD-EFGH'), findsOneWidget);
      expect(bridge.calls, isNot(contains('cancel')), reason: 'still waiting');
    });

    testWidgets('on a computer there is only the copy', (tester) async {
      final bridge = _FakeBridge([
        _input('fi.mau.whatsapp.login.phone', [_phoneField]),
        _display('fi.mau.whatsapp.login.code', 'code', 'ABCD-EFGH'),
      ]);
      await _pump(tester, bridge, ChatNetwork.whatsapp, flows: _waFlows);
      await tester.tap(find.text('Use a code instead of scanning'));
      await _settle(tester);
      await _type(tester, '+4915112345678');

      expect(find.text('Copy code'), findsOneWidget);
      expect(find.text('Open WhatsApp'), findsNothing);
    });
  });

  group('instructions', () {
    testWidgets('a web address in the bridge\'s words can be tapped', (
      tester,
    ) async {
      final opened = <Uri>[];
      final bridge = _FakeBridge([
        _input(
          'org.example.login.token',
          const [LoginInputField(id: 'key', type: 'text', name: 'Key')],
          instructions: 'Create a key at https://example.org/keys first.',
        ),
      ]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.unknown,
        flows: const [BridgeLoginFlow(id: 'key', name: 'Key')],
        openUrl: (url) async {
          opened.add(url);
          return true;
        },
      );

      _tapLink(tester, 'https://example.org/keys');
      expect(opened, [Uri.parse('https://example.org/keys')]);
    });

    testWidgets('another network\'s password is not this app\'s to fill', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.meta.instagram.credentials', const [
          LoginInputField(id: 'username', type: 'username', name: 'Username'),
          _passwordField,
        ]),
      ], flows: _igFlows);
      await _pump(tester, bridge, ChatNetwork.instagram);

      final fields = tester.widgetList<TextField>(find.byType(TextField));
      expect(fields.map((f) => f.autofillHints), [null, null]);
    });

    testWidgets('a phone number still fills from the phone', (tester) async {
      final bridge = _FakeBridge([
        _input('fi.mau.telegram.login.phone_number', [_phoneField]),
      ]);
      await _pump(tester, bridge, ChatNetwork.telegram, flows: _tgFlows);
      await tester.tap(find.text('Sign in with your phone number'));
      await _settle(tester);

      expect(tester.widget<TextField>(find.byType(TextField)).autofillHints, [
        AutofillHints.telephoneNumber,
      ]);
    });

    testWidgets('with the keyboard open, Continue stays off the password', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _input('fi.mau.meta.instagram.credentials', const [
          LoginInputField(id: 'username', type: 'username', name: 'Username'),
          _passwordField,
        ]),
      ], flows: _igFlows);
      await _pump(tester, bridge, ChatNetwork.instagram);
      // A small phone with the keyboard up.
      tester.view.physicalSize = const Size(360, 640);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.showKeyboard(find.byType(TextField).at(1));
      await _settle(tester);

      final password = tester.getRect(find.byType(TextField).at(1));
      final button = tester.getRect(
        find.widgetWithText(FilledButton, 'Continue'),
      );
      expect(password.overlaps(button), isFalse);
      expect(button.top, greaterThanOrEqualTo(password.bottom));
      expect(password.bottom, lessThanOrEqualTo(640 - 300));
    });
  });

  group('the connection drops while the other phone confirms', () {
    const cut = BridgeException(
      'Could not reach the bridge: Software caused connection abort',
      failure: BridgeFailure.unreachable,
    );
    const mine = BridgeLogin(id: 'acct', state: BridgeLoginState.connected);
    const ways = {
      'qr': (ChatNetwork.whatsapp, '2@code'),
      'code': (ChatNetwork.whatsapp, 'ABCD-1234'),
      'emoji': (ChatNetwork.gmessages, '🦊'),
      'nothing': (ChatNetwork.instagram, ''),
    };

    Future<(_FakeBridge, Completer<LoginStep>)> waiting(
      WidgetTester tester,
      List<Object> then, {
      ChatNetwork network = ChatNetwork.whatsapp,
      String type = 'qr',
      String data = '2@code',
    }) async {
      final open = Completer<LoginStep>();
      final bridge = _FakeBridge([_display('wait', type, data), open, ...then])
        ..waitsOverRequest = true;
      await _pump(
        tester,
        bridge,
        network,
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
      );
      return (bridge, open);
    }

    /// Off to the network's app and back.
    Future<void> away(WidgetTester tester, void Function() meanwhile) async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      meanwhile();
      await tester.pump();
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await _settle(tester);
    }

    for (final MapEntry(key: type, value: (network, data)) in ways.entries) {
      testWidgets('confirmed meanwhile is a success, not an error ($type)', (
        tester,
      ) async {
        final (bridge, open) = await waiting(
          tester,
          const [],
          network: network,
          type: type,
          data: data,
        );
        await away(tester, () {
          bridge.accounts = const [mine];
          open.completeError(cut);
        });

        expect(find.text('Could not sign in'), findsNothing);
        expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
        expect(bridge.calls.where((c) => c.startsWith('start')), hasLength(1));
      });
    }

    testWidgets('a request that never notices is not waited for', (
      tester,
    ) async {
      final (bridge, _) = await waiting(tester, const []);
      await away(tester, () => bridge.accounts = const [mine]);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    });

    testWidgets('not confirmed yet keeps the code on screen', (tester) async {
      final (bridge, open) = await waiting(tester, const []);
      await away(tester, () => open.completeError(cut));

      expect(find.text('Scan this code with WhatsApp'), findsOneWidget);
      expect(bridge.calls.where((c) => c.startsWith('start')), hasLength(1));
      expect(bridge.calls.last, 'wait wait');
      expect(bridge.calls, isNot(contains('cancel')));
    });

    testWidgets('expired meanwhile offers a fresh code', (tester) async {
      final (bridge, open) = await waiting(tester, [
        const BridgeException(
          'Timed out',
          errorCode: 'FI.MAU.WHATSAPP.LOGIN_TIMEOUT',
        ),
        _display('wait', 'qr', '2@fresh'),
      ]);
      await away(tester, () => open.completeError(cut));
      expect(find.text('That code ran out'), findsOneWidget);

      await tester.tap(find.text('Get a new code'));
      await _settle(tester);
      expect(find.text('Scan this code with WhatsApp'), findsOneWidget);
      expect(bridge.calls.where((c) => c == 'start qr'), hasLength(2));
    });

    testWidgets('dropped by the bridge says so without blaming the server', (
      tester,
    ) async {
      final (bridge, open) = await waiting(tester, const [
        BridgeException('Login not found', errorCode: 'M_NOT_FOUND'),
      ]);
      await away(tester, () => open.completeError(cut));
      expect(
        find.text(
          'The sign-in stopped before it was finished. Try again to start a '
          'new one.',
        ),
        findsOneWidget,
      );

      // It went through late: trying again must not sign in twice.
      bridge.accounts = const [mine];
      await tester.tap(find.text('Try again'));
      await _settle(tester);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(bridge.calls.where((c) => c == 'start qr'), hasLength(1));
    });

    testWidgets('offline says so over the code, then goes on', (tester) async {
      final (bridge, open) = await waiting(tester, const []);
      bridge.accounts = cut;
      open.completeError(cut);
      await _settle(tester);
      expect(find.textContaining('Connection lost.'), findsOneWidget);
      expect(find.text('Scan this code with WhatsApp'), findsOneWidget);

      bridge.accounts = const <BridgeLogin>[];
      await tester.pump(const Duration(seconds: 20));
      await _settle(tester);
      expect(find.textContaining('Connection lost.'), findsNothing);
      expect(find.text('Scan this code with WhatsApp'), findsOneWidget);
    });

    testWidgets('details stay closed, and never name the account', (
      tester,
    ) async {
      final bridge = _FakeBridge(const [])
        ..flowsError = const BridgeException(
          'abort, uri=https://example.org/v3?user_id=%40me%3Aexample.org',
          failure: BridgeFailure.unreachable,
        );
      await _pump(tester, bridge, ChatNetwork.whatsapp);
      expect(
        find.text(
          'Sennit can’t get an answer from the WhatsApp service. Check your '
          'internet connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('abort'), findsNothing);
      await tester.tap(find.text('Details'));
      await _settle(tester);
      expect(find.text('abort, uri=https://example.org/v3'), findsOneWidget);
    });
  });

  group('any network', () {
    testWidgets('a bridge that is down says so, and can be asked again', (
      tester,
    ) async {
      final bridge = _FakeBridge(const [])
        ..flowsError = const BridgeException(
          'The bridge is not responding.',
          failure: BridgeFailure.unavailable,
        );
      await _pump(tester, bridge, ChatNetwork.whatsapp);

      expect(
        find.text(
          'The WhatsApp service on your server isn’t responding. It may be '
          'restarting — try again in a minute.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Try again'));
      await _settle(tester);
      expect(bridge.calls, ['flows', 'flows']);
    });

    testWidgets('reconnecting names the account to sign in again', (
      tester,
    ) async {
      final bridge = _FakeBridge([
        _display('fi.mau.signal.login.qr', 'qr', 'sgnl://linkdevice?x'),
      ]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.signal,
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
        reloginId: 'signal-acct',
      );

      expect(find.text('Your chats and settings stay.'), findsOneWidget);
      expect(bridge.reloginId, 'signal-acct');
    });

    testWidgets('leaving mid-scan cancels the attempt', (tester) async {
      final bridge = _FakeBridge([
        _display('fi.mau.signal.login.qr', 'qr', 'sgnl://linkdevice?x'),
      ]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.signal,
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
      );

      await tester.tap(find.byType(BackButton));
      await _settle(tester);
      expect(bridge.calls, contains('cancel'));
    });

    testWidgets('a network nobody wrote a guide for still works', (
      tester,
    ) async {
      final bridge = _FakeBridge([_display('x.qr', 'qr', 'pair-me')]);
      await _pump(
        tester,
        bridge,
        ChatNetwork.slack,
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
      );

      expect(find.text('Scan this code with Slack'), findsOneWidget);
      expect(
        find.text(
          'Open Slack on your phone, find linked devices or Scan QR code, '
          'and scan this code',
        ),
        findsOneWidget,
      );
    });
  });
}
