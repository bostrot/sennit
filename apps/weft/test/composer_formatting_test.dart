import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// The SDK's own renderer, which is what turns the composer's text into the
// formatted body that is sent.
// ignore: implementation_imports
import 'package:matrix/src/utils/markdown.dart' as sdk_markdown;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/shortcuts.dart';
import 'package:weft/features/chat/composer_formatting.dart';
import 'package:weft_design/weft_design.dart' show spoilerFallbackText;
import 'package:weft_richtext/weft_richtext.dart';

TextEditingValue _select(String text, String selected) {
  final at = text.indexOf(selected);
  return TextEditingValue(
    text: text,
    selection: TextSelection(
      baseOffset: at,
      extentOffset: at + selected.length,
    ),
  );
}

String _selectedText(TextEditingValue value) =>
    value.selection.textInside(value.text);

void main() {
  group('applyComposerFormat', () {
    test('wraps the selection in each format\'s markers', () {
      final value = _select('the end is near', 'end');
      expect(
        {
          for (final format in ComposerFormat.values)
            format: applyComposerFormat(value, format).text,
        },
        {
          ComposerFormat.bold: 'the **end** is near',
          ComposerFormat.italic: 'the *end* is near',
          ComposerFormat.strikethrough: 'the ~~end~~ is near',
          ComposerFormat.code: 'the `end` is near',
          ComposerFormat.spoiler: 'the ||end|| is near',
        },
      );
    });

    test('keeps the words selected, so the same command takes it off', () {
      final once = applyComposerFormat(
        _select('the end is near', 'end'),
        ComposerFormat.spoiler,
      );
      expect(_selectedText(once), 'end');
      final twice = applyComposerFormat(once, ComposerFormat.spoiler);
      expect(twice.text, 'the end is near');
      expect(_selectedText(twice), 'end');
    });

    test('unwraps a selection that includes the markers', () {
      final value = applyComposerFormat(
        _select('a **b** c', '**b**'),
        ComposerFormat.bold,
      );
      expect(value.text, 'a b c');
    });

    test('italic does not take one star off a bold word', () {
      final value = applyComposerFormat(
        _select('a **b** c', 'b'),
        ComposerFormat.italic,
      );
      expect(value.text, 'a ***b*** c');
    });

    test('leaves whitespace at the ends outside the markers', () {
      final value = applyComposerFormat(
        _select('say  it  now', '  it  '),
        ComposerFormat.bold,
      );
      expect(value.text, 'say  **it**  now');
    });

    test('formats each line of a selection over several', () {
      final value = applyComposerFormat(
        _select('one\n\ntwo', 'one\n\ntwo'),
        ComposerFormat.spoiler,
      );
      expect(value.text, '||one||\n\n||two||');
    });

    test('with nothing selected, puts the markers at the caret', () {
      final value = applyComposerFormat(
        const TextEditingValue(
          text: 'ab',
          selection: TextSelection.collapsed(offset: 1),
        ),
        ComposerFormat.spoiler,
      );
      expect(value.text, 'a||||b');
      expect(value.selection, const TextSelection.collapsed(offset: 3));
    });

    test('escapes a bar inside a spoiler, and code with a backtick', () {
      expect(
        applyComposerFormat(
          _select('x a|b y', 'a|b'),
          ComposerFormat.spoiler,
        ).text,
        r'x ||a\|b|| y',
      );
      expect(
        applyComposerFormat(
          _select('x a`b y', 'a`b'),
          ComposerFormat.code,
        ).text,
        'x `` a`b `` y',
      );
    });
  });

  group('what is sent', () {
    String render(String text) => sdk_markdown.markdown(text);

    test('a spoiler becomes the Matrix spoiler span', () {
      final text = applyComposerFormat(
        _select('the cat did it', 'the cat'),
        ComposerFormat.spoiler,
      ).text;
      expect(render(text), contains('<span data-mx-spoiler="">the cat</span>'));
    });

    test('a bar inside the spoiler stays in it, not in a reason', () {
      final text = applyComposerFormat(
        _select('x a|b y', 'a|b'),
        ComposerFormat.spoiler,
      ).text;
      final document = parseFormattedBody(render(text), text);
      expect(spoilerTexts(document), ['a|b']);
    });

    test('the plain body keeps the secret out, and editing brings it back', () {
      const typed = '**Who:** ||the cat|| did it, in the ||kitchen||';
      final content = withSpoilerFallback({
        'msgtype': 'm.text',
        'body': typed,
        'format': 'org.matrix.custom.html',
        'formatted_body': render(typed),
      });
      expect(content['body'], '**Who:** [Spoiler] did it, in the [Spoiler]');
      expect(
        editableMessageText(
          body: content['body']! as String,
          formattedBody: content['formatted_body']! as String,
        ),
        typed,
      );
    });

    test('the inbox and the reply chip use the same placeholder', () {
      // weft_design cannot import weft_richtext, so the two hold one string
      // each; the inbox swaps the one for the reader's word.
      expect(spoilerFallbackText, spoilerFallback);
    });
  });

  group('menu and keys', () {
    Future<TextEditingController> pumpField(WidgetTester tester) async {
      final controller = TextEditingController(text: 'the end is near');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          home: Scaffold(
            body: Shortcuts(
              shortcuts: composerFormatShortcuts(useMetaKey: false),
              child: Actions(
                actions: {
                  FormatComposerIntent: CallbackAction<FormatComposerIntent>(
                    onInvoke: (intent) {
                      controller.value = applyComposerFormat(
                        controller.value,
                        intent.format,
                      );
                      return null;
                    },
                  ),
                },
                child: Builder(
                  builder: (context) => TextField(
                    controller: controller,
                    autofocus: true,
                    contextMenuBuilder: (context, state) => composerContextMenu(
                      context,
                      state,
                      onFormat: (format) => controller.value =
                          applyComposerFormat(controller.value, format),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return controller;
    }

    testWidgets('the selection menu offers the formats', (tester) async {
      final controller = await pumpField(tester);
      controller.selection = const TextSelection(
        baseOffset: 4,
        extentOffset: 7,
      );
      final state = tester.state<EditableTextState>(find.byType(EditableText));
      state.showToolbar();
      await tester.pumpAndSettle();

      // A phone's toolbar has room for a few items and folds the rest
      // behind its overflow button.
      expect(find.text('Copy'), findsOneWidget);
      if (find.text('Spoiler').evaluate().isEmpty) {
        await tester.tap(find.byTooltip('More'));
        await tester.pumpAndSettle();
      }
      expect(find.text('Spoiler'), findsOneWidget);

      await tester.tap(find.text('Spoiler'));
      await tester.pumpAndSettle();
      expect(controller.text, 'the ||end|| is near');
    });

    testWidgets('no formats without a selection', (tester) async {
      final controller = await pumpField(tester);
      controller.selection = const TextSelection.collapsed(offset: 3);
      tester.state<EditableTextState>(find.byType(EditableText)).showToolbar();
      await tester.pumpAndSettle();
      expect(find.text('Spoiler'), findsNothing);
    });

    testWidgets('Ctrl+Shift+H marks a spoiler, Ctrl+B bold', (tester) async {
      final controller = await pumpField(tester);
      controller.selection = const TextSelection(
        baseOffset: 4,
        extentOffset: 7,
      );
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(controller.text, 'the ||**end**|| is near');
    });

    test('the shortcut sheet lists every format', () {
      final l10n = lookupAppL10n(const Locale('en'));
      final described = weftKeyBindings(
        l10n,
        useMetaKey: true,
      ).map((b) => b.description);
      for (final format in ComposerFormat.values) {
        expect(described, contains(format.label(l10n)));
      }
    });
  });
}
