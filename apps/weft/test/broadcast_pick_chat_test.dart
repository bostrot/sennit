import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/broadcast/broadcast_list_editor.dart';

import 'support/golden_harness.dart';

/// A place on a broadcast list whose chat came apart, and nobody knows into
/// which half it belongs.
void main() {
  setUpAll(loadGoldenFonts);

  for (final scale in const [1.0, 2.0]) {
    testWidgets('waits until the user picks a chat, at $scale', (tester) async {
      const first = '!konrad_wa_room:example.org';
      const second = '!sofia_tg_room:example.org';
      final list = BroadcastList(
        id: 'friends',
        name: 'Friends',
        members: const [
          BroadcastMember(
            name: 'Mimi',
            rooms: [first, second],
            undecided: true,
          ),
        ],
        updatedAt: DateTime.utc(2026, 12),
      );
      BroadcastList? saved;
      await pumpWeft(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(
              showBroadcastListEditor(
                context,
                list: list,
              ).then((list) => saved = list),
            ),
            child: const Text('open'),
          ),
        ),
        stores: WeftStores.inMemory(),
        size: const Size(390, 844),
        ownUserId: '@me:example.org',
        variant: WeftGoldenVariant(name: 'pick', textScale: scale),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final pick = find.text('Pick the right chat');
      await tester.ensureVisible(pick);
      await tester.pumpAndSettle();
      expect(find.text('Mimi'), findsOneWidget);

      await tester.tap(pick);
      await tester.pumpAndSettle();
      expect(find.textContaining('WhatsApp'), findsOneWidget);
      await tester.tap(find.textContaining('Telegram'));
      await tester.pumpAndSettle();
      expect(pick, findsNothing);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved!.members.single.rooms, [second]);
      expect(saved!.members.single.undecided, isFalse);
      expect(tester.takeException(), isNull);
    });
  }
}
