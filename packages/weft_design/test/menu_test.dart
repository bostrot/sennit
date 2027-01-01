import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// The menus every screen uses: which shape they open in, what stands apart,
/// and that a finger, a keyboard and a screen reader all get through them.
void main() {
  String? chosen;
  setUp(() => chosen = null);

  List<WeftMenuGroup<String>> entries(int count) => [
    [
      const WeftMenuEntry(
        value: 'gone',
        label: 'Delete',
        icon: Icons.delete_outline_rounded,
        destructive: true,
      ),
      for (var i = 1; i < count; i++)
        WeftMenuEntry(
          value: 'e$i',
          label: 'Entry $i',
          icon: Icons.star_outline_rounded,
          count: i == 1 ? 3 : 0,
          semanticsLabel: i == 1 ? 'Entry 1, 3 waiting' : null,
        ),
    ],
    [],
  ];

  Future<void> open(
    WidgetTester tester, {
    int count = 4,
    Size size = const Size(360, 740),
    WeftSurface surface = WeftSurface.touch,
    WeftDesign design = WeftDesign.now,
    TextDirection direction = TextDirection.ltr,
    double textScale = 1,
    bool reduceMotion = false,
    bool settle = true,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(
          surface: surface,
          design: design,
          reduceMotion: reduceMotion,
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: Directionality(textDirection: direction, child: child!),
        ),
        home: Scaffold(
          body: Align(
            alignment: AlignmentDirectional.topEnd,
            child: WeftMenuButton<String>(
              tooltip: 'More',
              groups: (_) => entries(count),
              onSelected: (value) => chosen = value,
            ),
          ),
        ),
      ),
    );
    // The theme of the last scene fades into this one's.
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More'));
    settle ? await tester.pumpAndSettle() : await tester.pump();
  }

  final sheet = find.byType(BottomSheet);

  testWidgets('a short menu is a popup, a long one on a phone a sheet', (
    tester,
  ) async {
    await open(tester, count: kWeftMenuPopupMost);
    expect(sheet, findsNothing);
    expect(find.byType(WeftMenuItem<String>), findsNWidgets(6));
    // Under its button, which stays in view.
    expect(
      tester.getTopLeft(find.byType(WeftMenuItem<String>).first).dy,
      greaterThan(tester.getBottomLeft(find.byTooltip('More')).dy),
    );
    await tester.tap(find.text('Entry 2'));
    await tester.pumpAndSettle();
    expect(chosen, 'e2');

    await open(tester, count: kWeftMenuPopupMost + 1);
    expect(sheet, findsOneWidget);
    await tester.tap(find.text('Entry 3'));
    await tester.pumpAndSettle();
    expect(chosen, 'e3');
  });

  testWidgets('a second line is read in a popup too', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: Scaffold(
          body: WeftMenuButton<int>(
            tooltip: 'More',
            groups: (_) => const [
              [WeftMenuEntry(value: 0, label: 'Small', detail: 'Sends fast')],
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.text('Sends fast'), findsOneWidget);
  });

  testWidgets('a tablet and a pointer keep the popup', (tester) async {
    await open(tester, count: 9, size: const Size(1000, 800));
    expect(sheet, findsNothing);
    await tester.tapAt(const Offset(10, 700));
    await tester.pumpAndSettle();
    await open(
      tester,
      count: 9,
      size: const Size(400, 700),
      surface: WeftSurface.mac,
    );
    expect(sheet, findsNothing);
    expect(
      tester.getSize(find.byType(WeftMenuItem<String>).first).height,
      lessThan(36),
    );
  });

  testWidgets('what deletes is last, wherever it was listed', (tester) async {
    for (final count in [4, 9]) {
      await open(tester, count: count);
      expect(
        tester.getTopLeft(find.text('Delete')).dy,
        greaterThan(tester.getTopLeft(find.text('Entry ${count - 1}')).dy + 48),
      );
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(chosen, 'gone');
    }
  });

  for (final design in WeftDesign.values) {
    for (final direction in TextDirection.values) {
      testWidgets('${design.id}, ${direction.name}: large text and targets', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        for (final (count, scale) in [(4, 1.0), (4, 2.0), (9, 1.0), (9, 2.0)]) {
          await open(
            tester,
            count: count,
            design: design,
            direction: direction,
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          // The count is in the name, and read once.
          expect(find.bySemanticsLabel('Entry 1, 3 waiting'), findsOneWidget);
          Navigator.of(tester.element(find.text('Entry 1'))).pop();
          await tester.pumpAndSettle();
        }
        semantics.dispose();
      });
    }
  }

  testWidgets('arrows, Enter and Escape', (tester) async {
    await open(tester, size: const Size(800, 600), surface: WeftSurface.mac);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chosen, 'e2');

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Entry 1'), findsNothing);
  });

  testWidgets('less motion: it is there at once', (tester) async {
    for (final count in [4, 9]) {
      await open(tester, count: count, reduceMotion: true, settle: false);
      await tester.pump();
      final at = tester.getRect(find.text('Entry 1'));
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getRect(find.text('Entry 1')), at);
      Navigator.of(tester.element(find.text('Entry 1'))).pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets("Material's own menus get the look from the theme", (
    tester,
  ) async {
    for (final design in WeftDesign.values) {
      final theme = WeftTheme.build(design: design);
      final corners = BorderRadius.all(
        theme.extension<WeftDesignTokens>()!.menu.radius,
      );
      for (final shape in [
        theme.popupMenuTheme.shape,
        theme.menuTheme.style!.shape!.resolve({}),
        theme.dropdownMenuTheme.menuStyle!.shape!.resolve({}),
      ]) {
        expect((shape! as RoundedRectangleBorder).borderRadius, corners);
      }
    }
  });
}
