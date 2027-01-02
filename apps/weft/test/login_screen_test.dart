import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart'
    show OidcClientData, OidcClientInformation, OidcLoginSession;
import 'package:weft/app/first_start.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/status_bar.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/auth/browser_login.dart';
import 'package:weft/features/auth/login_screen.dart';
import 'package:weft/features/auth/matrix_server_sheet.dart';
import 'package:weft/services/account/account_deletion.dart'
    show forgetAccountProvider;
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

import 'support/shown_secret.dart';

/// The sign-in screen's second form: creating the account instead of signing
/// in to it.
///
/// Signing in is covered on a device by the Patrol `login_test`, against a
/// real homeserver. What that cannot reach cheaply is every way a server
/// answers a sign-up — open, invitation only, switched off — and each of
/// those changes what the form shows before anything is typed.
void main() {
  Future<_FakeSession> pumpResolved(
    WidgetTester tester, {
    RegistrationOffer? offer = RegistrationOffer.open,
    LoginMethods methods = const LoginMethods(password: true),
    _FakeBrowser? browser,
    WeftStores? stores,
    LoginPage start = LoginPage.signIn,
    EndedSession? ended,
    Future<void> Function()? forget,
  }) async {
    final session = _FakeSession(offer: offer, methods: methods);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          matrixSessionProvider.overrideWithValue(session),
          if (browser != null) browserLoginProvider.overrideWithValue(browser),
          if (stores != null) storesProvider.overrideWithValue(stores),
          if (forget != null) forgetAccountProvider.overrideWithValue(forget),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: LoginScreen(start: start, ended: ended),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return session;
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> useServer(WidgetTester tester, String address) async {
    await tapText(tester, 'Change');
    await tester.enterText(find.byType(TextField).last, address);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
  }

  /// The links about the server stand under its address.
  Future<void> tapInServerSheet(WidgetTester tester, String text) async {
    await tapText(tester, 'Change');
    await tapText(tester, text);
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Create account'),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await tester.pumpAndSettle();
  }

  group('after the server ended the session', () {
    const ended = EndedSession(
      userId: '@mia:elsewhere.org',
      homeserver: 'elsewhere.org',
    );

    testWidgets('says so, and only the password is left to type', (
      tester,
    ) async {
      final session = await pumpResolved(tester, ended: ended);
      expect(
        find.textContaining('Sign in again as @mia:elsewhere.org'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Your chats are still on this device'),
        findsOneWidget,
      );
      expect(session.resolved, 'elsewhere.org');

      await tester.enterText(find.byType(TextField).last, 'pw');
      await tapText(tester, 'Sign in');
      expect(session.logins.single, (username: 'mia', password: 'pw'));
    });

    testWidgets('a different account is refused with the reason', (
      tester,
    ) async {
      final session = await pumpResolved(tester, ended: ended);
      session.loginFailure = const OtherAccountException(ended);
      await tester.enterText(find.byType(TextField).last, 'pw');
      await tapText(tester, 'Sign in');
      expect(
        find.textContaining('@mia:elsewhere.org'),
        findsNWidgets(2),
        reason: 'the explanation and the refusal',
      );
    });

    testWidgets('another account only after being told what goes', (
      tester,
    ) async {
      var forgotten = 0;
      await pumpResolved(tester, ended: ended, forget: () async => forgotten++);
      await tapText(tester, 'Use another account');
      expect(find.byType(AlertDialog), findsOneWidget);
      await tapText(tester, 'Cancel');
      expect(forgotten, 0);

      await tapText(tester, 'Use another account');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextButton).last,
        ),
      );
      await tester.pumpAndSettle();
      expect(forgotten, 1);
    });

    testWidgets('an ordinary sign-in says none of it', (tester) async {
      await pumpResolved(tester);
      expect(find.text('Use another account'), findsNothing);
      expect(find.textContaining('ended your session'), findsNothing);
    });
  });

  group('What is a Matrix server?', () {
    Future<void> openSheet(WidgetTester tester) =>
        tapInServerSheet(tester, 'What is a server?');

    testWidgets('is explained from the form', (tester) async {
      await pumpResolved(tester);
      await openSheet(tester);
      expect(find.byType(MatrixServerSheet), findsOneWidget);
      expect(find.text('Use our public server'), findsOneWidget);
      expect(find.text('Host your own'), findsOneWidget);
      expect(find.text('Bridges'), findsOneWidget);
      expect(find.textContaining('matrix.aachen.dev'), findsWidgets);
    });

    testWidgets('picking our server goes back to it', (tester) async {
      final session = await pumpResolved(tester);
      await useServer(tester, 'elsewhere.org');
      expect(session.resolved, 'elsewhere.org');
      await openSheet(tester);

      await tester.ensureVisible(find.text('Use matrix.aachen.dev'));
      await tester.tap(find.text('Use matrix.aachen.dev'));
      await tester.pumpAndSettle();

      expect(find.byType(MatrixServerSheet), findsNothing);
      expect(session.resolved, kDefaultHomeserver);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    });

    testWidgets('links open outside the app', (tester) async {
      final launched = <String>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') {
          launched.add((call.arguments as Map)['url']! as String);
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await pumpResolved(tester);
      await openSheet(tester);
      for (final label in [
        'Sennit’s server setup, bridges included (Docker)',
        'Synapse installation guide',
        'Browse available bridges',
      ]) {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      expect(launched, [
        MatrixServerLinks.sennit.toString(),
        MatrixServerLinks.synapse.toString(),
        MatrixServerLinks.bridges.toString(),
      ]);
    });

    test("the link to Sennit's own setup names a guide that is there", () {
      const inRepository = 'https://github.com/bostrot/sennit/blob/main/';
      final link = MatrixServerLinks.sennit.toString();
      expect(link, startsWith(inRepository));
      final guide = File('../../${link.substring(inRepository.length)}');
      expect(guide.readAsStringSync(), startsWith('# Run your own Sennit'));
    });
  });

  group('The community server', () {
    const note =
        'matrix.aachen.dev is a free community server, with no '
        'guarantees.';

    testWidgets('is named free and without guarantees, with its terms', (
      tester,
    ) async {
      final launched = <String>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') {
          launched.add((call.arguments as Map)['url']! as String);
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await pumpResolved(tester);
      expect(find.text(note), findsNothing);
      await tapText(tester, 'Change');
      expect(find.text(note), findsOneWidget);
      await tapText(tester, 'Terms');

      expect(launched, [MatrixServerLinks.communityTerms.toString()]);
      expect(MatrixServerLinks.communityTerms.fragment, 'community-server');
    });

    testWidgets('says who could read bridged chats, and links the policy', (
      tester,
    ) async {
      final launched = <String>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') {
          launched.add((call.arguments as Map)['url']! as String);
        }
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await pumpResolved(tester);
      expect(find.byType(BridgePrivacyNote), findsNothing);
      await tapInServerSheet(tester, 'Privacy');
      expect(find.text(note), findsWidgets);
      expect(find.byType(BridgePrivacyNote), findsOneWidget);
      await tester.ensureVisible(find.text('Learn more'));
      await tester.tap(find.text('Learn more'));
      await tester.pumpAndSettle();
      expect(launched, [MatrixServerLinks.communityPrivacy.toString()]);
      expect(MatrixServerLinks.communityPrivacy.fragment, 'public-server');
    });

    testWidgets('has its terms and its privacy on the page that creates an '
        'account', (tester) async {
      await pumpResolved(tester, start: LoginPage.create);
      expect(find.text('matrix.aachen.dev'), findsOneWidget);
      expect(find.text('Terms'), findsOneWidget);
      await tapText(tester, 'Privacy');
      expect(find.text(note), findsOneWidget);
      expect(find.byType(BridgePrivacyNote), findsOneWidget);
    });

    testWidgets('is not said of another server', (tester) async {
      await pumpResolved(tester, start: LoginPage.create);
      await useServer(tester, 'elsewhere.org');
      expect(find.text('Terms'), findsNothing);
      await tapText(tester, 'Change');
      expect(find.text(note), findsNothing);
      await tapText(tester, 'What is a server?');
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await tapText(tester, 'Privacy');
      expect(find.text(note), findsNothing);
    });
  });

  group('The welcome', () {
    testWidgets('leads to either form, and back again', (tester) async {
      final session = await pumpResolved(tester, start: LoginPage.welcome);
      expect(find.byType(FilledButton), findsNWidgets(2));
      expect(find.byType(TextField), findsNothing);
      expect(session.resolved, isNull, reason: 'no server is asked yet');

      await tapText(tester, 'Sign in');
      expect(find.text('Welcome back'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(session.resolved, kDefaultHomeserver);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tapText(tester, 'Create account');
      expect(find.text('Create account'), findsNWidgets(2));
      expect(find.byType(TextField), findsNWidgets(2));
    });
  });

  testWidgets('the clock is readable on the page after the colours', (
    tester,
  ) async {
    Future<Brightness?> icons(Widget home, Brightness brightness) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            matrixSessionProvider.overrideWithValue(
              _FakeSession(offer: RegistrationOffer.open),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(brightness: brightness),
            builder: (_, child) => StatusBarIcons(child: child!),
            home: home,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return SystemChrome.latestStyle?.statusBarIconBrightness;
    }

    const page = Scaffold();
    expect(await icons(const LoginScreen(), .light), Brightness.light);
    expect(await icons(page, .light), Brightness.dark);
    expect(await icons(page, .dark), Brightness.light);
  });

  testWidgets('a server that does not answer says so, and is asked again', (
    tester,
  ) async {
    final session = _FakeSession(offer: RegistrationOffer.open)
      ..serverFailure = Exception('SocketException: Failed host lookup');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [matrixSessionProvider.overrideWithValue(session)],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: const LoginScreen(start: LoginPage.create),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Server not reachable'), findsOneWidget);

    session.serverFailure = null;
    await tester.enterText(find.byType(TextField).at(0), 'anna');
    await tester.enterText(find.byType(TextField).at(1), 'correct horse');
    await submit(tester);
    expect(session.registrations.single.username, 'anna');
  });

  testWidgets('a password can be looked at instead of typed twice', (
    tester,
  ) async {
    await pumpResolved(tester, start: LoginPage.create);
    bool hidden() =>
        tester.widget<TextField>(find.byType(TextField).at(1)).obscureText;
    expect(hidden(), isTrue);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    expect(hidden(), isFalse);
    await tester.tap(find.byTooltip('Hide password'));
    await tester.pump();
    expect(hidden(), isTrue);
  });

  for (final refused in [false, true]) {
    testWidgets('the design is preselected only for an account that was '
        'created (${refused ? 'refused' : 'created'})', (tester) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final session = await pumpResolved(
        tester,
        stores: stores,
        start: LoginPage.create,
      );
      ProviderScope.containerOf(
        tester.element(find.byType(LoginScreen)),
      ).listen(appearanceProvider, (_, _) {});
      if (refused) session.failure = Exception('M_USER_IN_USE');
      await tester.enterText(find.byType(TextField).at(0), 'anna');
      await tester.enterText(find.byType(TextField).at(1), 'correct horse');
      await submit(tester);
      expect(FirstStart(stores.settings).createdHere, !refused);
      expect(
        stores.settings.getString(WeftSettings.designDefault),
        refused ? isNull : WeftDesign.clean.id,
      );
      // The page after this one reads it without a restart.
      final appearance = ProviderScope.containerOf(
        tester.element(find.byType(LoginScreen)),
      ).read(appearanceProvider);
      expect(
        appearance.design,
        refused ? WeftDesign.current : WeftDesign.clean,
      );
    });
  }

  testWidgets('a new install is pointed at the default server', (tester) async {
    final session = await pumpResolved(tester);
    expect(session.resolved, kDefaultHomeserver);
    expect(kDefaultHomeserver, 'matrix.aachen.dev');
  });

  testWidgets('signing in is a username and a password', (tester) async {
    await pumpResolved(tester);
    // The Patrol suite finds these two by position.
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });

  testWidgets('creates an account with the typed name, lowercased', (
    tester,
  ) async {
    final session = await pumpResolved(tester, start: LoginPage.create);

    // Username and password, and no invite code, since this server did not ask
    // for one.
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).at(0), ' Anna ');
    await tester.enterText(find.byType(TextField).at(1), 'correct horse');
    await submit(tester);

    expect(session.registrations, [
      (username: 'anna', password: 'correct horse', token: ''),
    ]);
  });

  testWidgets('an invitation-only server gets an invite code field', (
    tester,
  ) async {
    final session = await pumpResolved(
      tester,
      offer: RegistrationOffer.needsToken,
      start: LoginPage.create,
    );
    expect(find.byType(TextField), findsNWidgets(3));
    expect(
      find.ancestor(of: find.byType(TextField).at(2), matching: shownSecret),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField).at(0), 'anna');
    await tester.enterText(find.byType(TextField).at(1), 'correct horse');
    await submit(tester);
    expect(find.text('Enter your invite code.'), findsOneWidget);
    expect(session.registrations, isEmpty);

    session.failure = const RegistrationException(
      RegistrationFailure.tokenRejected,
    );
    await tester.enterText(find.byType(TextField).at(2), 'not-a-code');
    await submit(tester);
    expect(find.text('This invite code does not work.'), findsOneWidget);
    // The refusal leaves the form as it was: what was typed is still there.
    expect(find.text('anna'), findsOneWidget);

    session.failure = null;
    await tester.enterText(find.byType(TextField).at(2), 'welcome');
    await submit(tester);
    expect(session.registrations.last.token, 'welcome');
  });

  testWidgets('a server with sign-up switched off says so, with no form', (
    tester,
  ) async {
    await pumpResolved(
      tester,
      offer: RegistrationOffer.closed,
      start: LoginPage.create,
    );

    expect(
      find.text(
        'matrix.aachen.dev is not accepting new accounts from the app right '
        'now.',
      ),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsNothing);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create account'),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('a taken username is named as that', (tester) async {
    final session = await pumpResolved(tester, start: LoginPage.create);
    session.failure = Exception('M_USER_IN_USE: User ID already taken.');
    await tester.enterText(find.byType(TextField).at(0), 'anna');
    await tester.enterText(find.byType(TextField).at(1), 'correct horse');
    await submit(tester);

    expect(find.text('That username is taken.'), findsOneWidget);
  });

  group('a server that signs people in on its own page', () {
    final oauth = LoginMethods(
      oauth: OAuthServer(
        issuer: Uri.parse('https://matrix.aachen.dev/'),
        promptValues: const {'create'},
      ),
    );

    testWidgets('OAuth only: no password form, one button to the browser', (
      tester,
    ) async {
      final browser = _FakeBrowser(
        (redirect) => redirect.replace(
          queryParameters: {'code': 'the-code', 'state': 'the-state'},
        ),
      );
      final session = await pumpResolved(
        tester,
        methods: oauth,
        browser: browser,
      );

      expect(find.byType(TextField), findsNothing);
      expect(
        find.text('You sign in on matrix.aachen.dev’s own page.'),
        findsOne,
      );

      await tester.ensureVisible(find.text('Continue with matrix.aachen.dev'));
      await tester.tap(find.text('Continue with matrix.aachen.dev'));
      await tester.pumpAndSettle();

      expect(session.oauthStarts, [(redirect: _redirect, create: false)]);
      expect(browser.opened, [_page]);
      expect(session.oauthCallbacks.single.queryParameters['code'], 'the-code');
    });

    testWidgets('a new account is made on the server page too', (tester) async {
      final browser = _FakeBrowser(
        (redirect) => redirect.replace(queryParameters: {'state': 'the-state'}),
      );
      final session = await pumpResolved(
        tester,
        methods: oauth,
        browser: browser,
        start: LoginPage.create,
      );

      expect(find.byType(TextField), findsNothing);
      expect(
        find.text('You create the account on matrix.aachen.dev’s own page.'),
        findsOne,
      );
      await submit(tester);

      expect(session.oauthStarts.single.create, isTrue);
    });

    testWidgets('closing the browser is not an error', (tester) async {
      final browser = _FakeBrowser((_) => null);
      final session = await pumpResolved(
        tester,
        methods: oauth,
        browser: browser,
      );
      await tester.ensureVisible(find.text('Continue with matrix.aachen.dev'));
      await tester.tap(find.text('Continue with matrix.aachen.dev'));
      await tester.pumpAndSettle();

      expect(session.oauthCallbacks, isEmpty);
      expect(find.byType(FilledButton), findsOneWidget);
      expect(find.textContaining('Sign-in failed'), findsNothing);
    });

    testWidgets('a refusal on the server page is said in words', (
      tester,
    ) async {
      final browser = _FakeBrowser((redirect) => redirect);
      final session = await pumpResolved(
        tester,
        methods: oauth,
        browser: browser,
      );
      session.oauthFailure = const BrowserLoginException(
        BrowserLoginFailure.denied,
        'access_denied',
      );
      await tester.ensureVisible(find.text('Continue with matrix.aachen.dev'));
      await tester.tap(find.text('Continue with matrix.aachen.dev'));
      await tester.pumpAndSettle();

      expect(
        find.text("The sign-in was cancelled on the server's page."),
        findsOneWidget,
      );
    });

    testWidgets('beside a password, the browser is the second way in', (
      tester,
    ) async {
      await pumpResolved(
        tester,
        methods: LoginMethods(password: true, oauth: oauth.oauth),
        browser: _FakeBrowser((_) => null),
      );
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(find.text('Continue with matrix.aachen.dev'), findsOneWidget);
    });

    testWidgets('legacy SSO: one button per named provider', (tester) async {
      final browser = _FakeBrowser(
        (redirect) => redirect.replace(queryParameters: {'loginToken': 't'}),
      );
      final session = await pumpResolved(
        tester,
        methods: const LoginMethods(
          sso: true,
          ssoProviders: [SsoProvider(id: 'oidc-keycloak', name: 'Keycloak')],
        ),
        browser: browser,
      );

      expect(find.byType(TextField), findsNothing);
      await tester.ensureVisible(find.text('Continue with Keycloak'));
      await tester.tap(find.text('Continue with Keycloak'));
      await tester.pumpAndSettle();

      expect(browser.opened.single.path, endsWith('/redirect/oidc-keycloak'));
      expect(session.ssoCallbacks.single.queryParameters['loginToken'], 't');
    });

    testWidgets('a server with no way in Sennit knows says so', (tester) async {
      await pumpResolved(
        tester,
        methods: const LoginMethods(unsupported: true),
      );
      expect(find.byType(TextField), findsNothing);
      expect(
        find.text(
          'matrix.aachen.dev only offers ways to sign in that Sennit does not '
          'support yet.',
        ),
        findsOneWidget,
      );
    });
  });

  // The iPhone build on a Mac, an iPad with a keyboard and the desktop builds
  // all reach these fields from a hardware keyboard.
  group('Tab and Enter on a hardware keyboard', () {
    Finder usernameField() => find.widgetWithText(TextField, 'Username');
    Finder passwordField() => find.widgetWithText(TextField, 'Password');

    bool focused(WidgetTester tester, Finder field) => tester
        .state<EditableTextState>(
          find.descendant(of: field, matching: find.byType(EditableText)),
        )
        .widget
        .focusNode
        .hasFocus;

    String text(WidgetTester tester, Finder field) =>
        tester.widget<TextField>(field).controller!.text;

    final keyboards = TargetPlatformVariant(const {
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.android,
    });

    testWidgets('Tab moves from the username to the password and back', (
      tester,
    ) async {
      await pumpResolved(tester);
      await tester.enterText(usernameField(), 'joanne');
      expect(focused(tester, usernameField()), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focused(tester, passwordField()), isTrue);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(focused(tester, usernameField()), isTrue);
      expect(text(tester, usernameField()), 'joanne');
    }, variant: keyboards);

    testWidgets('a Tab that arrives as text moves on and is not typed', (
      tester,
    ) async {
      // What the iPhone build on a Mac gets: UIKit hands the key to the
      // field as a character rather than as a key event.
      await pumpResolved(tester);
      await tester.enterText(usernameField(), 'joanne');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'joanne\t',
          selection: TextSelection.collapsed(offset: 7),
        ),
      );
      await tester.pump();

      expect(text(tester, usernameField()), 'joanne');
      expect(focused(tester, passwordField()), isTrue);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '\t',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(text(tester, passwordField()), isEmpty);
      expect(focused(tester, usernameField()), isTrue);
    }, variant: keyboards);

    testWidgets('Enter moves from the username on, and signs in from the '
        'password', (tester) async {
      final session = await pumpResolved(tester);
      await tester.enterText(usernameField(), 'joanne');
      expect(
        tester.widget<TextField>(usernameField()).textInputAction,
        TextInputAction.next,
      );
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pump();
      expect(focused(tester, passwordField()), isTrue);

      await tester.enterText(passwordField(), 'secret pass');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(session.logins, [(username: 'joanne', password: 'secret pass')]);
    }, variant: keyboards);
  });

  group('Signing in', () {
    Finder usernameField() => find.widgetWithText(TextField, 'Username');
    Finder passwordField() => find.widgetWithText(TextField, 'Password');

    Future<void> signIn(WidgetTester tester) async {
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();
    }

    late List<MethodCall> textInput;
    setUp(() => textInput = []);
    void recordTextInput(WidgetTester tester) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        (call) async {
          textInput.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.textInput,
          null,
        ),
      );
    }

    bool savedToPasswordManager() => textInput.any(
      (c) =>
          c.method == 'TextInput.finishAutofillContext' && c.arguments == true,
    );

    testWidgets('autofilled fields signed in straight away are what is sent', (
      tester,
    ) async {
      final session = await pumpResolved(tester);
      recordTextInput(tester);
      _autofill(tester, usernameField(), 'Joanne ');
      _autofill(tester, passwordField(), 'secret pass');
      await signIn(tester);

      expect(session.logins, [(username: 'joanne', password: 'secret pass')]);
      expect(savedToPasswordManager(), isTrue);
    });

    testWidgets('a refused sign-in keeps the form and says why', (
      tester,
    ) async {
      final session = await pumpResolved(tester);
      recordTextInput(tester);
      session.loginFailure = const PasswordLoginException(
        PasswordLoginFailure.wrongPassword,
      );
      _autofill(tester, usernameField(), 'joanne');
      _autofill(tester, passwordField(), 'old password');
      await signIn(tester);

      expect(find.text('Wrong password.'), findsOneWidget);
      // Still the filled-in form, not an empty first screen.
      expect(find.text('joanne'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      // A refused password is never offered to the password manager.
      expect(savedToPasswordManager(), isFalse);

      // The message goes as the password is corrected, and the new one is
      // what the next try sends.
      session.loginFailure = null;
      await tester.enterText(passwordField(), 'new password');
      await tester.pump();
      expect(find.text('Wrong password.'), findsNothing);
      await signIn(tester);
      expect(session.logins.last.password, 'new password');
    });

    testWidgets('an unknown name is told apart from a wrong password', (
      tester,
    ) async {
      final session = await pumpResolved(tester);
      session.loginFailure = const PasswordLoginException(
        PasswordLoginFailure.noSuchUser,
      );
      await tester.enterText(usernameField(), 'joan');
      await tester.enterText(passwordField(), 'pw');
      await signIn(tester);

      expect(find.text('There is no account with this name.'), findsOneWidget);
    });

    testWidgets('an e-mail address is sent as one, not as a username', (
      tester,
    ) async {
      final session = await pumpResolved(tester);
      await tester.enterText(usernameField(), 'joanne.t@gmail.com');
      await tester.enterText(passwordField(), 'pw');
      await signIn(tester);

      expect(session.logins, isEmpty);
      expect(session.emailLogins, [
        (email: 'joanne.t@gmail.com', password: 'pw'),
      ]);
    });

    testWidgets('a server without e-mail sign-in points to the username', (
      tester,
    ) async {
      final session = await pumpResolved(tester);
      session.loginFailure = const PasswordLoginException(
        PasswordLoginFailure.emailUnsupported,
      );
      await tester.enterText(usernameField(), 'joanne.t@gmail.com');
      await tester.enterText(passwordField(), 'pw');
      await signIn(tester);

      expect(
        find.text('Use your username, not your e-mail address.'),
        findsOne,
      );
      expect(find.byType(OutlinedButton), findsNothing);
    });

    testWidgets('and offers the username this device signed up with', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      stores.settings.setString(
        WeftSettings.lastUserId,
        '@joannetrenkel:matrix.aachen.dev',
      );
      final session = await pumpResolved(tester, stores: stores);
      session.loginFailure = const PasswordLoginException(
        PasswordLoginFailure.emailUnsupported,
      );
      await tester.enterText(usernameField(), 'joanne.t@gmail.com');
      await tester.enterText(passwordField(), 'pw');
      await signIn(tester);

      expect(
        find.text(
          'Sign in with your username (joannetrenkel), not your e-mail '
          'address.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Use joannetrenkel'));
      await tester.pumpAndSettle();
      expect(find.text('joannetrenkel'), findsOneWidget);

      session.loginFailure = null;
      await signIn(tester);
      expect(session.logins.single.username, 'joannetrenkel');
    });

    testWidgets('a Matrix ID on another server signs in there', (tester) async {
      final session = await pumpResolved(tester);
      await tester.enterText(usernameField(), '@joanne:example.org');
      await tester.enterText(passwordField(), 'pw');
      await signIn(tester);

      expect(session.resolved, 'example.org');
      expect(session.logins.single.username, '@joanne:example.org');
    });

    testWidgets('empty fields are caught before the server is asked', (
      tester,
    ) async {
      final session = await pumpResolved(tester);
      await tester.enterText(usernameField(), '   ');
      await signIn(tester);

      expect(find.text('Enter your username.'), findsOneWidget);
      await tester.enterText(usernameField(), 'joanne');
      await signIn(tester);
      expect(find.text('Enter your username.'), findsNothing);
      expect(find.text('Enter your password.'), findsOneWidget);
      expect(session.logins, isEmpty);
    });

    testWidgets('a successful sign-in is remembered for next time', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      await pumpResolved(tester, stores: stores);
      await tester.enterText(usernameField(), 'Joanne');
      await tester.enterText(passwordField(), 'pw');
      await signIn(tester);

      expect(
        stores.settings.getString(WeftSettings.lastUserId),
        '@joanne:matrix.aachen.dev',
      );
    });

    testWidgets('forgot password explains what the server can do', (
      tester,
    ) async {
      await pumpResolved(tester);
      await tester.ensureVisible(find.text('Forgot password?'));
      await tester.tap(find.text('Forgot password?'));
      await tester.pumpAndSettle();

      expect(find.textContaining('can’t send you a reset link'), findsOne);
    });

    testWidgets('neither form saves to the password manager when it closes', (
      tester,
    ) async {
      await pumpResolved(tester, start: LoginPage.welcome);
      for (final page in ['Sign in', 'Create account']) {
        await tapText(tester, page);
        expect(
          tester
              .widget<AutofillGroup>(find.byType(AutofillGroup))
              .onDisposeAction,
          AutofillContextAction.cancel,
        );
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('sign-up saves the username as the server stored it', (
      tester,
    ) async {
      final session = await pumpResolved(tester, start: LoginPage.create);
      recordTextInput(tester);
      final fields = find.byType(TextField);
      _autofill(tester, fields.at(0), 'Joanne ');
      _autofill(tester, fields.at(1), 'generated-PW-1');
      await submit(tester);

      expect(session.registrations.single.username, 'joanne');
      expect(find.text('joanne'), findsOneWidget);
      expect(savedToPasswordManager(), isTrue);
      final hints = [
        for (final i in [0, 1])
          tester.widget<TextField>(fields.at(i)).autofillHints,
      ];
      expect(hints, [
        [AutofillHints.newUsername],
        [AutofillHints.newPassword],
      ]);
    });
  });
}

