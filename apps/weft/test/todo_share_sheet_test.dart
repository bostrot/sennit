import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/intents.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/share_opener.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/formatted_text_sender.dart';
import 'package:weft/features/share/share_target_sheet.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/features/todo/todo_share_sheet.dart';
import 'package:weft/services/todo/todo_order.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart' show FormattedText;

import 'support/golden_harness.dart';
import 'support/todo_fixtures.dart';

class _Repository extends TodoChatRepository implements FormattedTextSender {
  _Repository(super.inner);

  final sent = <(String, FormattedText)>[];

  @override
  Future<void> sendFormatted(
    String chatId,
    FormattedText text, {
    ChatNetwork? via,
  }) async => sent.add((chatId, text));
}

/// Sharing to-dos from the list: what is shown is what goes out, and only
/// where and when the user says.
void main() {
  setUpAll(loadGoldenFonts);
  final en = lookupAppL10n(const Locale('en'));

  Future<_Repository> open(
    WidgetTester tester, {
    TodoSystemShare? systemShare,
    WeftGoldenVariant variant = weftGoldenBaseline,
    Size size = const Size(393, 1000),
    ShareOpener opener = showShareTargetSheet,
  }) async {
    final stores = todoStores();
    addTearDown(stores.dispose);
    final demo = DemoChatRepository();
    addTearDown(demo.dispose);
    final repository = _Repository(demo);
    await pumpWeft(
      tester,
      const TodoScreen(),
      shareOpener: opener,
      todoSystemShare: systemShare,
      size: size,
      variant: variant,
      stores: stores,
      repository: repository,
    );
    return repository;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// Through the pencil of [title] to the preview.
  Future<void> share(WidgetTester tester, String id) async {
    final row = find.byKey(ValueKey('todo-row-$id'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tap(
      tester,
      find.descendant(of: row, matching: find.byIcon(Icons.edit_outlined)),
    );
    await tap(tester, find.byKey(const ValueKey('todo-share')));
  }

  void writeTodoOrder(WidgetTester tester, TodoOrder order) {
    final container = ProviderScope.containerOf(
      tester.element(find.byType(TodoScreen)),
    );
    container
        .read(storesProvider)
        .settings
        .setString(TodoSettings.order, order.name);
    container.read(settingsRevisionProvider.notifier).bump();
  }

  String preview(WidgetTester tester) => tester
      .widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('todo-share-preview')),
          matching: find.byType(Text),
        ),
      )
      .data!;

  testWidgets('goes to the chat chosen, as shown, after the last tap', (
    tester,
  ) async {
    final repository = await open(tester);
    await share(tester, 'library');
    final shown = preview(tester);
    expect(shown, startsWith('☐ Return the library books (by '));
    expect(shown, isNot(contains('Theo')));

    await tap(tester, find.byKey(const ValueKey('todo-share-chat')));
    await tap(tester, find.widgetWithText(ListTile, 'Choir').last);
    expect(repository.sent, isEmpty);
    // The words stand in the field, not quoted over it a second time.
    expect(find.text(en.shareQuotedText(shown)), findsNothing);

    await tap(
      tester,
      find.widgetWithText(FilledButton, en.shareSendToOne('Choir')),
    );
    final (chat, message) = repository.sent.single;
    expect(chat, '!choir:example.org');
    expect(message.body, shown);
    // Sent, so the preview is gone too.
    expect(find.byType(TodoShareSheet), findsNothing);
  });

  testWidgets('what was just typed is kept and shared', (tester) async {
    await open(tester);
    final row = find.byKey(const ValueKey('todo-row-bulbs'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tap(
      tester,
      find.descendant(of: row, matching: find.byIcon(Icons.edit_outlined)),
    );
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'Buy four light bulbs',
    );
    await tap(tester, find.byKey(const ValueKey('todo-share')));
    expect(preview(tester), '☐ Buy four light bulbs');
  });

  testWidgets('several go as one message with a line each', (tester) async {
    await open(tester);
    await share(tester, 'bulbs');
    expect(find.byKey(const ValueKey('todo-share-from-chat')), findsNothing);

    await tap(tester, find.byKey(const ValueKey('todo-share-add')));
    expect(find.byKey(const ValueKey('todo-share-attic')), findsNothing);
    await tap(tester, find.byKey(const ValueKey('todo-share-all')));
    await tap(tester, find.byKey(const ValueKey('todo-share-attic')));
    expect(
      preview(tester),
      '${en.todoSendHeading}\n☐ Buy light bulbs\n☐ Clear out the attic',
    );

    // The title stays when the list is scrolled.
    expect(
      tester.getTopLeft(find.text(en.todoSendTitle)).dy,
      greaterThanOrEqualTo(tester.getTopLeft(find.byType(TodoShareSheet)).dy),
    );

    // One the assistant took from a chat says so.
    await tap(tester, find.byKey(const ValueKey('todo-share-songs')));
    expect(find.byKey(const ValueKey('todo-share-from-chat')), findsOneWidget);
  });

  testWidgets('lists them in the order of the list, and holds it', (
    tester,
  ) async {
    await open(tester);
    List<String> listed() => [
      for (final box in tester.widgetList<CheckboxListTile>(
        find.byType(CheckboxListTile),
      ))
        (box.title! as Text).data!,
    ];
    final list = ProviderScope.containerOf(
      tester.element(find.byType(TodoScreen)),
    ).read(todoListProvider.notifier)..place('bulbs', '999');
    writeTodoOrder(tester, TodoOrder.mine);
    await tester.pumpAndSettle();
    await share(tester, 'attic');
    await tap(tester, find.byKey(const ValueKey('todo-share-add')));
    final before = listed();
    expect(before.take(2), ['Clear out the attic', 'Buy light bulbs']);

    // As device sync would, while the boxes are being ticked.
    list.place('bulbs', '000000000000001');
    await tester.pumpAndSettle();
    expect(listed(), before);
  });

  testWidgets('with nothing ticked there is nothing to send', (tester) async {
    await open(tester);
    await share(tester, 'bulbs');
    await tap(tester, find.byKey(const ValueKey('todo-share-add')));
    await tap(tester, find.byKey(const ValueKey('todo-share-bulbs')));
    expect(find.byKey(const ValueKey('todo-share-preview')), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('todo-share-chat')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('back from the chats keeps what was ticked', (tester) async {
    final asked = <SharedPayload>[];
    await open(
      tester,
      opener: (_, payload) async {
        asked.add(payload);
        return false;
      },
    );
    await share(tester, 'bulbs');
    await tap(tester, find.byKey(const ValueKey('todo-share-add')));
    await tap(tester, find.byKey(const ValueKey('todo-share-voucher')));
    await tap(tester, find.byKey(const ValueKey('todo-share-chat')));
    expect(asked.single.text, preview(tester));
    expect(preview(tester), contains('climbing voucher'));
  });

  testWidgets('another app gets the same text', (tester) async {
    final shared = <String>[];
    await open(
      tester,
      systemShare: (text, origin) async {
        expect(origin, isNotNull);
        shared.add(text);
        return true;
      },
    );
    await share(tester, 'bulbs');
    await tap(tester, find.text(en.todoSendOtherApp));
    expect(shared, ['☐ Buy light bulbs']);
    expect(find.byType(TodoShareSheet), findsNothing);
  });

  testWidgets(
    'without a system share sheet it can be copied',
    (tester) async {
      final copied = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') copied.add(call.arguments);
          return null;
        },
      );
      await open(tester);
      await share(tester, 'bulbs');
      await tap(tester, find.text(en.commonCopy));
      expect(copied, [
        {'text': '☐ Buy light bulbs'},
      ]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  for (final locale in AppL10n.supportedLocales) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('fits a small phone, $locale at $scale', (tester) async {
        await open(
          tester,
          size: const Size(320, 640),
          variant: WeftGoldenVariant(
            name: 'small',
            locale: locale,
            textScale: scale,
          ),
        );
        await share(tester, 'songs');
        await tap(tester, find.byKey(const ValueKey('todo-share-add')));
        await tap(tester, find.byKey(const ValueKey('todo-share-all')));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
