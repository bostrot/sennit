import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/auth/matrix_server_sheet.dart';
import 'package:weft_design/weft_design.dart';

/// Who can read bridged chats is said wherever a server is picked: about us
/// on the community server, and about the user's own server everywhere else.
void main() {
  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: weftLocalizationsDelegates,
      theme: WeftTheme.build(),
      home: Scaffold(body: child),
    ),
  );

  test('only accounts on the community server count as on it', () {
    expect(isCommunityServerUser('@ana:matrix.aachen.dev'), isTrue);
    expect(isCommunityServerUser('@ana:Matrix.Aachen.Dev'), isTrue);
    expect(isCommunityServerUser('@ana:matrix.org'), isFalse);
    expect(
      isCommunityServerUser('@ana:evil-matrix.aachen.dev.example'),
      isFalse,
    );
    expect(isCommunityServerUser(null), isFalse);
  });

  testWidgets('the community note says it is us and links the policy', (
    tester,
  ) async {
    await pump(tester, const BridgePrivacyNote(community: true));
    expect(find.textContaining('that’s us'), findsOneWidget);
    expect(find.textContaining('could technically read them'), findsOneWidget);
    expect(find.text('Learn more'), findsOneWidget);
    expect(find.text('Media on the Sennit community server'), findsOneWidget);
    expect(find.textContaining('kept for 30 days'), findsOneWidget);
  });

  testWidgets('the own-server note speaks of your server, without a link', (
    tester,
  ) async {
    await pump(tester, const BridgePrivacyNote(community: false));
    expect(find.textContaining('whoever runs your server'), findsOneWidget);
    expect(find.text('Learn more'), findsNothing);
    expect(find.textContaining('kept for 30 days'), findsNothing);
  });

  testWidgets('the Matrix server sheet carries both notes', (tester) async {
    await pump(tester, const MatrixServerSheet());
    expect(
      find.byWidgetPredicate((w) => w is BridgePrivacyNote && w.community),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate((w) => w is BridgePrivacyNote && !w.community),
      findsOneWidget,
    );
  });
}