/// Fills [field] the way a password manager does: through the autofill
/// client, all at once, without a keystroke or a focus change.
void _autofill(WidgetTester tester, Finder field, String value) {
  final editable = tester.state<EditableTextState>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  editable.autofill(
    TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    ),
  );
}

final _redirect = Uri.parse('com.erictrenkel.sennit:/oauth');
final _page = Uri.parse('https://matrix.aachen.dev/oauth2/authorize');

/// Hands back whatever [answer] makes of the redirect address, as if the
/// person had finished — or, for null, closed — the page.
class _FakeBrowser implements BrowserLogin {
  _FakeBrowser(this.answer);

  final Uri? Function(Uri redirect) answer;
  final opened = <Uri>[];

  @override
  Future<Uri?> run(
    Future<Uri> Function(Uri redirectUri) pageFor, {
    required String doneText,
  }) async {
    opened.add(await pageFor(_redirect));
    return answer(_redirect);
  }

  @override
  void cancel() {}
}

class _FakeSession implements WeftMatrixSession {
  _FakeSession({
    required this.offer,
    this.methods = const LoginMethods(password: true),
  });

  final RegistrationOffer? offer;
  final LoginMethods methods;

  final oauthStarts = <({Uri redirect, bool create})>[];
  final oauthCallbacks = <Uri>[];
  final ssoCallbacks = <Uri>[];
  Exception? oauthFailure;

