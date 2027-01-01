// Finding a chat by typing the phone number of the person it is with, in
// every place that picks a chat by typing. All numbers here are invented.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/merge_actions.dart';
import 'package:weft/app/phone_search.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/search_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat_picker/chat_picker.dart';
import 'package:weft/features/inbox/new_chat_sheet.dart';
import 'package:weft/features/merge/merge_screen.dart';
import 'package:weft/features/search/search_screen.dart';
import 'package:weft/features/share/share_target_sheet.dart';
import 'package:weft/services/contacts/device_contacts.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_search/weft_search.dart';
import 'package:weft_store/weft_store.dart';

import 'support/recording_repository.dart';

NetworkHandle _handle(
  String id,
  ChatNetwork network,
  String remoteId, {
  String? phoneE164,
}) => NetworkHandle(
  id: id,
  network: network,
  remoteId: remoteId,
  matrixUserId: '@${network.id}_$id:example.org',
  roomId: '!$id',
  displayName: id,
  // As the repository states it for a chat the bridge filed.
  phoneE164: phoneE164 ?? phoneFromRemoteId(network, remoteId),
);

Chat _chat(
  String id,
  String title,
  List<(String, ChatNetwork)> legs, {
  String? contactId,
  bool isGroup = false,
}) => Chat(
  id: id,
  title: title,
  contactId: contactId,
  isGroup: isGroup,
  sources: [
    for (final (room, network) in legs)
      ChatSource(roomId: room, network: network),
  ],
  activityAt: DateTime(2026, 12, 20),
);

class _Repository extends RecordingChatRepository {
  _Repository(DemoChatRepository super.inner, this.graph, this.chats);

  final IdentityGraph graph;
  final List<Chat> chats;

  /// The numbers bridges were asked to start a chat with.
  final List<String> started = [];

  @override
  List<ChatNetwork> get availableNetworks => const [ChatNetwork.whatsapp];

  @override
  Future<bool> startBridgeChat(ChatNetwork network, String identifier) async {
    started.add(identifier);
    return true;
  }

  @override
  IdentityGraph get identityGraph => graph;

  @override
  Stream<List<Chat>> watchChats() => Stream.value(chats);
}

class _Embeddings implements EmbeddingProvider {
  final List<String> asked = [];

  @override
  String get modelId => 'test';

  @override
  int get dimensions => 4;

  @override
  Future<List<Int8List>> embed(List<String> texts) async {
    asked.addAll(texts);
    return const [];
  }

  @override
  void dispose() {}
}

const _mia = '\u2066+4915112345678\u2069';

