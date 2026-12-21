import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/composer_formatting.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// The composer's selection handles stay with the selection.
///
/// The field is rebuilt on every change to its controller, a moved selection
/// included, and it used to hand [EditableText] a new `contextMenuBuilder`
/// closure each time. [EditableText] takes a new builder as a reason to throw
/// its selection overlay away and build another, so on a phone the handles
/// went missing after a long press, or were redrawn a line away from the
/// highlight, and a handle being dragged was replaced under the finger.
void main() {
  setUpAll(loadGoldenFonts);

  const german =
      'ah okay, dann hast du das schon erledigt. ich kümmere mich mal drum, '
      'dass da jemand vom wasserwerk kommt';
  const arabic =
      'حسناً، إذن أنهيت ذلك بالفعل. سأتولى الأمر وأتأكد من أن أحداً من '
      'شركة المياه سيأتي';

  final handleOverlays = find.byWidgetPredicate(
    (widget) => widget.runtimeType.toString() == '_SelectionHandleOverlay',
  );

  /// The painted handle inside one handle's full-screen overlay entry.
  Rect handleRect(WidgetTester tester, int index) => tester.getRect(
    find
        .descendant(
          of: handleOverlays.at(index),
          matching: find.byType(CustomPaint),
        )
        .last,
  );

  Future<EditableTextState> pumpComposer(
    WidgetTester tester, {
    required String text,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final stores = WeftStores.inMemory();
    stores.settings.setBool(WeftSettings.aiComposerButton, value: true);
    await pumpWeft(
      tester,
      const ChatView(chatId: 'merged:anna'),
      size: const Size(400, 800),
      variant: variant,
      stores: stores,
    );
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
    return tester.state<EditableTextState>(find.byType(EditableText));
  }

  Offset caret(EditableTextState field, int offset) {
    final box = field.renderEditable;
    return box.localToGlobal(
      box.getLocalRectForCaret(TextPosition(offset: offset)).center,
    );
  }

  /// Every handle is drawn at its end of the selection: beside the endpoint
  /// horizontally, and touching the endpoint's line vertically.
  void expectHandlesOnSelection(WidgetTester tester, EditableTextState field) {
    expect(field.selectionOverlay?.handlesAreVisible, isTrue);
    expect(handleOverlays, findsNWidgets(2));
    final box = field.renderEditable;
    final ends = box
        .getEndpointsForSelection(field.textEditingValue.selection)
        .map((point) => box.localToGlobal(point.point))
        .toList();
    final first = ends.first;
    final last = ends.last;
    final lineHeight = box.preferredLineHeight;
    for (final (index, end) in [(0, first), (1, last)]) {
      final rect = handleRect(tester, index);
      expect(
        (rect.center.dx - end.dx).abs(),
        lessThanOrEqualTo(rect.width),
        reason: 'handle $index is beside its end of the selection',
      );
      expect(
        rect.bottom,
        greaterThanOrEqualTo(end.dy - lineHeight),
        reason: 'handle $index is not above its line',
      );
      expect(
        rect.top,
        lessThanOrEqualTo(end.dy + 1),
        reason: 'handle $index is not on the line below',
      );
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final (name, text, variant) in [
      ('ltr', german, weftGoldenBaseline),
      (
        'rtl',
        arabic,
        const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
      ),
    ]) {
      testWidgets('handles follow the selection, ${platform.name} $name', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          final field = await pumpComposer(
            tester,
            text: text,
            variant: variant,
          );
          // A word on the first of several lines, as in the report: a long
          // press on Android, a double tap on iOS, where a long press only
          // moves the caret.
          if (platform == TargetPlatform.android) {
            await tester.longPressAt(caret(field, 4));
          } else {
            await tester.tapAt(caret(field, 4));
            await tester.pump(const Duration(milliseconds: 50));
            await tester.tapAt(caret(field, 4));
          }
          await tester.pumpAndSettle();
          expect(field.textEditingValue.selection.isCollapsed, isFalse);
          expectHandlesOnSelection(tester, field);

          // Drag the end handle down a few lines: the drag is the handle's
          // the whole way, and the handles are still there after it.
          final before = field.textEditingValue.selection;
          final handle = handleRect(tester, 1).center;
          final gesture = await tester.startGesture(handle);
          await tester.pump(const Duration(milliseconds: 50));
          final lineHeight = field.renderEditable.preferredLineHeight;
          for (var step = 1; step <= 10; step++) {
            await gesture.moveTo(
              handle + Offset(0, lineHeight * 3 * step / 10),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          await gesture.up();
          await tester.pumpAndSettle();
          final after = field.textEditingValue.selection;
          expect(after.start, before.start);
          expect(after.end, greaterThan(before.end));
          expectHandlesOnSelection(tester, field);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }

  testWidgets('the menu builder is one function, not a closure per build', (
    tester,
  ) async {
    final field = await pumpComposer(tester, text: german);
    final builder = field.widget.contextMenuBuilder;
    field.widget.controller.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 2,
    );
    await tester.pump();
    final rebuilt = tester.state<EditableTextState>(find.byType(EditableText));
    expect(identical(rebuilt.widget.contextMenuBuilder, builder), isTrue);
    expect(builder, same(composerContextMenu));
  });

  testWidgets('the first right-to-left letter keeps the same field', (
    tester,
  ) async {
    final field = await pumpComposer(tester, text: 'ok');
    await tester.enterText(find.byType(TextField), 'حسناً');
    await tester.pump();
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(field),
    );
  });
}
