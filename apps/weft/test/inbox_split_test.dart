import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/inbox_split.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// The two-pane inbox on a desktop window that is not maximized: the divider
/// between the list and the chat can be dragged, the width is kept, and no
/// filter chip is pushed out of the list's pane.
void main() {
  setUpAll(loadGoldenFonts);

  const divider = ValueKey('inbox-split-divider');

  /// Where the list pane ends, as an x coordinate: the divider's centre.
  double boundary(WidgetTester tester) =>
      tester.getCenter(find.byKey(divider)).dx;

  Future<void> pump(
    WidgetTester tester, {
    required Size size,
    WeftStores? stores,
    bool rtl = false,
  }) => pumpWeft(
    tester,
    const InboxShell(),
    size: size,
    pointer: true,
    stores: stores ?? WeftStores.inMemory(),
    variant: rtl
        ? const WeftGoldenVariant(name: 'rtl', locale: Locale('ar'))
        : weftGoldenBaseline,
  );

  group('inboxListWidth', () {
    test('defaults to the two-to-three split', () {
      expect(inboxListWidth(room: 1000), 400);
    });

    test('keeps a dragged width that fits', () {
      expect(inboxListWidth(room: 1000, preferred: 520), 520);
    });

    test('never narrower than the list minimum', () {
      expect(inboxListWidth(room: 1000, preferred: 100), kInboxListMinWidth);
    });

    test('leaves the chat its minimum', () {
      expect(
        inboxListWidth(room: 1000, preferred: 900),
        1000 - kInboxDetailMinWidth,
      );
    });

    test('a window too narrow for both keeps the list minimum', () {
      expect(inboxListWidth(room: 500), kInboxListMinWidth);
      expect(inboxListWidth(room: 200), 200);
    });
  });

  for (final rtl in [false, true]) {
    final dir = rtl ? 'right-to-left' : 'left-to-right';

    for (final width in [900.0, 1200.0, 1600.0]) {
      testWidgets('every filter chip fits its pane at $width, $dir', (
        tester,
      ) async {
        await pump(tester, size: Size(width, 800), rtl: rtl);
        expect(tester.takeException(), isNull);

        final edge = boundary(tester);
        final chips = find.byType(FilterChip);
        // Unread, groups, people, needs reply, drafts and archived.
        expect(chips, findsNWidgets(6));
        for (final chip in chips.evaluate()) {
          final rect = tester.getRect(find.byWidget(chip.widget));
          if (rtl) {
            expect(rect.left, greaterThanOrEqualTo(edge), reason: '$rect');
            expect(rect.right, lessThanOrEqualTo(width));
          } else {
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(edge), reason: '$rect');
          }
        }
      });
    }

    testWidgets('dragging the divider resizes the panes, $dir', (tester) async {
      final stores = WeftStores.inMemory();
      await pump(tester, size: const Size(1200, 800), stores: stores, rtl: rtl);
      final before = boundary(tester);

      // Dragged away from the list's side, so the list gets wider.
      final outward = rtl ? -120.0 : 120.0;
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(divider)),
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(Offset(outward / 6, 0));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();

      expect(boundary(tester) - before, moreOrLessEquals(outward, epsilon: 1));
      expect(tester.takeException(), isNull);

      final stored = stores.settings.getDouble(WeftSettings.inboxLastListWidth);
      expect(stored, isNotNull);

      // A new window opens on the width that was left.
      await tester.pumpWidget(const SizedBox());
      await pump(tester, size: const Size(1200, 800), stores: stores, rtl: rtl);
      expect(boundary(tester), moreOrLessEquals(before + outward, epsilon: 1));
    });
  }

  testWidgets('the divider stops at the minimums', (tester) async {
    final stores = WeftStores.inMemory();
    await pump(tester, size: const Size(1200, 800), stores: stores);

    await tester.drag(find.byKey(divider), const Offset(-1000, 0));
    await tester.pumpAndSettle();
    expect(
      stores.settings.getDouble(WeftSettings.inboxLastListWidth),
      kInboxListMinWidth,
    );

    await tester.drag(find.byKey(divider), const Offset(2000, 0));
    await tester.pumpAndSettle();
    expect(1200 - boundary(tester), greaterThan(kInboxDetailMinWidth));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a stored width wider than the window is squeezed, not lost', (
    tester,
  ) async {
    final stores = WeftStores.inMemory()
      ..settings.setDouble(WeftSettings.inboxLastListWidth, 700);
    await pump(tester, size: const Size(1000, 800), stores: stores);
    expect(1000 - boundary(tester), greaterThanOrEqualTo(kInboxDetailMinWidth));
    expect(tester.takeException(), isNull);
    expect(stores.settings.getDouble(WeftSettings.inboxLastListWidth), 700);
  });

  testWidgets('double-clicking the divider restores the default split', (
    tester,
  ) async {
    final stores = WeftStores.inMemory()
      ..settings.setDouble(WeftSettings.inboxLastListWidth, 500);
    await pump(tester, size: const Size(1200, 800), stores: stores);
    final dragged = boundary(tester);

    await tester.tap(find.byKey(divider));
    await tester.pump(kDoubleTapMinTime);
    await tester.tap(find.byKey(divider));
    await tester.pumpAndSettle();

    expect(boundary(tester), isNot(moreOrLessEquals(dragged, epsilon: 1)));
    expect(stores.settings.getDouble(WeftSettings.inboxLastListWidth), isNull);
  });
}