void main() {
  late DemoChatRepository demo;
  late WeftStores stores;
  late IdentityGraph graph;
  late List<Chat> chats;
  late _Repository repository;

  setUp(() {
    demo = DemoChatRepository(uploadTick: Duration.zero);
    stores = WeftStores.inMemory();
    stores.settings.setString(WeftSettings.defaultCountryCode, '49');
    graph = IdentityGraph(
      handles: [
        _handle('mia_wa', ChatNetwork.whatsapp, '4915112345678'),
        _handle('mia_tg', ChatNetwork.telegram, '700100200'),
        _handle('noah', ChatNetwork.sms, '+4917098765432'),
        _handle('lena', ChatNetwork.signal, 'ab12cd34'),
      ],
    )..merge('mia_wa', 'mia_tg');
    chats = [
      _chat('merged:mia', 'Mia Beispiel', [
        ('!mia_wa', ChatNetwork.whatsapp),
        ('!mia_tg', ChatNetwork.telegram),
      ], contactId: graph.contactIdOf('mia_wa')),
      _chat('!noah', 'Noah Muster', [
        ('!noah', ChatNetwork.sms),
      ], contactId: graph.contactIdOf('noah')),
      _chat('!lena', 'Lena Probe', [
        ('!lena', ChatNetwork.signal),
      ], contactId: graph.contactIdOf('lena')),
      _chat('!group', 'Party 2025', [
        ('!mia_wa_group', ChatNetwork.whatsapp),
      ], isGroup: true),
    ];
  });
  tearDown(() {
    demo.dispose();
    stores.dispose();
  });

  void allowContacts() => stores.settings
    ..setBool(WeftSettings.useDeviceContactNames, value: true)
    ..setJson(kContactNamesCacheKey, {
      '4916055566677': 'Lena Probe',
      '016055566677': 'Lena Probe',
      '4915799988877': 'Olga Neumann',
    });

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    Locale? locale,
    EmbeddingProvider? embeddings,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mergeStarterProvider.overrideWithValue(openMergeSheet),
          chatRepositoryProvider.overrideWithValue(
            repository = _Repository(demo, graph, chats),
          ),
          storesProvider.overrideWithValue(stores),
          mediaHeadersProvider.overrideWithValue(null),
          if (embeddings != null)
            embeddingProviderProvider.overrideWithValue(embeddings),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          locale: locale,
          theme: WeftTheme.build(),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField).first, query);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  group('search', () {
    testWidgets('finds a merged contact once, by every way to write the '
        'number, and shows it', (tester) async {
      await pump(tester, const SearchScreen());
      for (final query in [
        '+49 151 12345678',
        '0049 151-12345678',
        '(0151) 12345678',
        '0151 1234',
      ]) {
        await type(tester, query);
        expect(find.text('Mia Beispiel'), findsOneWidget, reason: query);
        expect(find.text(_mia), findsOneWidget, reason: query);
        expect(find.text('Noah Muster'), findsNothing, reason: query);
      }
    });

    testWidgets('says the number aloud', (tester) async {
      final handle = tester.ensureSemantics();
      await pump(tester, const SearchScreen());
      await type(tester, '0151 1234');
      expect(
        find.bySemanticsLabel(RegExp('Mia Beispiel.*4915112345678')),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('leaves text with digits to the names and messages', (
      tester,
    ) async {
      await pump(tester, const SearchScreen());
      await type(tester, '2025');
      expect(find.text('Party 2025'), findsOneWidget);
      expect(find.text('Mia Beispiel'), findsNothing);
      await type(tester, '12');
      expect(find.text('Mia Beispiel'), findsNothing);
    });

    testWidgets('knows no numbers of an address book it was not given', (
      tester,
    ) async {
      await pump(tester, const SearchScreen());
      await type(tester, '0160 555');
      expect(find.text('Lena Probe'), findsNothing);
    });

    testWidgets('names the address book as the source of a number', (
      tester,
    ) async {
      allowContacts();
      await pump(tester, const SearchScreen());
      await type(tester, '0160 555');
      expect(find.text('Lena Probe'), findsOneWidget);
      expect(
        find.text('\u2066+4916055566677\u2069 · From your address book'),
        findsOneWidget,
      );
    });

    testWidgets('never hands a number to the search by meaning', (
      tester,
    ) async {
      final embeddings = _Embeddings();
      await pump(tester, const SearchScreen(), embeddings: embeddings);
      await type(tester, '0151');
      await type(tester, '+49 151 12345678');
      expect(embeddings.asked, isEmpty);
      await type(tester, 'roof');
      expect(embeddings.asked, ['roof']);
    });

    testWidgets('works right to left', (tester) async {
      await pump(tester, const SearchScreen(), locale: const Locale('ar'));
      await type(tester, '٠١٥١ ١٢٣٤');
      expect(find.text(_mia), findsOneWidget);
    });
  });

  testWidgets('the share sheet finds a chat by number', (tester) async {
    await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showSendToManySheet(context),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await type(tester, '0151 1234');
    expect(find.text('Mia Beispiel'), findsOneWidget);
    expect(find.text(_mia), findsOneWidget);
    expect(find.text('Noah Muster'), findsNothing);
  });

  testWidgets('New chat finds chats and address book people by number', (
    tester,
  ) async {
    allowContacts();
    await pump(tester, const NewChatScreen());
    await type(tester, '0170 98765');
    expect(find.text('Noah Muster'), findsOneWidget);
    expect(find.text('Mia Beispiel'), findsNothing);
    expect(find.text('Olga Neumann'), findsNothing);

    await type(tester, '0157 999');
    expect(find.text('Olga Neumann'), findsOneWidget);
    expect(find.text('\u2066+4915799988877\u2069'), findsOneWidget);
    expect(find.text('Noah Muster'), findsNothing);
  });

  testWidgets('New chat never invents the country of a saved number', (
    tester,
  ) async {
    stores.settings
      ..setString(WeftSettings.defaultCountryCode, '')
      ..setBool(WeftSettings.useDeviceContactNames, value: true)
      ..setJson(kContactNamesCacheKey, {
        '+4915799988877': 'Olga Neumann',
        '2025550123': 'Pia Okafor',
      });
    await pump(tester, const NewChatScreen());
    for (final name in ['Olga Neumann', 'Pia Okafor']) {
      await type(tester, name);
      await tester.tap(find.widgetWithText(ListTile, name));
      await tester.pump();
    }
    expect(repository.started, ['+4915799988877', '2025550123']);
    await tester.pumpAndSettle();
  });

  testWidgets('the chat picker finds a named chat by number', (tester) async {
    await pump(tester, const ChatPicker(title: 'Pick'));
    await type(tester, '0151 1234');
    expect(find.byType(CheckboxListTile), findsOneWidget);
    expect(find.textContaining(_mia), findsOneWidget);
  });

  testWidgets('the merge picker finds an account by number', (tester) async {
    final l10n = lookupAppL10n(const Locale('en'));
    await pump(tester, const MergeScreen());
    await tester.tap(find.byTooltip(l10n.mergeTwoChats));
    await tester.pumpAndSettle();
    await type(tester, '0170 98765');
    final rows = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(ListTile),
    );
    expect(rows, findsOneWidget);
    expect(
      find.descendant(of: rows, matching: find.text('Noah Muster')),
      findsOneWidget,
    );
  });

  group('the numbers of a chat', () {
    PhoneIndex index({
      List<Chat>? of,
      Map<String, String> book = const {},
      String? region = '49',
      String? device,
    }) => buildPhoneIndex(
      chats: of ?? chats,
      handles: graph.handles,
      contactIdOf: (handle) => graph.contactIdOf(handle.id),
      addressBook: book,
      region: region,
      deviceRegion: device,
    );

    test('only come from ids that are numbers', () {
      expect(
        handlePhone(
          _handle(
            'uuid',
            ChatNetwork.signal,
            '1234567a-89ab-1cde-8f01-abcdefabcdef',
            phoneE164: '+1234567891801',
          ),
        ),
        isNull,
      );
      expect(
        handlePhone(
          _handle(
            'account',
            ChatNetwork.telegram,
            '71234567890',
            phoneE164: '+71234567890',
          ),
        ),
        isNull,
      );
      expect(
        handlePhone(
          _handle(
            'lid',
            ChatNetwork.whatsapp,
            'lid-123456789012',
            phoneE164: '+123456789012',
          ),
        ),
        isNull,
      );
    });

    test('are left alone in a group', () {
      final group = _chat('!g', 'Trip', [
        ('!mia_wa', ChatNetwork.whatsapp),
      ], isGroup: true);
      expect(index(of: [group]).search('0151 1234'), isEmpty);
    });

    test('include a title that is a number', () {
      final chat = _chat('!t', '+49 171 5550000', [('!t', ChatNetwork.signal)]);
      expect(index(of: [chat]).search('0171 555').keys, ['!t']);
    });

    test('do not come from the address book by a first name alone', () {
      final chat = _chat('!l', 'Lena', [('!l', ChatNetwork.signal)]);
      final found = index(
        of: [chat],
        book: {'4916055566677': 'Lena'},
      ).search('0160 555');
      expect(found, isEmpty);
    });

    test('are read in the country of most people when none is set', () {
      final found = index(region: null, device: '1').search('0151 1234');
      expect(found.keys, ['merged:mia']);
    });
  });
}
