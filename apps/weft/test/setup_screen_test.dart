import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/auth/setup_screen.dart';
import 'package:weft_design/weft_design.dart';

/// The permission steps after a first sign-in.
void main() {
  const phones = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  final en = lookupAppL10n(const Locale('en'));
  late WeftStores stores;
  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  Future<List<String>> pump(
    WidgetTester tester, {
    double textScale = 1,
    Size size = const Size(390, 844),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final calls = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesBootstrapProvider.overrideWith((ref) => stores),
          offerSennitPushProvider.overrideWithValue(false),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(surface: WeftSurface.touch),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: SetupScreen(onDone: () => calls.add('done')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return calls;
  }

  testWidgets('"Not now" is an answer, and is not asked again', (tester) async {
    await pump(tester);
    expect(find.text(en.setupNotificationsTitle), findsOneWidget);
    expect(notificationPermissionAsked(stores.settings), isFalse);
    await tester.tap(find.text(en.commonNotNow));
    await tester.pumpAndSettle();
    expect(notificationPermissionAsked(stores.settings), isTrue);
  }, variant: phones);

  testWidgets('goes back a step, with the button and the system\'s back', (
    tester,
  ) async {
    await pump(tester);
    expect(find.byType(BackButton), findsNothing);
    for (final back in [
      () => tester.tap(find.byType(BackButton)),
      () => tester.binding.handlePopRoute(),
    ]) {
      await tester.tap(find.text(en.commonNotNow));
      await tester.pumpAndSettle();
      expect(find.text(en.setupNotificationsTitle), findsNothing);
      await back();
      await tester.pumpAndSettle();
      expect(find.text(en.setupNotificationsTitle), findsOneWidget);
    }
  }, variant: phones);

  testWidgets('the buttons stay in reach on a small phone at 200 %', (
    tester,
  ) async {
    final calls = await pump(tester, textScale: 2, size: const Size(320, 568));
    while (calls.isEmpty) {
      expect(tester.takeException(), isNull);
      expect(find.byType(FilledButton).hitTestable(), findsOneWidget);
      final skip = find.text(en.commonNotNow).hitTestable();
      expect(skip, findsOneWidget);
      await tester.tap(skip);
      await tester.pump();
      // The last one leaves its spinner to the screen that follows.
      if (calls.isEmpty) await tester.pumpAndSettle();
    }
  }, variant: phones);

  test('no language names one system\'s question', () {
    for (final locale in AppL10n.supportedLocales) {
      expect(
        lookupAppL10n(locale).setupNotificationsBody,
        isNot(contains('Android')),
      );
    }
  });
}
