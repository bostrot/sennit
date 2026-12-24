import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// The toolbar search field's clear button: a 13pt glyph at the end of a 24pt
/// field. It used to be hittable on the glyph alone and named in English
/// whatever the app's language; these hold the target and the name.
void main() {
  Widget field(
    TextEditingController controller, {
    Brightness brightness = Brightness.light,
    double textScale = 1,
    String clearLabel = 'Suche löschen',
    List<String>? changes,
  }) => MaterialApp(
    theme: WeftTheme.build(brightness: brightness, surface: WeftSurface.mac),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: Center(
          child: MacSearchField(
            controller: controller,
            clearLabel: clearLabel,
            onChanged: changes?.add,
            width: 120,
            focusedWidth: 180,
          ),
        ),
      ),
    ),
  );

  Finder clearButton(String label) => find.bySemanticsLabel(label);

  testWidgets('shows no clear button while the field is empty', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(field(controller));

    expect(find.byIcon(Icons.cancel_rounded), findsNothing);
  });

  testWidgets('grows with its text, and only when the text needs it', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'anna');
    addTearDown(controller.dispose);

    await tester.pumpWidget(field(controller));
    expect(
      tester.getSize(find.byType(MacSearchField)).height,
      MacMetrics.fieldHeight,
    );

    // The largest step of the app's own text size setting.
    await tester.pumpWidget(field(controller, textScale: 1.6));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(MacSearchField)).height,
      greaterThanOrEqualTo(tester.getSize(find.byType(EditableText)).height),
    );
    expect(
      tester.getSize(find.byType(EditableText)).height,
      greaterThan(MacMetrics.fieldHeight),
    );
  });

  testWidgets('names the clear button with the label it is given', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final controller = TextEditingController(text: 'anna');
    addTearDown(controller.dispose);
    await tester.pumpWidget(field(controller));

    expect(clearButton('Suche löschen'), findsOneWidget);
    expect(find.bySemanticsLabel('Clear search'), findsNothing);
    expect(find.byTooltip('Suche löschen'), findsOneWidget);
    handle.dispose();
  });

  for (final focused in [false, true]) {
    testWidgets('the clear target is the full field height '
        '(${focused ? 'focused' : 'unfocused'})', (tester) async {
      final handle = tester.ensureSemantics();
      final controller = TextEditingController(text: 'anna');
      addTearDown(controller.dispose);
      await tester.pumpWidget(field(controller));
      if (focused) {
        await tester.tap(find.byType(TextField));
        await tester.pumpAndSettle();
      }

      final target = tester.getRect(find.byType(WeftTapTarget));
      expect(target.height, MacMetrics.fieldHeight);
      expect(target.width, greaterThanOrEqualTo(MacMetrics.fieldHeight));
      // The node a screen reader and the UI walk measure, not just the box.
      final node = tester.getSemantics(clearButton('Suche löschen'));
      expect(node.rect.height, greaterThanOrEqualTo(MacMetrics.fieldHeight));
      expect(node.rect.width, greaterThanOrEqualTo(MacMetrics.fieldHeight));
      // The glyph is drawn as before.
      expect(tester.getSize(find.byIcon(Icons.cancel_rounded)).width, 13);
      handle.dispose();
    });
  }

  testWidgets('a click near the glyph, not on it, clears the field', (
    tester,
  ) async {
    final changes = <String>[];
    final controller = TextEditingController(text: 'anna');
    addTearDown(controller.dispose);
    await tester.pumpWidget(field(controller, changes: changes));

    // Inside the target, outside the 13pt glyph: this missed before.
    final target = tester.getRect(find.byType(WeftTapTarget));
    await tester.tapAt(target.topLeft + const Offset(2, 2));
    await tester.pump();

    expect(controller.text, isEmpty);
    expect(changes, ['']);
    expect(find.byIcon(Icons.cancel_rounded), findsNothing);
  });

  testWidgets('focusing the field does not move what is inside it', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'anna');
    addTearDown(controller.dispose);
    await tester.pumpWidget(field(controller));
    // Measured from the field's own corner: the field widens on focus.
    Offset glyph() =>
        tester.getTopLeft(find.byIcon(Icons.search_rounded)) -
        tester.getTopLeft(find.byType(MacSearchField));
    final before = glyph();

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();

    expect(glyph(), before);
  });

  for (final (brightness, scale) in [
    (Brightness.dark, 1.0),
    (Brightness.light, 2.0),
  ]) {
    testWidgets('lays out in $brightness at ${scale}x text', (tester) async {
      final controller = TextEditingController(text: 'a longer query');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        field(controller, brightness: brightness, textScale: scale),
      );
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(clearButton('Suche löschen'), findsOneWidget);
    });
  }

  testWidgets('the clear button appears as soon as something is typed', (
    tester,
  ) async {
    // The app's toolbar passes no `onChanged` and does not rebuild on its own,
    // so the field has to notice the text itself.
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(field(controller));

    await tester.enterText(find.byType(TextField), 'anna');
    await tester.pump();

    expect(find.byIcon(Icons.cancel_rounded), findsOneWidget);
  });

  group('Escape', () {
    testWidgets('empties a field that has text, and keeps it focused', (
      tester,
    ) async {
      final changes = <String>[];
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(field(controller, changes: changes));
      await tester.enterText(find.byType(TextField), 'anna');
      await tester.pump();
      changes.clear();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(controller.text, isEmpty);
      expect(changes, ['']);
      expect(find.byIcon(Icons.cancel_rounded), findsNothing);
      final editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.focusNode.hasFocus, isTrue);
    });

    testWidgets('leaves an empty field', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(field(controller));
      await tester.tap(find.byType(TextField));
      await tester.pump();
      final focus = tester
          .widget<EditableText>(find.byType(EditableText))
          .focusNode;
      expect(focus.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(focus.hasFocus, isFalse);
    });

    testWidgets('is left to the input method while it is composing', (
      tester,
    ) async {
      // Escape mid-composition (pinyin, kana) cancels the composition; taking
      // it for the field would throw away everything typed before it too.
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(field(controller));
      await tester.tap(find.byType(TextField));
      await tester.pump();
      controller.value = const TextEditingValue(
        text: 'anna ni',
        selection: TextSelection.collapsed(offset: 7),
        composing: TextRange(start: 5, end: 7),
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(controller.text, 'anna ni');
    });
  });
}
