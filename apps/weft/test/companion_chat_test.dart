import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/shortcuts.dart';
import 'package:weft/app/sennit_web_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_composer.dart';
import 'package:weft/features/chat/chat_search.dart';
import 'package:weft/features/chat/jump_to_latest_button.dart';
import 'package:weft/features/chat/link_preview_card.dart';
import 'package:weft/features/chat/message_bubble.dart';
import 'package:weft/features/chat/reply_chip.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/companion/companion_messages.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_prompt.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart'
    show kSettingPrefixesExcludedFromBackup;
import 'package:weft_sync/weft_sync.dart';

import 'support/companion_fixtures.dart';

final DateTime _start = DateTime.utc(2026, 12, 18, 17);

CompanionMessage _m(
  String id,
  String text, {
  bool ai = false,
  int minutes = 0,
  CompanionMessageKind kind = CompanionMessageKind.text,
  String? replyTo,
}) => CompanionMessage(
  id: id,
  fromCompanion: ai,
  text: text,
  at: _start.add(Duration(minutes: minutes)),
  kind: kind,
  replyTo: replyTo,
);

/// The companion's chat, built from a normal chat's parts.
void main() {
  final en = lookupAppL10n(const Locale('en'));

  WeftStores storesWith(List<CompanionMessage> messages) {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    storeCompanionConversation(stores, messages);
    return stores;
  }

  Finder bubble(String text) => find.ancestor(
    of: find.text(text, findRichText: true),
    matching: find.byType(MessageBubble),
  );

  Future<void> menuFor(WidgetTester tester, String text) async {
    await tester.longPress(find.text(text, findRichText: true).last);
    await tester.pumpAndSettle();
  }

  group('the adapter', () {
    final adapter = CompanionMessageAdapter();
    final said = [
      _m('a', 'Hi, I’m Robin', ai: true, kind: CompanionMessageKind.intro),
      _m('b', 'It was **good**', minutes: 1),
      _m('c', 'Nice', ai: true, minutes: 2, replyTo: 'b'),
    ];

    test('newest first, each on its side, in the device’s time', () {
      final messages = adapter.adapt(said, name: 'Robin', you: 'You');
      expect([for (final m in messages) m.eventId], ['c', 'b', 'a']);
      expect([for (final m in messages) m.isOwn], [false, true, false]);
      expect(
        [for (final m in messages) m.senderName],
        ['Robin', 'You', 'Robin'],
      );
      expect(messages.first.timestamp.isUtc, isFalse);
      expect(messages.first.timestamp, said.last.at.toLocal());
      expect(messages.first.replyToEventId, 'b');
    });

    test('markdown is formatted, plain text is left alone', () {
      final messages = adapter.adapt(
        [
          _m('b', 'It was **good**'),
          _m('d', 'He said "5 < 6 & \$5"\nand left'),
        ],
        name: 'Robin',
        you: 'You',
      );
      expect(messages.last.formattedBody, contains('<strong>good</strong>'));
      expect(messages.first.formattedBody, isNull);
    });

    test('no id is a Matrix id, and no network is named', () {
      for (final m in adapter.adapt(said, name: 'Robin', you: 'You')) {
        for (final id in [m.eventId, m.roomId, m.senderId]) {
          expect(id, isNot(startsWith('!')));
          expect(id, isNot(startsWith(r'$')));
          expect(id, isNot(startsWith('@')));
        }
        expect(m.network, ChatNetwork.unknown);
      }
    });

    test('an unchanged message is not converted again; a rename is', () {
      final first = adapter.adapt(said, name: 'Robin', you: 'You');
      final again = adapter.adapt(
        [...said, _m('d', 'New', minutes: 3)],
        name: 'Robin',
        you: 'You',
      );
      expect(again[1], same(first[0]));
      final renamed = adapter.adapt(said, name: 'Bob', you: 'You');
      expect(renamed.first.senderName, 'Bob');
    });
  });

  testWidgets('own bubbles on the right and only as wide as their words', (
    tester,
  ) async {
    await CompanionScene.open(
      tester,
      size: const Size(400, 800),
      stores: storesWith([
        _m('a', 'How are you?', ai: true),
        _m('b', 'OK', minutes: 1),
      ]),
    );
    final own = tester.getRect(find.text('OK', findRichText: true));
    final theirs = tester.getRect(
      find.text('How are you?', findRichText: true),
    );
    expect(own.left, greaterThan(200));
    expect(theirs.left, lessThan(60));
    expect(find.byType(DayDivider), findsOneWidget);
    // The parts are the normal chat's.
    expect(find.byType(ChatComposer), findsOneWidget);
    expect(find.byType(MessageBubble), findsNWidgets(2));
  });

  testWidgets('says it is an AI, and offers nothing of a network', (
    tester,
  ) async {
    await CompanionScene.open(
      tester,
      stores: storesWith([
        _m('a', 'See https://example.org on Friday at 5pm', ai: true),
      ]),
    );
    expect(find.text(en.companionAiLabel), findsOneWidget);
    expect(find.text(en.companionBannerRemote('Robin')), findsOneWidget);
    expect(find.text(en.companionAiBadge), findsOneWidget);
    expect(find.byTooltip(en.companionSettingsTitle), findsOneWidget);

    expect(find.byIcon(Icons.call_rounded), findsNothing);
    expect(find.byTooltip(en.attachSheetTitle), findsNothing);
    expect(find.byTooltip(en.chatRecordVoice), findsNothing);
    expect(find.byIcon(Icons.done_rounded), findsNothing);
    expect(find.byIcon(Icons.done_all_rounded), findsNothing);
    expect(find.byType(LinkPreviewCard), findsNothing);
  });

  testWidgets('the menu holds what works on this device only', (tester) async {
    await CompanionScene.open(
      tester,
      size: const Size(400, 900),
      stores: storesWith([_m('a', 'Hello there', ai: true)]),
    );
    await menuFor(tester, 'Hello there');
    for (final label in [
      en.messageActionReply,
      en.messageActionCopy,
      en.messageActionSelectText,
      en.commonDelete,
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    for (final label in [
      en.messageActionForward,
      en.messageActionSave,
      en.messageActionRemind,
      en.messageActionTranslate,
      en.messageActionHideForMe,
      en.messageActionMarkUnreadFrom,
      en.messageActionSendToHomeAssistant,
      en.messageActionEdit,
    ]) {
      expect(find.text(label), findsNothing, reason: label);
    }
    expect(find.byTooltip(en.messageActionMoreReactions), findsNothing);
  });

  testWidgets('the same few actions on a right click', (tester) async {
    await CompanionScene.open(
      tester,
      surface: WeftSurface.mac,
      size: const Size(900, 800),
      stores: storesWith([_m('a', 'Hello there', ai: true)]),
    );
    await tester.tapAt(
      tester.getCenter(find.text('Hello there', findRichText: true)),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is PopupMenuItem), findsNWidgets(4));
    expect(find.text(en.messageActionForward), findsNothing);
  });

  testWidgets('copy puts the words on the clipboard', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await CompanionScene.open(
      tester,
      size: const Size(400, 900),
      stores: storesWith([_m('a', 'Hello there', ai: true)]),
    );
    await menuFor(tester, 'Hello there');
    await tester.tap(find.text(en.messageActionCopy));
    await tester.pumpAndSettle();
    expect(copied, 'Hello there');
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a reply quotes its message, on screen and for the model', (
    tester,
  ) async {
    final scene = await CompanionScene.open(
      tester,
      size: const Size(400, 900),
      stores: storesWith([
        _m('a', 'Do you like the sea?', ai: true),
        _m('b', 'Or the mountains?', ai: true, minutes: 1),
      ]),
    );
    await menuFor(tester, 'Do you like the sea?');
    await tester.tap(find.text(en.messageActionReply));
    await tester.pumpAndSettle();
    await scene.say('Very much');
    expect(find.byType(ReplyChip), findsOneWidget);

    final asked = scene.model.conversations.single;
    expect(asked.last.replyTo, 'a');
    expect(
      companionTurns(asked, maxMessages: 40, maxChars: 4000).last['content'],
      '> Do you like the sea?\n\nVery much',
    );
    await scene.answer(companionSaid('Good'));
    await scene.shown();

    // The quoted message gone, the reply stays.
    await scene.service.deleteMessage('a');
    await tester.pumpAndSettle();
    expect(bubble('Very much'), findsOneWidget);
    expect(
      companionTurns(
        scene.service.snapshot.conversation,
        maxMessages: 40,
        maxChars: 4000,
      )[1]['content'],
      'Very much',
    );
  });

  testWidgets('delete asks first and says what stays; the introduction '
      'cannot go', (tester) async {
    final stores = storesWith([
      _m('i', 'x', ai: true, kind: CompanionMessageKind.intro),
      _m('a', 'Forget this', minutes: 1),
      _m('b', 'Fine', ai: true, minutes: 2),
    ]);
    await CompanionScene.open(
      tester,
      size: const Size(400, 900),
      stores: stores,
    );
    await menuFor(tester, en.companionIntro('Robin'));
    expect(find.text(en.commonDelete), findsNothing);
    await tester.tapAt(const Offset(200, 20));
    await tester.pumpAndSettle();

    await menuFor(tester, 'Forget this');
    await tester.tap(find.text(en.commonDelete));
    await tester.pumpAndSettle();
    expect(find.text(en.companionDeleteMessageBody('Robin')), findsOneWidget);
    expect(find.text(en.messageActionDeleteBody), findsNothing);
    await tester.tap(find.text(en.commonDelete).last);
    await tester.pumpAndSettle();
    expect(bubble('Forget this'), findsNothing);
    expect(
      '${stores.settings.getJson(kCompanionConversationKey)}',
      isNot(contains('Forget this')),
    );
  });

  testWidgets('deleting the question ends the wait and drops its answer', (
    tester,
  ) async {
    final scene = await CompanionScene.open(tester);
    await scene.say('Never mind');
    expect(find.byType(WeftTypingBubble), findsOneWidget);
    await scene.service.deleteMessage(
      scene.service.snapshot.conversation.last.id,
    );
    await tester.pump();
    expect(find.byType(WeftTypingBubble), findsNothing);
    await scene.answer(companionSaid('Too late'));
    expect(scene.service.snapshot.conversation, isEmpty);
  });

  testWidgets('search finds a message and marks it', (tester) async {
    await CompanionScene.open(
      tester,
      size: const Size(400, 900),
      stores: storesWith([
        _m('a', 'The garden is green', ai: true),
        _m('b', 'And the house?', minutes: 1),
      ]),
    );
    await tester.tap(find.byTooltip(en.chatSearch));
    await tester.pump();
    await tester.enterText(
      find.descendant(
        of: find.byType(ChatSearchBar),
        matching: find.byType(TextField),
      ),
      'garden',
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(
      tester.widget<MessageBubble>(bubble('The garden is green')).highlighted,
      isTrue,
    );
    expect(
      tester.widget<MessageBubble>(bubble('And the house?')).highlighted,
      isFalse,
    );
  });

  testWidgets('a shortcut for "this chat" never names it to the server', (
    tester,
  ) async {
    await CompanionScene.open(tester);
    final handle = ProviderScope.containerOf(
      tester.element(find.byType(ChatComposer)),
    ).read(composerHandleProvider);
    expect(handle.isRegistered, isTrue);
    expect(handle.isAvailable, isTrue);
    expect(handle.chatId, isNull);
  });

  testWidgets('what was typed and not sent is there again', (tester) async {
    final scene = await CompanionScene.open(tester);
    await tester.enterText(CompanionScene.field, 'Half a thou');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(scene.stores.settings.getString(kCompanionDraftKey), 'Half a thou');
    await scene.reopen();
    expect(
      tester.widget<TextField>(CompanionScene.field).controller!.text,
      'Half a thou',
    );
    await scene.say('Half a thought');
    expect(scene.stores.settings.getString(kCompanionDraftKey), isNull);
  });

  testWidgets('nothing said here reaches the chats, the index or a key that '
      'syncs', (tester) async {
    final stores = storesWith([_m('a', 'Hello there', ai: true)]);
    Map<String, String> settings() => {
      for (final row in stores.db.raw.select('SELECT key, value FROM settings'))
        row['key'] as String: row['value'] as String,
    };
    final before = settings();
    final scene = await CompanionScene.open(
      tester,
      size: const Size(400, 900),
      stores: stores,
    );
    await menuFor(tester, 'Hello there');
    await tester.tap(find.text(en.messageActionReply));
    await tester.pumpAndSettle();
    await scene.say('My secret, see https://example.org, call +49 30 1234567');
    await scene.answer(companionSaid('Safe with me on Friday at 17:00'));
    await scene.shown();
    await tester.enterText(CompanionScene.field, 'Another secret');
    await tester.pump(const Duration(seconds: 2));
    await scene.service.deleteMessage('a');
    await tester.pumpAndSettle();

    expect(scene.repository.touched, isEmpty);
    final after = settings();
    final changed = {
      for (final key in {...before.keys, ...after.keys})
        if (before[key] != after[key]) key,
    };
    expect(changed, isNotEmpty);
    for (final key in changed) {
      expect(key, startsWith(kCompanionPrefix));
    }
    // Every table but the settings is as empty as it was.
    final tables = [
      for (final row in stores.db.raw.select(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      ))
        row['name'] as String,
    ];
    for (final table in tables) {
      final rows = stores.db.raw.select('SELECT * FROM "$table"');
      if (table == 'settings') continue;
      expect('$rows', isNot(contains('secret')), reason: table);
    }
  });

  test('neither a backup, nor sync, nor Sennit Web takes it along', () {
    final stores = storesWith([_m('a', 'Hello there', ai: true)]);
    const keys = [
      kCompanionEnabledKey,
      kCompanionSettingsKey,
      kCompanionConversationKey,
      kCompanionMemoryKey,
      kCompanionDraftKey,
      kCompanionReadKey,
      kCompanionDeletedKey,
    ];
    for (final key in keys) {
      expect(key, startsWith(kCompanionPrefix));
      expect(SyncPolicy.syncsSetting(key), isFalse, reason: key);
    }
    // The archive's own test is in `weft_store`; here, that it is this prefix.
    expect(kSettingPrefixesExcludedFromBackup, contains(kCompanionPrefix));
    stores.settings.setString('appearance.theme_mode', 'dark');
    expect(SennitWebController.sennitWebSettings(stores).keys, [
      'appearance.theme_mode',
    ]);
  });

  testWidgets('a conversation from before the update is all there', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    // As 1.0.45 wrote it.
    stores.settings.setJson(kCompanionConversationKey, {
      'messages': [
        {
          'id': 'a',
          'ai': true,
          'text': 'Hi',
          'at': _start.millisecondsSinceEpoch,
          'kind': 'intro',
        },
        {
          'id': 'b',
          'ai': false,
          'text': 'Old question',
          'at': _start.millisecondsSinceEpoch + 60000,
        },
        {
          'id': 'c',
          'ai': true,
          'text': '',
          'at': _start.millisecondsSinceEpoch + 60000,
          'kind': 'crisisResources',
        },
        {
          'id': 'd',
          'ai': true,
          'text': 'Old answer',
          'at': _start.millisecondsSinceEpoch + 120000,
          'reach_out': true,
        },
      ],
    });
    final scene = await CompanionScene.open(
      tester,
      size: const Size(500, 1400),
      stores: stores,
    );
    expect(bubble('Old question'), findsOneWidget);
    expect(bubble('Old answer'), findsOneWidget);
    expect(find.byType(CrisisResourcesCard), findsOneWidget);
    expect(find.byType(MessageBubble), findsNWidgets(3));
    await scene.say('New');
    expect(scene.model.conversations.single, hasLength(5));
  });

  testWidgets('an error offers another try, which answers', (tester) async {
    final scene = await CompanionScene.open(tester);
    await scene.say('Hi');
    await scene.answer((answer: null, failure: CompanionFailure.unreachable));
    expect(find.text(en.companionFailed), findsOneWidget);
    await tester.tap(find.text(en.commonRetry));
    await tester.pump();
    await scene.answer(companionSaid('Hello!'), request: 1);
    await scene.shown();
    expect(bubble('Hello!'), findsOneWidget);
    expect(find.text(en.companionFailed), findsNothing);
  });

  testWidgets('the longest conversation opens at its end and builds only '
      'what shows', (tester) async {
    await CompanionScene.open(
      tester,
      size: const Size(400, 800),
      stores: storesWith([
        for (var i = 0; i < kCompanionMaxMessages; i++)
          _m('m$i', 'Line $i', ai: i.isOdd, minutes: i),
      ]),
    );
    expect(bubble('Line ${kCompanionMaxMessages - 1}'), findsOneWidget);
    expect(find.byType(MessageBubble).evaluate().length, lessThan(60));
    expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(find.byType(JumpToLatestButton), findsOneWidget);
    expect(
      tester
          .widget<JumpToLatestButton>(find.byType(JumpToLatestButton))
          .visible
          .value,
      isTrue,
    );
  });

  testWidgets('Return sends on a Mac, where the bar and the column are a '
      'chat’s', (tester) async {
    final scene = await CompanionScene.open(
      tester,
      surface: WeftSurface.mac,
      size: const Size(1200, 800),
    );
    expect(find.byType(MacToolbar), findsOneWidget);
    await tester.enterText(CompanionScene.field, 'Hi');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(scene.model.conversations.single.single.text, 'Hi');
  });

  // Both themes, right to left, and text at twice its size.
  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    for (final (locale, scale) in const [
      (Locale('en'), 1.0),
      (Locale('ar'), 1.0),
      (Locale('de'), 2.0),
      (Locale('ar'), 2.0),
    ]) {
      testWidgets('${mode.name}, $locale at ${scale}x', (tester) async {
        final l10n = lookupAppL10n(locale);
        final scene = await CompanionScene.open(
          tester,
          mode: mode,
          locale: locale,
          textScale: scale,
          size: const Size(360, 780),
          stores: storesWith([
            _m('a', 'Peer', ai: true),
            _m('b', 'Mine', minutes: 1),
          ]),
        );
        expect(tester.takeException(), isNull);
        final rtl = locale.languageCode == 'ar';
        final own = tester.getCenter(find.text('Mine', findRichText: true)).dx;
        final peer = tester.getCenter(find.text('Peer', findRichText: true)).dx;
        expect(own, rtl ? lessThan(peer) : greaterThan(peer));

        // The words stand out from their bubble in this theme.
        final context = tester.element(bubble('Mine'));
        final palette = context.palette;
        expect(
          _contrast(palette.ownBubbleText, palette.ownBubble),
          greaterThan(4.5),
        );

        await scene.say('Hi');
        expect(find.byType(WeftTypingBubble), findsOneWidget);
        await scene.answer((
          answer: null,
          failure: CompanionFailure.unreachable,
        ));
        expect(find.text(l10n.companionFailed), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}

double _contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance(), b.computeLuminance());
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}
