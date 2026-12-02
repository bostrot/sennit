import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// Tab reaches a text field one of two ways: as a key event, which Flutter's
/// own shortcuts turn into a focus move, or — in the iPhone build on a Mac —
/// as a `\t` typed into the field. Both have to end on the next field with
/// nothing typed.
void main() {
  final keyboards = TargetPlatformVariant(const {
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  });

  late List<FocusNode> nodes;
  late List<TextEditingController> controllers;

  Future<void> pumpFields(WidgetTester tester, {int maxLines = 1}) async {
    nodes = List.generate(3, (_) => FocusNode());
    controllers = List.generate(3, (_) => TextEditingController());
    addTearDown(() {
      for (final node in nodes) {
        node.dispose();
      }
      for (final controller in controllers) {
        controller.dispose();
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (var i = 0; i < 3; i++)
                TextField(
                  focusNode: nodes[i],
                  controller: controllers[i],
                  inputFormatters: const [TabMovesFocusFormatter()],
                  maxLines: i == 1 ? maxLines : 1,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> focusField(WidgetTester tester, int index) async {
    await tester.tap(find.byType(TextField).at(index));
    await tester.pump();
  }

  /// What the platform sends when it types [typed] over the selection.
  void typeAsText(WidgetTester tester, int index, String typed) {
    final value = controllers[index].value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(selection.start, selection.end, typed);
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(
          offset: selection.start + typed.length,
        ),
      ),
    );
  }

  testWidgets('Tab and Shift+Tab key events move between fields', (
    tester,
  ) async {
    await pumpFields(tester);
    await focusField(tester, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(nodes[1].hasFocus, isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(nodes[0].hasFocus, isTrue);
    expect(controllers.map((c) => c.text), everyElement(isEmpty));
  }, variant: keyboards);

  testWidgets('a tab typed as text moves on instead', (tester) async {
    await pumpFields(tester);
    await focusField(tester, 0);
    tester.testTextInput.enterText('anna');
    await tester.pump();

    typeAsText(tester, 0, '\t');
    await tester.pump();

    expect(controllers[0].text, 'anna');
    expect(nodes[1].hasFocus, isTrue);
  }, variant: keyboards);

  testWidgets('with Shift held it moves back', (tester) async {
    await pumpFields(tester);
    await focusField(tester, 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    typeAsText(tester, 2, '\t');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    expect(controllers[2].text, isEmpty);
    expect(nodes[1].hasFocus, isTrue);
  }, variant: keyboards);

  testWidgets('a multi-line field moves on too', (tester) async {
    await pumpFields(tester, maxLines: 5);
    await focusField(tester, 1);

    typeAsText(tester, 1, '\t');
    await tester.pump();

    expect(controllers[1].text, isEmpty);
    expect(nodes[2].hasFocus, isTrue);
  }, variant: keyboards);

  testWidgets('a tab whose key event was seen is dropped, not acted on twice', (
    tester,
  ) async {
    await pumpFields(tester);
    await focusField(tester, 0);

    // The key event has already moved focus to the second field; the text
    // the platform sends after it must not move it to the third.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(nodes[1].hasFocus, isTrue);
    typeAsText(tester, 1, '\t');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(controllers[1].text, isEmpty);
    expect(nodes[1].hasFocus, isTrue);
  }, variant: keyboards);

  testWidgets('pasted tab-separated text is kept', (tester) async {
    await pumpFields(tester);
    await focusField(tester, 0);

    typeAsText(tester, 0, 'a\tb');
    await tester.pump();

    expect(controllers[0].text, 'a\tb');
    expect(nodes[0].hasFocus, isTrue);
  });
}
