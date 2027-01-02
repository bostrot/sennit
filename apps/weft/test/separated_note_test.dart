import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/merge_actions.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/single_chat.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/separated_note.dart';
import 'package:weft/features/merge/merge_screen.dart';
import 'package:weft/services/account/account_deletion.dart';
import 'package:weft/services/contacts/separated_chats.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';

/// What the user reads about chats that are on their own again, and what the
/// preview of a merge shows of an account whose name anybody could have chosen.
void main() {
  const account = '@miasample:elsewhere.example';
  const chat = SeparatedChat(
    id: account,
    from: '@signal_1:example.org',
    name: 'Mia Sample',
  );

  group('the note', () {
    late WeftStores stores;
    late DemoChatRepository repository;
    setUp(() {
      stores = WeftStores.inMemory();
      repository = DemoChatRepository();
      for (final (id, network) in const [
        (account, ChatNetwork.matrix),
        ('@signal_1:example.org', ChatNetwork.signal),
      ]) {
        repository.identityGraph.upsertHandle(
          NetworkHandle(
            id: id,
            network: network,
            remoteId: id,
            matrixUserId: id,
            displayName: 'Mia Sample',
          ),
        );
      }
    });

    Future<void> pump(WidgetTester tester) => pumpWeft(
      tester,
      const InboxShell(),
      repository: repository,
      stores: stores,
    );

    testWidgets('names the chat with its address, until it is closed', (
      tester,
    ) async {
      SeparatedChats(stores.settings).add(const [chat]);
      await pump(tester);
      expect(find.text('1 chat is separate again'), findsOneWidget);
      expect(find.textContaining('Mia Sample ('), findsOneWidget);
      expect(find.textContaining(account), findsOneWidget);
      expect(find.textContaining('broadcast lists'), findsOneWidget);

      await tester.tap(find.byKey(SeparatedNote.closeKey));
      await tester.pumpAndSettle();
      expect(find.byKey(SeparatedNote.closeKey), findsNothing);
      expect(SeparatedChats(stores.settings).all, isEmpty);
    });

    testWidgets('leads to the merged chats', (tester) async {
      SeparatedChats(stores.settings).add(const [chat]);
      await pump(tester);
      await tester.tap(find.byKey(SeparatedNote.showKey));
      await tester.pumpAndSettle();
      expect(find.byType(MergeScreen), findsOneWidget);
    });

    testWidgets('says nothing once the user merged them again', (tester) async {
      SeparatedChats(stores.settings).add(const [chat]);
      repository.identityGraph.merge(account, '@signal_1:example.org');
      await pump(tester);
      expect(find.byKey(SeparatedNote.closeKey), findsNothing);
    });
  });

  testWidgets('the preview shows the full address of an ordinary account', (
    tester,
  ) async {
    const long =
        '@a.rather.long.account.name.for.mia.sample:chat.elsewhere.example';
    const signal = '@signal_0a1b2c3d:example.org';
    final repository = DemoChatRepository();
    for (final (id, network) in const [
      (long, ChatNetwork.matrix),
      (signal, ChatNetwork.signal),
    ]) {
      repository.identityGraph.upsertHandle(
        NetworkHandle(
          id: id,
          network: network,
          remoteId: id,
          matrixUserId: id,
          displayName: 'Mia Sample',
        ),
      );
    }
    MergeSide side(String id) {
      final handle = repository.identityGraph.handleFor(id)!;
      return MergeSide(
        handle: handle,
        title: 'Mia Sample',
        networks: [handle.network],
      );
    }

    await tester.binding.setSurfaceSize(const Size(480, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          ownUserIdProvider.overrideWithValue('@me:example.org'),
        ],
        child: MaterialApp(
          supportedLocales: AppL10n.supportedLocales,
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => openMergeSheet(
                  context,
                  anchor: side(signal),
                  other: side(long),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final shown = find.textContaining('\u2066$long\u2069');
    expect(shown, findsOneWidget);
    expect(
      tester
          .renderObject<RenderParagraph>(
            find.descendant(of: shown, matching: find.byType(RichText)),
          )
          .didExceedMaxLines,
      isFalse,
    );
    // Nor is it said to be the same person: only the name is alike.
    expect(find.textContaining('Anyone can use this name.'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(RegExp.escape(long))), findsOneWidget);
  });

  test('which accounts show their address', () {
    String? shown(String id, ChatNetwork network, {String? matrix}) =>
        addressToShow(
          NetworkHandle(
            id: id,
            network: network,
            remoteId: id,
            matrixUserId: matrix ?? id,
          ),
          ownId: '@me:example.org',
        );
    const posing = '@whatsapp_4915100012345:elsewhere.example';
    const friend = '@mia:example.org';
    expect(shown(posing, ChatNetwork.whatsapp), posing);
    expect(shown(friend, ChatNetwork.matrix), friend);
    expect(
      shown('@whatsapp_4915100012345:example.org', ChatNetwork.whatsapp),
      isNull,
    );
    expect(
      shown(
        'sms:+4915100012345',
        ChatNetwork.sms,
        matrix: '@sms_+4915100012345:local',
      ),
      isNull,
    );
  });
}
