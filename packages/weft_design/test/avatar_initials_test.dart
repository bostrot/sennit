import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

/// What the avatar draws when there is no picture.
void main() {
  Future<String> initials(WidgetTester tester, String label) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: Center(child: WeftAvatar(label: label)),
      ),
    );
    return tester
        .widget<Text>(
          find.descendant(
            of: find.byType(WeftAvatar),
            matching: find.byType(Text),
          ),
        )
        .data!;
  }

  testWidgets('a first and a last name give two initials', (tester) async {
    expect(await initials(tester, 'Anna Maven'), 'AM');
  });

  testWidgets('an emoji after a name is not drawn as an initial', (
    tester,
  ) async {
    // A Matrix display name of "liphis 💕" drew "L💕", which read as a
    // sticker Sennit had put on the picture.
    expect(await initials(tester, 'liphis 💕'), 'L');
    expect(await initials(tester, '🌻 Anna Maven'), 'AM');
  });

  testWidgets('a name of only emoji still draws something', (tester) async {
    expect(await initials(tester, '💕'), '💕');
  });
}
