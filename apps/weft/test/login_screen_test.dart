import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart'
    show OidcClientData, OidcClientInformation, OidcLoginSession;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/auth/browser_login.dart';
import 'package:weft/features/auth/login_screen.dart';
import 'package:weft/features/auth/matrix_server_sheet.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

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
  }) async {
    final session = _FakeSession(offer: offer, methods: methods);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          matrixSessionProvider.overrideWithValue(session),
          if (browser != null) browserLoginProvider.overrideWithValue(browser),
          if (stores != null) storesProvider.overrideWithValue(stores),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: const LoginScreen(),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Continue'));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    return session;
  }

  Future<void> openCreateForm(WidgetTester tester) async {
    await tester.ensureVisible(find.text('New here? Create an account'));
    await tester.tap(find.text('New here? Create an account'));
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Create account'));
    await tester.tap(find.text('Create account'));
    await tester.pumpAndSettle();
  }

  group('What is a Matrix server?', () {
    Future<_FakeSession> pumpUnresolved(WidgetTester tester) async {
      final session = _FakeSession(offer: RegistrationOffer.open);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [matrixSessionProvider.overrideWithValue(session)],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: const LoginScreen(),
          ),
        ),
      );
      return session;
    }

    Future<void> openSheet(WidgetTester tester) async {
      await tester.ensureVisible(find.byType(MatrixServerInfoButton));
      await tester.tap(find.byType(MatrixServerInfoButton));
      await tester.pumpAndSettle();
    }

    testWidgets('sits under the server field and explains it', (tester) async {
      await pumpUnresolved(tester);
      expect(find.text('What is a Matrix server?'), findsOneWidget);

      await openSheet(tester);
      expect(find.byType(MatrixServerSheet), findsOneWidget);
      expect(find.text('Use our public server'), findsOneWidget);
      expect(find.text('Host your own'), findsOneWidget);
      expect(find.text('Bridges'), findsOneWidget);
      expect(find.textContaining('matrix.aachen.dev'), findsWidgets);
    });

    testWidgets('picking our server fills the field and resolves it', (
      tester,
    ) async {
      final session = await pumpUnresolved(tester);
      await tester.enterText(find.byType(TextField).first, 'elsewhere.org');
      await openSheet(tester);

      await tester.ensureVisible(find.text('Use matrix.aachen.dev'));
      await tester.tap(find.text('Use matrix.aachen.dev'));
      await tester.pumpAndSettle();

      expect(find.byType(MatrixServerSheet), findsNothing);
      expect(session.resolved, kDefaultHomeserver);
      expect(find.text('Sign in'), findsOneWidget);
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

      await pumpUnresolved(tester);
      await openSheet(tester);
      for (final label in [
        'Synapse installation guide',
        'Browse available bridges',
      ]) {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      expect(launched, [
        MatrixServerLinks.synapse.toString(),
        MatrixServerLinks.bridges.toString(),
      ]);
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
      expect(find.text(note), findsOneWidget);
      // The notes under the field are long enough to push the link out of
      // the test window.
      await tester.ensureVisible(find.text('Terms'));
      await tester.tap(find.text('Terms'));
      await tester.pumpAndSettle();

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
      expect(find.byType(BridgePrivacyNote), findsOneWidget);
      await tester.ensureVisible(find.text('Learn more'));
      await tester.tap(find.text('Learn more'));
      await tester.pumpAndSettle();
      expect(launched, [MatrixServerLinks.communityPrivacy.toString()]);
      expect(MatrixServerLinks.communityPrivacy.fragment, 'public-server');
    });

    testWidgets('stays on the form while creating an account', (tester) async {
      await pumpResolved(tester);
      await openCreateForm(tester);
      expect(find.text(note), findsOneWidget);
    });

    testWidgets('is not said of another server', (tester) async {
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
            theme: WeftTheme.build(),
            home: const LoginScreen(),
          ),
        ),
      );
      expect(find.text(note), findsOneWidget);
      expect(find.byType(BridgePrivacyNote), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'elsewhere.org');
      await tester.pump();
      expect(find.text(note), findsNothing);
      expect(find.byType(BridgePrivacyNote), findsNothing);
    });
  });

  testWidgets('a new install is pointed at the default server', (tester) async {
    final session = await pumpResolved(tester);
    expect(session.resolved, kDefaultHomeserver);
    expect(kDefaultHomeserver, 'matrix.aachen.dev');
  });

  testWidgets('signing in is still server, username, password', (tester) async {
    await pumpResolved(tester);
    // The Patrol suite finds these three by position.
    expect(find.byType(TextField), findsNWidgets(3));
    expect(find.text('Sign in'), findsOneWidget);
  });

  testWidgets('creates an account with the typed name, lowercased', (
    tester,
  ) async {
    final session = await pumpResolved(tester);
    await openCreateForm(tester);

    // Server, username, password, password again — and no invite code, since
    // this server did not ask for one.
    expect(find.byType(TextField), findsNWidgets(4));
    await tester.enterText(find.byType(TextField).at(1), ' Anna ');
    await tester.pump();
    expect(find.text('You will be @anna:matrix.aachen.dev'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(2), 'correct horse');
    await tester.enterText(find.byType(TextField).at(3), 'correct horse');
    await submit(tester);

    expect(session.registrations, [
      (username: 'anna', password: 'correct horse', token: ''),
    ]);
  });

  testWidgets('a mistyped repeat is caught before the server is asked', (
    tester,
  ) async {
    final session = await pumpResolved(tester);
    await openCreateForm(tester);
    await tester.enterText(find.byType(TextField).at(1), 'anna');
    await tester.enterText(find.byType(TextField).at(2), 'correct horse');
    await tester.enterText(find.byType(TextField).at(3), 'correct hores');
    await submit(tester);

    expect(find.text('The two passwords do not match.'), findsOneWidget);
    expect(session.registrations, isEmpty);
  });

  testWidgets('an invitation-only server gets an invite code field', (
    tester,
  ) async {
    final session = await pumpResolved(
      tester,
      offer: RegistrationOffer.needsToken,
    );
    await openCreateForm(tester);
    expect(find.byType(TextField), findsNWidgets(5));

    await tester.enterText(find.byType(TextField).at(1), 'anna');
    await tester.enterText(find.byType(TextField).at(2), 'correct horse');
    await tester.enterText(find.byType(TextField).at(3), 'correct horse');
    await submit(tester);
    expect(find.text('Enter your invite code.'), findsOneWidget);
    expect(session.registrations, isEmpty);

    session.failure = const RegistrationException(
      RegistrationFailure.tokenRejected,
    );
    await tester.enterText(find.byType(TextField).at(4), 'not-a-code');
    await submit(tester);
    expect(
      find.text(
        'That invite code was not accepted. Check it, or ask for a new one.',
      ),
      findsOneWidget,
    );
    // The refusal leaves the form as it was: what was typed is still there.
    expect(find.text('anna'), findsOneWidget);

    session.failure = null;
    await tester.enterText(find.byType(TextField).at(4), 'welcome');
    await submit(tester);
    expect(session.registrations.last.token, 'welcome');
  });

  testWidgets('a server with sign-up switched off says so, with no form', (
    tester,
  ) async {
    await pumpResolved(tester, offer: RegistrationOffer.closed);
    await openCreateForm(tester);

    expect(
      find.text(
        'matrix.aachen.dev is not accepting new accounts from the app right '
        'now.',
      ),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create account'),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('a taken username is named as that', (tester) async {
    final session = await pumpResolved(tester);
    session.failure = Exception('M_USER_IN_USE: User ID already taken.');
    await openCreateForm(tester);
    await tester.enterText(find.byType(TextField).at(1), 'anna');
    await tester.enterText(find.byType(TextField).at(2), 'correct horse');
    await tester.enterText(find.byType(TextField).at(3), 'correct horse');
    await submit(tester);

    expect(find.text('That username is taken. Try another.'), findsOneWidget);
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

      // Only the server field: no username or password to type.
      expect(find.byType(TextField), findsOneWidget);
      expect(find.textContaining('signs you in on its own page'), findsOne);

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
      );
      await openCreateForm(tester);

      expect(find.byType(TextField), findsOneWidget);
      expect(find.textContaining('own sign-up page'), findsOne);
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
      expect(find.byType(TextField), findsNWidgets(3));
      expect(find.text('Sign in'), findsOneWidget);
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

      expect(find.byType(TextField), findsOneWidget);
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
      expect(find.byType(TextField), findsOneWidget);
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
      await tester.ensureVisible(find.text('Sign in'));
      await tester.tap(find.text('Sign in'));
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

      expect(
        find.text('Wrong password for @joanne:matrix.aachen.dev.'),
        findsOneWidget,
      );
      // Still the filled-in form, not an empty first screen.
      expect(find.text('joanne'), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
      // A refused password is never offered to the password manager.
      expect(savedToPasswordManager(), isFalse);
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

      expect(
        find.text(
          'There is no account @joan:matrix.aachen.dev. Check the username, '
          'or create an account.',
        ),
        findsOneWidget,
      );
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

      expect(find.textContaining('doesn’t sign in with an e-mail'), findsOne);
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

      expect(find.text('Enter your username and password.'), findsOneWidget);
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
      await pumpResolved(tester);
      expect(
        tester
            .widget<AutofillGroup>(find.byType(AutofillGroup))
            .onDisposeAction,
        AutofillContextAction.cancel,
      );
      await openCreateForm(tester);
      expect(
        tester
            .widget<AutofillGroup>(find.byType(AutofillGroup))
            .onDisposeAction,
        AutofillContextAction.cancel,
      );
    });

    testWidgets('sign-up saves the username as the server stored it', (
      tester,
    ) async {
      final session = await pumpResolved(tester);
      recordTextInput(tester);
      await openCreateForm(tester);
      final fields = find.byType(TextField);
      _autofill(tester, fields.at(1), 'Joanne ');
      _autofill(tester, fields.at(2), 'generated-PW-1');
      _autofill(tester, fields.at(3), 'generated-PW-1');
      await submit(tester);

      expect(session.registrations.single.username, 'joanne');
      expect(find.text('joanne'), findsOneWidget);
      expect(savedToPasswordManager(), isTrue);
      final hints = [
        for (final i in [1, 2, 3])
          tester.widget<TextField>(fields.at(i)).autofillHints,
      ];
      expect(hints, [
        [AutofillHints.newUsername],
        [AutofillHints.newPassword],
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
  final List<({String username, String password, String token})> registrations =
      [];

  @override
  Future<HomeserverDiscovery> checkHomeserver(String input) async {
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
