import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/search/search_screen.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';
import 'support/todo_fixtures.dart';

/// The card over the chat list.
void main() {
  // Real widths: the placeholder font makes every greeting too long.
  setUpAll(loadGoldenFonts);

  final en = lookupAppL10n(const Locale('en'));
  final header = find.byKey(const ValueKey('inbox-header'));

  Future<void> pump(
    WidgetTester tester, {
    WeftStores? stores,
    WeftSurface surface = WeftSurface.touch,
    Size size = const Size(390, 700),
    bool catchingUp = false,
  }) async {
    final store = stores ?? WeftStores.inMemory();
    addTearDown(store.dispose);
    await pumpWeft(
      tester,
      const InboxShell(),
      size: size,
      surface: surface,
      stores: store,
      catchingUp: catchingUp,
    );
  }

  TodoItem todo(String id, DateTime? due, {bool done = false}) =>
      TodoItem(id: id, title: id, createdAt: todoDay(-1), due: due, done: done);

  test('greets by the hour', () {
    String at(int hour) => inboxGreeting(en, DateTime(2026, 8, 15, hour));
    expect([at(5), at(11)], everyElement('Good morning'));
    expect([at(12), at(17)], everyElement('Good afternoon'));
    expect([at(18), at(0), at(4)], everyElement('Good evening'));
  });

  testWidgets('the icons stay where they are all day', (tester) async {
    for (final variant in [
      weftGoldenBaseline,
      const WeftGoldenVariant(name: 'de', locale: Locale('de')),
      const WeftGoldenVariant(name: 'fr', locale: Locale('fr')),
      const WeftGoldenVariant(name: 'large', textScale: 1.5),
    ]) {
      for (final width in [360.0, 390.0, 411.0, 430.0]) {
        final places = <int, List<Offset>>{};
        for (final hour in [8, 15, 21]) {
          await tester.pumpWidget(const SizedBox());
          await pumpWeft(
            tester,
            ProviderScope(
              overrides: [
                clockProvider.overrideWithValue(
                  () => DateTime(2026, 8, 15, hour),
                ),
              ],
              child: const InboxShell(),
            ),
            size: Size(width, 700),
            stores: WeftStores.inMemory(),
            variant: variant,
          );
          expect(tester.takeException(), isNull);
          places[hour] = [
            for (final icon in tester.widgetList(find.byType(IconButton)))
              if (find
                  .descendant(of: header, matching: find.byWidget(icon))
                  .evaluate()
                  .isNotEmpty)
                tester.getTopLeft(find.byWidget(icon)),
          ];
        }
        final where = '${variant.name} at $width';
        expect(places[15], places[8], reason: where);
        expect(places[21], places[8], reason: where);
      }
    }
  });

  testWidgets('counts what is unread and the to-dos late or due soon', (
    tester,
  ) async {
    await pump(
      tester,
      stores: todoStores(
        items: [
          todo('late', todoDay(-2)),
          todo('today', todoDay(0)),
          todo('far', todoDay(90)),
          todo('whenever', null),
          todo('done', todoDay(0), done: true),
        ],
      ),
    );
    expect(find.text('22 unread · 2 to-dos due soon'), findsOneWidget);
  });

  testWidgets('says that it is catching up instead of old counts', (
    tester,
  ) async {
    await pump(tester, catchingUp: true);
    expect(find.text(en.inboxCatchingUp), findsOneWidget);
    expect(find.textContaining('unread'), findsNothing);
  });

  testWidgets('a hidden title hides the counts with it', (tester) async {
    final stores = WeftStores.inMemory()
      ..settings.setString(WeftSettings.inboxTitleMode, 'hidden');
    await pump(tester, stores: stores);
    expect(find.textContaining('unread'), findsNothing);
    expect(find.byTooltip('More'), findsOneWidget);
  });

  testWidgets('search comes back on the way up, and only then', (tester) async {
    await pump(tester);
    final list = find.byType(CustomScrollView).first;
    // What a finger can reach: the field in the card, or the floating one.
    final search = find.bySemanticsLabel(en.inboxSearchAll).hitTestable();
    expect(search, findsOneWidget);

    await tester.drag(list, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(search, findsNothing);

    await tester.drag(list, const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(search, findsOneWidget);
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // At the top the card's own is back, and there is one, not two.
    await tester.drag(list, const Offset(0, 900));
    await tester.pumpAndSettle();
    expect(header, findsOneWidget);
    expect(search, findsOneWidget);
  });

  testWidgets('the sheet opened from it follows the theme, not the card', (
    tester,
  ) async {
    await pump(tester, size: const Size(700, 700));
    await tester.tap(find.byTooltip(en.commonAppearance));
    await tester.pumpAndSettle();
    final close = tester.widget<Icon>(
      find.descendant(
        of: find.byType(CloseButton),
        matching: find.byType(Icon),
      ),
    );
    expect(close.color, isNull);
  });

  testWidgets('a Mac shows the greeting over its list', (tester) async {
    await pump(tester, surface: WeftSurface.mac, size: const Size(1200, 800));
    expect(find.byType(InboxGreetingCard), findsOneWidget);
    expect(find.text('Good afternoon'), findsOneWidget);
  });
}
