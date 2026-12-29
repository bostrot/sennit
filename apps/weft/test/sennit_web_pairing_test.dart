import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_remote/weft_remote.dart';

import 'package:weft/app/localisation.dart';
import 'package:weft/features/auth/connect_phone_screen.dart';
import 'package:weft/features/settings/sennit_web_pairing_dialog.dart';
import 'package:weft/services/web/phone_connection_errors.dart';
import 'package:weft/services/web/sennit_web_server.dart';

/// Number matching as the user sees it: "Connect" and the code in the
/// browser, the choice of numbers on the phone.
void main() {
  Widget app(Widget home) => MaterialApp(
    localizationsDelegates: weftLocalizationsDelegates,
    supportedLocales: weftSupportedLocales,
    theme: WeftTheme.build(),
    home: home,
  );

  group('browser', () {
    testWidgets('Connect shows the code, then connects', (tester) async {
      final accepted = Completer<void>();
      var retried = 0;
      await tester.pumpWidget(
        app(
          ConnectPhoneScreen(
            problem: PhoneConnectionProblem.notPaired,
            onRetry: () => retried++,
            pair: ({required onCode}) async {
              onCode('042 917');
              await accepted.future;
            },
          ),
        ),
      );
      expect(find.text('Connect'), findsOneWidget);
      await tester.tap(find.text('Connect'));
      // A spinner runs while the phone is asked: pump, not settle.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('042 917'), findsOneWidget);
      expect(find.text('On your phone, select this number'), findsOneWidget);
      expect(retried, 0);

      accepted.complete();
      // The app swaps this screen out once connected; until then it waits.
      await tester.pump();
      expect(retried, 1);
    });

    testWidgets('over a relay, it says what to do about a new address', (
      tester,
    ) async {
      final hint = find.textContaining('has a new address now');
      for (final (problem, isOnRelay) in [
        (PhoneConnectionProblem.unreachable, true),
        (PhoneConnectionProblem.unreachable, false),
        (PhoneConnectionProblem.crowded, true),
      ]) {
        await tester.pumpWidget(
          app(
            ConnectPhoneScreen(
              problem: problem,
              isOnRelay: isOnRelay,
              onRetry: () {},
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        expect(
          hint,
          problem == PhoneConnectionProblem.unreachable && isOnRelay
              ? findsOneWidget
              : findsNothing,
        );
      }
    });

    testWidgets('a wrong pick on the phone is explained', (tester) async {
      await tester.pumpWidget(
        app(
          ConnectPhoneScreen(
            problem: PhoneConnectionProblem.notPaired,
            onRetry: () {},
            pair: ({required onCode}) async {
              onCode('042 917');
              throw const PairingException(PairingFailure.mismatch);
            },
          ),
        ),
      );
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(find.textContaining('did not match'), findsOneWidget);
      // And it can be tried again.
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
    });

    testWidgets('a phone that pauses says for how long', (tester) async {
      await tester.pumpWidget(
        app(
          ConnectPhoneScreen(
            problem: PhoneConnectionProblem.notPaired,
            onRetry: () {},
            pair: ({required onCode}) async => throw const PairingException(
              PairingFailure.busy,
              wait: Duration(seconds: 61),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(find.textContaining('in 2 minutes'), findsOneWidget);
    });

    testWidgets('a phone with many connections is tried again', (tester) async {
      var retried = 0;
      Widget screen({required bool isTrying}) => app(
        ConnectPhoneScreen(
          problem: PhoneConnectionProblem.crowded,
          isTrying: isTrying,
          onRetry: () => retried++,
          pair: ({required onCode}) async {},
        ),
      );
      await tester.pumpWidget(screen(isTrying: false));
      expect(find.textContaining('keeps trying'), findsOneWidget);
      await tester.pump(ConnectPhoneScreen.retryAfter * 0.9);
      expect(retried, 0);
      await tester.pump(ConnectPhoneScreen.retryAfter * 1.2);
      expect(retried, 1);
      // One try at a time, and another after it.
      await tester.pumpWidget(screen(isTrying: true));
      await tester.pump(ConnectPhoneScreen.retryAfter * 3);
      expect(retried, 1);
      await tester.pumpWidget(screen(isTrying: false));
      await tester.pump(ConnectPhoneScreen.retryAfter * 2.1);
      expect(retried, 2);
    });

    testWidgets('pairing at such a phone is tried again too', (tester) async {
      var asked = 0;
      await tester.pumpWidget(
        app(
          ConnectPhoneScreen(
            problem: PhoneConnectionProblem.notPaired,
            onRetry: () {},
            pair: ({required onCode}) async {
              if (++asked == 2) onCode('042 917');
              throw const PhoneConnectionException(
                PhoneConnectionProblem.crowded,
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('Connect'));
      await tester.pump();
      expect(find.textContaining('keeps trying'), findsOneWidget);
      await tester.pump(ConnectPhoneScreen.retryAfter * 2.1);
      expect(asked, 2);
      // Not once the phone showed the question.
      await tester.pump(ConnectPhoneScreen.retryAfter * 3);
      expect(asked, 2);
      expect(find.textContaining('did not answer'), findsOneWidget);
    });

    testWidgets('an unreachable phone keeps "Try again"', (tester) async {
      await tester.pumpWidget(
        app(
          ConnectPhoneScreen(
            problem: PhoneConnectionProblem.unreachable,
            onRetry: () {},
            pair: ({required onCode}) async {},
          ),
        ),
      );
      expect(find.text('Connect'), findsNothing);
      expect(find.text('Try again'), findsOneWidget);
    });

    group('a phone that does not answer', () {
      late StreamController<void> wakes;
      late int tries;
      setUp(() {
        wakes = StreamController<void>.broadcast(sync: true);
        tries = 0;
      });
      tearDown(() => wakes.close());

      Future<void> show(
        WidgetTester tester, {
        bool isTrying = false,
        PhoneConnectionProblem problem = PhoneConnectionProblem.unreachable,
      }) => tester.pumpWidget(
        app(
          ConnectPhoneScreen(
            problem: problem,
            isTrying: isTrying,
            onRetry: () => tries++,
            pair: ({required onCode}) async {},
            wakes: wakes.stream,
          ),
        ),
      );

      /// One try that comes to nothing.
      Future<void> fail(WidgetTester tester) async {
        await show(tester, isTrying: true);
        await show(tester);
      }

      testWidgets('is tried again, with growing pauses', (tester) async {
        await show(tester);
        var pause = ConnectPhoneScreen.retryAfter;
        for (var i = 1; i <= 8; i++) {
          await tester.pump(pause * 0.95);
          expect(tries, i - 1, reason: 'not before $pause');
          await tester.pump(pause * 1.1);
          expect(tries, i);
          await fail(tester);
          pause *= 2;
          if (pause > ConnectPhoneScreen.longestPause) {
            pause = ConnectPhoneScreen.longestPause;
          }
        }
        expect(pause, ConnectPhoneScreen.longestPause);
      });

      testWidgets('is tried at once when the page wakes', (tester) async {
        await show(tester);
        for (var i = 0; i < 4; i++) {
          await tester.pump(ConnectPhoneScreen.longestPause * 2);
          await fail(tester);
        }
        expect(tries, 4);
        wakes.add(null);
        expect(tries, 5);
        // One at a time; the pauses start small again.
        await show(tester, isTrying: true);
        await tester.pump(ConnectPhoneScreen.longestPause * 3);
        expect(tries, 5);
        await show(tester);
        await tester.pump(ConnectPhoneScreen.retryAfter * 2.1);
        expect(tries, 6);
      });

      testWidgets('is tried once more when the page woke during a try', (
        tester,
      ) async {
        await show(tester, isTrying: true);
        wakes.add(null);
        wakes.add(null);
        expect(tries, 0);
        await show(tester);
        await tester.pump(const Duration(milliseconds: 1));
        expect(tries, 1);
        await fail(tester);
        await tester.pump(ConnectPhoneScreen.retryAfter * 0.95);
        expect(tries, 1);
        await tester.pump(ConnectPhoneScreen.retryAfter * 1.1);
        expect(tries, 2);
      });

      testWidgets('is tried once for several signs at the same time', (
        tester,
      ) async {
        await show(tester);
        // Before the page is built again.
        wakes
          ..add(null)
          ..add(null);
        expect(tries, 1);
        await tester.tap(find.text('Try again'));
        expect(tries, 1);

        // Nobody saw the try, as in a hidden tab: it is over, and the signs
        // since then count.
        await show(tester);
        await tester.pump(const Duration(milliseconds: 1));
        expect(tries, 2);
      });

      testWidgets('is not tried when it does not know this browser', (
        tester,
      ) async {
        for (final problem in [
          PhoneConnectionProblem.notPaired,
          PhoneConnectionProblem.versionMismatch,
        ]) {
          await show(tester, problem: problem);
          wakes.add(null);
          await tester.pump(const Duration(hours: 1));
          expect(tries, 0, reason: problem.name);
        }
      });
    });
  });

  group('phone', () {
    Future<void> open(WidgetTester tester, PairingPrompt prompt) async {
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    unawaited(showSennitWebPairingDialog(context, prompt)),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('offers the codes and answers with the one picked', (
      tester,
    ) async {
      final prompt = PairingPrompt(
        browserName: 'Firefox · Windows',
        address: '192.168.1.20',
        choices: const [42917, 518003, 7, 999999],
      );
      await open(tester, prompt);
      expect(find.text('Connect this browser?'), findsOneWidget);
      expect(find.textContaining('Firefox · Windows'), findsOneWidget);
      expect(find.text('192.168.1.20'), findsOneWidget);
      for (final code in ['042 917', '518 003', '000 007', '999 999']) {
        expect(find.text(code), findsOneWidget);
      }
      await tester.pump(SennitWebPairingDialog.settling);
      await tester.tap(find.text('518 003'));
      await tester.pumpAndSettle();
      expect(await prompt.answer, 518003);
      expect(find.text('Connect this browser?'), findsNothing);
    });

    testWidgets('a tap meant for what was there before selects nothing', (
      tester,
    ) async {
      final prompt = PairingPrompt(
        browserName: 'Firefox',
        choices: const [1, 2, 3, 4],
      );
      await tester.pumpWidget(app(SennitWebPairingDialog(prompt: prompt)));
      Iterable<VoidCallback?> taps() => tester
          .widgetList<OutlinedButton>(find.byType(OutlinedButton))
          .map((button) => button.onPressed);
      expect(taps(), everyElement(isNull));
      await tester.pump(SennitWebPairingDialog.settling);
      expect(taps(), everyElement(isNotNull));
    });

    testWidgets('"None of these" and "Don’t connect" both refuse', (
      tester,
    ) async {
      final none = PairingPrompt(browserName: '', choices: const [1, 2, 3, 4]);
      await open(tester, none);
      // A browser that sent no name is still named.
      expect(find.textContaining('A browser'), findsOneWidget);
      await tester.tap(find.text('None of these'));
      await tester.pumpAndSettle();
      expect(await none.answer, SennitWebPairingDialog.none);

      final declined = PairingPrompt(browserName: 'x', choices: const [1, 2]);
      await open(tester, declined);
      await tester.tap(find.text('Don’t connect'));
      await tester.pumpAndSettle();
      expect(await declined.answer, isNull);
    });

    testWidgets('closes itself when the browser leaves', (tester) async {
      final gone = Completer<void>();
      final prompt = PairingPrompt(
        browserName: 'Chrome',
        choices: const [1, 2, 3, 4],
        gone: gone.future,
      );
      await open(tester, prompt);
      expect(find.text('Connect this browser?'), findsOneWidget);
      gone.complete();
      await tester.pumpAndSettle();
      expect(find.text('Connect this browser?'), findsNothing);
      expect(await prompt.answer, isNull);
    });
  });
}
