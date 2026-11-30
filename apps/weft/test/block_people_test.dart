import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/contact/block_flow.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/settings/blocked_people_screen.dart';
import 'package:weft/l10n/gen/app_l10n_en.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';

/// Blocking from the contact profile, the block list in settings, and what a
/// blocked person's messages look like in a group the user stays in.
void main() {
  Future<void> openGroup(WidgetTester tester, String title) async {
    final group = find.text(title);
    await tester.scrollUntilVisible(
      group,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(group);
    await tester.pumpAndSettle();
  }

  testWidgets('blocking a merged contact covers every account, offers the '
      'network block only where a bridge can, and lists them', (tester) async {
    final repository = DemoChatRepository();
    await pumpWeft(
      tester,
      const ContactProfileScreen(chatId: 'merged:anna'),
      size: const Size(412, 1400),
      repository: repository,
    );

    await openGroup(tester, 'Privacy & security');
    await tester.tap(find.byKey(const ValueKey('contact-block')));
    await tester.pumpAndSettle();

    expect(find.text('Block Anna Maven?'), findsOneWidget);
    expect(find.text('This blocks all their accounts:'), findsOneWidget);
    for (final network in ['WhatsApp', 'Signal', 'Telegram']) {
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('$network · '),
        ),
        findsOneWidget,
      );
    }
    expect(
      find.text('Also block on WhatsApp, Signal, Telegram'),
      findsOneWidget,
    );
    // Bridged ghosts only: nobody's admins to report them to.
    expect(find.byKey(const ValueKey('block-report')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('block-confirm')));
    await tester.pumpAndSettle();

    expect(repository.blocked, hasLength(3));
    expect(repository.blocked.every((p) => p.blockedOnNetwork), isTrue);
    final chats = await repository.watchChats().first;
    expect(chats.where((c) => c.id == 'merged:anna'), isEmpty);
  });

  testWidgets('the block list shows who is blocked and unblocks them', (
    tester,
  ) async {
    final repository = DemoChatRepository();
    final target = (await repository.blockTarget(
      '!konrad_wa_room:example.org',
    ))!;
    await repository.block(target, const BlockOptions(blockOnNetwork: true));

    await pumpWeft(
      tester,
      const BlockedPeopleScreen(),
      size: const Size(412, 900),
      repository: repository,
    );
    expect(find.text('Konrad Majewski'), findsOneWidget);
    expect(find.text('WhatsApp · also blocked there'), findsOneWidget);

    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('This also unblocks them on WhatsApp.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('unblock-confirm')));
    await tester.pumpAndSettle();

    expect(repository.blocked, isEmpty);
    expect(find.text('Nobody is blocked'), findsOneWidget);
    final chats = await repository.watchChats().first;
    expect(chats.any((c) => c.id == '!konrad_wa_room:example.org'), isTrue);
  });

  testWidgets('a blocked sender is folded in a group until tapped', (
    tester,
  ) async {
    await pumpWeft(
      tester,
      const ChatView(chatId: '!design_room:example.org'),
      size: const Size(412, 900),
      repository: _PeerBlocked(),
    );
    final folded = find.text('Message from blocked user');
    expect(folded, findsWidgets);
    final before = folded.evaluate().length;

    await tester.tap(folded.first);
    await tester.pumpAndSettle();
    expect(
      find.text('Message from blocked user').evaluate().length,
      before - 1,
    );
  });

  testWidgets('no Block action on a group', (tester) async {
    await pumpWeft(
      tester,
      const ContactProfileScreen(chatId: '!design_room:example.org'),
      size: const Size(412, 1400),
    );
    expect(find.byKey(const ValueKey('contact-group-privacy')), findsNothing);
  });

  test('the outcome message says what happened and nothing more', () {
    final l10n = AppL10nEn();
    expect(
      blockOutcomeMessage(l10n, 'Anna', const BlockOutcome()),
      'Anna is blocked',
    );
    expect(
      blockOutcomeMessage(
        l10n,
        'Anna',
        const BlockOutcome(
          blockedOnNetwork: [ChatNetwork.signal],
          networkRefused: [ChatNetwork.whatsapp],
          reportFailed: true,
        ),
      ),
      'Anna is blocked, also on Signal\n'
      'WhatsApp didn’t confirm the block. They’re hidden in Sennit.\n'
      'The report couldn’t be sent',
    );
  });

  testWidgets('the demo account can block, as store review expects', (
    tester,
  ) async {
    await pumpWeft(tester, const SizedBox(), size: const Size(100, 100));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SizedBox)),
    );
    expect(container.read(chatRepositoryProvider), isA<DemoChatRepository>());
    expect(container.read(personBlockerProvider), isNotNull);
  });
}

/// The demo, with everyone who writes in its groups blocked.
class _PeerBlocked extends DemoChatRepository {
  @override
  List<BlockedPerson> get blocked => const [
    BlockedPerson(userId: '@peer:example.org', network: ChatNetwork.matrix),
  ];
}