  /// Thrown by the next [register] instead of creating anything.
  Exception? failure;

  /// Thrown by the next sign-in instead of signing in.
  Exception? loginFailure;
  final logins = <({String username, String password})>[];
  final emailLogins = <({String email, String password})>[];

  @override
  Future<void> loginWithPassword({
    required String username,
    required String password,
  }) async {
    logins.add((username: username, password: password));
    if (loginFailure case final error?) throw error;
  }

  @override
  Future<void> loginWithEmail({
    required String email,
    required String password,
  }) async {
    emailLogins.add((email: email, password: password));
    if (loginFailure case final error?) throw error;
  }

  String? resolved;

  /// Thrown instead of finding the server.
  Exception? serverFailure;
  final List<({String username, String password, String token})> registrations =
      [];

  @override
  Future<HomeserverDiscovery> checkHomeserver(String input) async {
    if (serverFailure case final error?) throw error;
    resolved = input;
    return HomeserverDiscovery(
      baseUrl: Uri.parse('https://$input'),
      serverName: input,
    );
  }

  @override
  Future<LoginMethods> loginMethods() async => methods;

  @override
  Future<OidcLoginSession> beginOAuthLogin(
    Uri redirectUri, {
    bool create = false,
  }) async {
    oauthStarts.add((redirect: redirectUri, create: create));
    return OidcLoginSession(
      oidcClientData: OidcClientData(
        clientId: 'client',
        clientIdIssuedAt: null,
        clientInformation: OidcClientInformation(
          clientName: 'Sennit',
          clientUri: Uri.parse('https://erictrenkel.com/apps/sennit/'),
          logoUri: null,
          tosUri: null,
          policyUri: null,
        ),
        additionalProperties: const {},
      ),
      authenticationUri: _page,
      redirectUri: redirectUri,
      codeVerifier: 'verifier',
      state: 'the-state',
    );
  }

  @override
  Future<void> completeOAuthLogin(
    OidcLoginSession attempt,
    Uri callback,
  ) async {
    if (oauthFailure case final error?) throw error;
    oauthCallbacks.add(callback);
  }

  @override
  Uri ssoRedirectUrl(String redirectUrl, {String? providerId}) => Uri.parse(
    'https://matrix.aachen.dev/_matrix/client/v3/login/sso/redirect/'
    '$providerId',
  ).replace(queryParameters: {'redirectUrl': redirectUrl});

  @override
  Future<void> completeSsoLogin(Uri callback) async {
    ssoCallbacks.add(callback);
  }

  @override
  Future<RegistrationOffer> registrationOffer() async {
    // Null stands for a server that could not be asked.
    return offer ?? (throw Exception('offline'));
  }

  @override
  Future<void> register({
    required String username,
    required String password,
    String? registrationToken,
  }) async {
    if (failure case final error?) throw error;
    registrations.add((
      username: username,
      password: password,
      token: registrationToken ?? '',
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
