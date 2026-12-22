import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';

import 'package:weft/features/settings/appearance_sheet.dart';

import 'support/a11y_harness.dart';

/// Settings → Appearance on an iPhone: a bottom sheet, with no back button and
/// no back gesture, used to grow to the top of the screen at large text sizes
/// and leave no way to close it. It must always be closable.
void main() {
  const phone = Size(390, 844);
  const statusBar = 47.0;

  Future<void> openSheet(WidgetTester tester, {double textScale = 1}) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    tester.view.padding = const FakeViewPadding(top: statusBar, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: statusBar, bottom: 34);
    await pumpScreen(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showAppearanceSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      size: phone,
      stores: stores,
      textScale: textScale,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
  }

  for (final textScale in [1.0, 2.0]) {
    testWidgets('stays below the status bar with a barrier above it '
        '(text ×$textScale)', (tester) async {
      await openSheet(tester, textScale: textScale);
      final top = tester.getTopLeft(find.byType(BottomSheet)).dy;
      expect(top, greaterThanOrEqualTo(statusBar));
      expect(
        top,
        greaterThanOrEqualTo(
          phone.height * (1 - appearanceSheetMaxHeightFactor) - 1,
        ),
      );

      // The strip above the sheet is barrier, and tapping it closes the sheet.
      await tester.tapAt(Offset(phone.width / 2, top / 2));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('has a close button on a phone', (tester) async {
    await openSheet(tester, textScale: 2);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('closes by dragging the handle down', (tester) async {
    await openSheet(tester, textScale: 2);
    final handle = find.bySemanticsLabel(
      RegExp('Dismiss|drag', caseSensitive: false),
    );
    final start = handle.evaluate().isNotEmpty
        ? tester.getCenter(handle.first)
        : tester.getTopLeft(find.byType(BottomSheet)) + const Offset(195, 12);
    await tester.dragFrom(start, const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('closes with the system back action', (tester) async {
    await openSheet(tester, textScale: 2);
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    await navigator.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });
}
