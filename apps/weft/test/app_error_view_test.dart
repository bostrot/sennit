import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/error_view.dart';
import 'package:weft/app/localisation.dart';

/// A screen that fails to build near the root of the app.
///
/// In a release build Flutter draws a plain grey box where it failed, and at
/// the root that box is the whole window: users saw Sennit as a grey screen,
/// in the app and in the app switcher, with nothing to tap. These pin the
/// replacement: words, a way to try again, and no sentence crammed into a
/// single broken row.
void main() {
  late ErrorWidgetBuilder original;
  setUp(() {
    original = ErrorWidget.builder;
    installAppErrorWidget(debugAlways: true);
  });
  tearDown(() => ErrorWidget.builder = original);

  testWidgets('a failed screen says so and builds again on Try again', (
    tester,
  ) async {
    var fail = true;
    await tester.pumpWidget(
      ProviderScope(
        child: AppRestartScope(
          builder: (key) => MaterialApp(
            key: key,
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            home: Builder(
              builder: (context) {
                if (fail) throw StateError('read before bootstrap');
                return const Text('inbox');
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isStateError);

    expect(find.byKey(const ValueKey('app-error-view')), findsOneWidget);
    expect(find.text('Something went wrong showing this screen'), findsOne);

    fail = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.text('inbox'), findsOneWidget);
    expect(find.byKey(const ValueKey('app-error-view')), findsNothing);
  });

  testWidgets('a failure above the app itself still has words', (tester) async {
    // Nothing above: no Localizations, no Directionality, no theme — which is
    // the case when what failed is the app's own builder.
    await tester.pumpWidget(
      AppRestartScope(
        builder: (key) =>
            Builder(key: key, builder: (_) => throw StateError('root')),
      ),
    );
    expect(tester.takeException(), isStateError);
    await tester.pump();

    expect(find.byKey(const ValueKey('app-error-view')), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('a failed row stays a quiet blank', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        home: Scaffold(
          body: Column(
            children: [
              SizedBox(
                height: 72,
                child: Builder(builder: (_) => throw StateError('row')),
              ),
              const Text('the rest of the inbox'),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isStateError);
    await tester.pump();

    expect(find.byKey(const ValueKey('app-error-view')), findsNothing);
    expect(find.text('the rest of the inbox'), findsOneWidget);
  });

  testWidgets('the message comes in the reader\'s language', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        localizationsDelegates: weftLocalizationsDelegates,
        supportedLocales: weftSupportedLocales,
        home: Builder(builder: (_) => throw StateError('de')),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isStateError);

    expect(
      find.text('Beim Anzeigen dieses Bildschirms ist etwas schiefgelaufen'),
      findsOneWidget,
    );
    expect(find.text('Erneut versuchen'), findsOneWidget);
  });
}
