import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/person_memory_providers.dart';
import 'package:weft/services/ai/auto_reply_service.dart';
import 'package:weft/services/ai/person_memory.dart';
import 'package:weft/services/ai/smart_replies.dart';
import 'package:weft/services/ai/writing_style.dart';
import 'package:weft_ai/testing.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

/// What is learned keeps the rooms it was learned from, and a suggestion for
/// a chat is written only from what came out of the rooms that chat has now.
void main() {
  final day = DateTime(2026, 12, 20, 12);

  NetworkHandle handle(String name, ChatNetwork network) => NetworkHandle(
    id: 'h_$name',
    network: network,
    remoteId: name,
    matrixUserId: '@$name:example.org',
    roomId: '!$name:example.org',
    displayName: name,
  );

  IdentityGraph graph() => IdentityGraph(
    handles: [
      handle('nora', ChatNetwork.whatsapp),
      handle('nora2', ChatNetwork.telegram),
      handle('omar', ChatNetwork.signal),
    ],
  );

  /// The chat of the contact that [names] were merged into.
  Chat direct(IdentityGraph graph, List<String> names) => Chat(
    id: names.length == 1
        ? '!${names.single}:example.org'
        : 'merged:${graph.contactIdOf('h_${names.first}')}',
    title: 'Nora',
    contactId: graph.contactIdOf('h_${names.first}'),
    sources: [
      for (final name in names)
        ChatSource(roomId: '!$name:example.org', network: ChatNetwork.whatsapp),
    ],
  );

  const hikers = Chat(
    id: '!hikers:example.org',
    title: 'Hikers',
    isGroup: true,
    sources: [
      ChatSource(roomId: '!hikers:example.org', network: ChatNetwork.whatsapp),
    ],
  );

  WeftMessage said(String who, String room, {String body = 'Hi', int at = 0}) =>
      WeftMessage(
        eventId: '\$$who$room$at',
        roomId: room,
        network: ChatNetwork.whatsapp,
        senderId: '@$who:example.org',
        senderName: who == 'nora' ? 'Nora' : who,
        timestamp: day.add(Duration(minutes: at)),
        kind: MessageKind.text,
        isOwn: who == 'me',
        body: body,
      );

  /// [update] learned in [chat], from what was read in [read].
  MemoryBook learn(
    MemoryBook book,
    IdentityGraph graph,
    Chat chat,
    MemoryUpdate update, {
    List<String>? read,
    DateTime? at,
  }) {
    final people = memoryPeopleFor(graph, chat, [
      if (chat.isGroup)
        for (final who in ['nora', 'omar']) said(who, chat.id),
    ]);
    final keys = chat.isGroup ? chatMemoryKeys(chat) : people.single.keys;
    final rooms = chat.roomIds.toSet();
    return book
        .applyLearning(
          update,
          chatKeys: keys,
          ownStyleKeys: chatMemoryKeys(chat),
          people: people,
          numbered: book.numberedFacts(keys, people, rooms: rooms),
          rooms: rooms,
          read: read == null
              ? null
              : {for (final name in read) '!$name:example.org'},
          now: at ?? day,
        )
        .book;
  }

  MemoryUpdate fact(String text, {String? about}) =>
      MemoryUpdate(adds: [MemoryAddition(text, about: about)]);

  /// What the model is sent for a suggestion in [chat].
  Future<String> suggested(
    MemoryBook book,
    IdentityGraph graph,
    Chat chat,
  ) async {
    final client = FakeLlmClient.answering('{"replies":["a","b"]}');
    await suggestSmartReplies(
      baseUrl: 'https://api.example.org/v1',
      model: 'm',
      chatTitle: chat.title,
      transcript: const ['Nora: Hi?'],
      memory: aiMemoryFrom(book, chat, memoryPeopleFor(graph, chat, const [])),
      client: client,
    );
    return jsonEncode(client.requests.single.body['messages']);
  }

  /// What the page about the person in [chat] shows.
  List<String> shown(MemoryBook book, IdentityGraph graph, Chat chat) => [
    for (final f in book.learnedFor(
      memoryPeopleFor(graph, chat, const []).single.keys,
      rooms: chat.roomIds.toSet(),
    ))
      f.text,
  ];

  test('what somebody said about a person in a group stays out of the chat '
      'with that person', () async {
    final g = graph();
    final nora = direct(g, ['nora']);
    var book = learn(
      MemoryBook.empty,
      g,
      hikers,
      const MemoryUpdate(
        adds: [
          MemoryAddition('Omar plans a surprise party for her', about: 'Nora'),
        ],
        styles: {'Nora': 'Says "ahoy Omar" a lot'},
      ),
    );
    var request = await suggested(book, g, nora);
    expect(request, isNot(contains('surprise')));
    expect(request, isNot(contains('ahoy')));
    // Not lost: it is on her page.
    expect(shown(book, g, nora), contains(contains('surprise party')));

    // What she says there herself is used, and her style from there too.
    book = learn(
      book,
      g,
      nora,
      const MemoryUpdate(
        adds: [MemoryAddition('Has a cat named Pixel')],
        styles: {'Nora': 'Writes in full sentences'},
      ),
    );
    request = await suggested(book, g, nora);
    expect(request, contains('Pixel'));
    expect(request, contains('full sentences'));
    expect(request, isNot(contains('ahoy')));

    // And a look into the group again changes neither.
    book = learn(
      book,
      g,
      hikers,
      const MemoryUpdate(styles: {'Nora': 'Says "servus Omar" now'}),
    );
    request = await suggested(book, g, nora);
    expect(request, contains('full sentences'));
    expect(request, isNot(contains('servus')));
  });

  test('the same thing heard in both is used in both', () async {
    final g = graph();
    final nora = direct(g, ['nora']);
    var book = learn(
      MemoryBook.empty,
      g,
      hikers,
      fact('Moves to Porto', about: 'Nora'),
    );
    expect(await suggested(book, g, nora), isNot(contains('Porto')));
    book = learn(book, g, nora, fact('Moves to Porto'));
    expect(await suggested(book, g, nora), contains('Porto'));
    expect(shown(book, g, nora), ['Moves to Porto']);
  });

  test('what was learned while two people were merged is used for neither '
      'once they are apart', () async {
    final g = graph()..merge('h_nora', 'h_omar');
    final both = direct(g, ['nora', 'omar']);
    final book = learn(
      MemoryBook.empty,
      g,
      both,
      const MemoryUpdate(
        adds: [MemoryAddition('Had an operation in Lisbon')],
        styles: {
          'me': 'Often says "off to Lisbon, Omar"',
          'Nora': 'Signs with "Lisbon calling"',
        },
      ),
    );
    expect(await suggested(book, g, both), contains('operation in Lisbon'));
    g.unmerge('h_omar');
    for (final name in ['nora', 'omar']) {
      final chat = direct(g, [name]);
      expect(await suggested(book, g, chat), isNot(contains('Lisbon')));
      expect(shown(book, g, chat), contains('Had an operation in Lisbon'));
    }
  });

  test('of three merged chats, the two that are left keep what is theirs '
      'alone', () async {
    final g = graph()
      ..merge('h_nora', 'h_nora2')
      ..merge('h_nora', 'h_omar');
    final all = direct(g, ['nora', 'nora2', 'omar']);
    var book = learn(
      MemoryBook.empty,
      g,
      all,
      fact('Works at the harbour'),
      read: ['nora', 'nora2'],
    );
    book = learn(book, g, all, fact('Broke an arm'), read: ['omar']);
    g.unmerge('h_omar');
    final left = direct(g, ['nora', 'nora2']);
    final request = await suggested(book, g, left);
    expect(request, contains('harbour'));
    expect(request, isNot(contains('arm')));
  });

  test('taking a chat apart brings back what was rewritten or dropped while '
      'it was merged', () async {
    final g = graph();
    final nora = direct(g, ['nora']);
    var book = learn(
      MemoryBook.empty,
      g,
      nora,
      const MemoryUpdate(
        adds: [
          MemoryAddition('Lives in Bremen'),
          MemoryAddition('Plays the cello'),
        ],
        styles: {'me': 'Short and warm'},
      ),
    );
    g.merge('h_nora', 'h_omar');
    final both = direct(g, ['nora', 'omar']);
    book = learn(
      book,
      g,
      both,
      const MemoryUpdate(
        updates: [
          (id: 1, fact: 'Lives in Oslo with Omar', until: null, after: null),
        ],
        drops: [2],
        styles: {'me': 'Long, about boats'},
      ),
    );
    expect(shown(book, g, both), ['Lives in Oslo with Omar']);
    var request = await suggested(book, g, both);
    expect(request, isNot(contains('Bremen')));
    expect(request, contains('about boats'));

    // Through the keychain, as after a restart.
    book = MemoryBook.decode(book.encode());
    g.unmerge('h_omar');
    request = await suggested(book, g, nora);
    expect(request, contains('Lives in Bremen'));
    expect(request, contains('Plays the cello'));
    expect(request, contains('Short and warm'));
    expect(request, isNot(contains('Oslo')));
    expect(request, isNot(contains('boats')));
  });

  test('rewritten in the same chat, the old one is gone', () {
    final g = graph();
    final nora = direct(g, ['nora']);
    var book = learn(MemoryBook.empty, g, nora, fact('Lives in Bremen'));
    book = learn(
      book,
      g,
      nora,
      const MemoryUpdate(
        updates: [(id: 1, fact: 'Lives in Oslo', until: null, after: null)],
      ),
    );
    expect(book.encode(), isNot(contains('"t":"Lives in Bremen"},')));
    expect(book.learned.values.first.map((f) => f.text), ['Lives in Oslo']);
  });

  group('from before the rooms were kept', () {
    final g = graph();
    final nora = direct(g, ['nora']);
    final old = MemoryBook(
      notes: const {'handle:h_nora': 'My neighbour'},
      learned: {
        'handle:h_nora': [
          LearnedFact('Lives in Bremen', at: day),
          LearnedFact('Plays the cello', at: day, pinned: true),
          LearnedFact('Likes jam', at: day, pinned: true, edited: true),
          LearnedFact('Writes a lot', at: day, style: true),
        ],
      },
    );

    test('shown, and used only where the user wrote or confirmed it', () async {
      expect(shown(old, g, nora), contains('Lives in Bremen'));
      expect(shown(old, g, nora), contains('Plays the cello'));
      var request = await suggested(old, g, nora);
      expect(request, contains('My neighbour'));
      expect(request, isNot(contains('cello')));
      expect(request, isNot(contains('jam')));
      const keys = ['handle:h_nora'];
      var book = old;
      for (final f in old.learnedFor(keys).where((f) => f.pinned)) {
        book = book.pinLearned(keys, f, pinned: true);
      }
      request = await suggested(book, g, nora);
      expect(request, contains('Plays the cello'));
      expect(request, contains('Likes jam'));
      expect(request, isNot(contains('Bremen')));
      expect(request, isNot(contains('Writes a lot')));
    });

    test('learned again it is used, and there once', () async {
      final book = learn(old, g, nora, fact('Lives in Bremen'));
      expect(await suggested(book, g, nora), contains('Bremen'));
      expect(
        shown(book, g, nora).where((f) => f.contains('Bremen')),
        hasLength(1),
      );
    });
  });

  test('a backup brings facts back with their rooms, not as notes', () async {
    final g = graph();
    final nora = direct(g, ['nora']);
    var book = learn(
      MemoryBook.empty.withNote(['handle:h_nora'], 'My neighbour'),
      g,
      hikers,
      fact('Omar plans a surprise party for her', about: 'Nora'),
    );
    book = learn(book, g, nora, fact('Plays the cello'));
    final back = MemoryBook.fromArchive(book.toArchive);
    expect(back.notes, book.notes);
    expect(back.learned.keys, unorderedEquals(book.learned.keys));
    expect(
      back.learnedFor(['handle:h_nora']),
      book.learnedFor(['handle:h_nora']),
    );
    final request = await suggested(back, g, nora);
    expect(request, contains('My neighbour'));
    expect(request, contains('cello'));
    expect(request, isNot(contains('surprise')));
  });

  group('learnPersonFacts', () {
    late PersonMemoryNotifier memory;
    setUp(() {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      memory = container.read(personMemoryProvider.notifier);
    });

    Future<String> pass(
      IdentityGraph g,
      Chat chat,
      List<WeftMessage> messages,
      String answer,
    ) async {
      final client = FakeLlmClient.answering(answer);
      await learnPersonFacts(
        settings: const PersonMemorySettings(useInAi: true),
        endpoint: const AutoReplyEndpoint(
          baseUrl: 'https://api.example.org/v1',
          model: 'm',
        ),
        memory: memory,
        chat: chat,
        people: memoryPeopleFor(g, chat, messages),
        messages: messages,
        client: client,
        now: day,
      );
      return jsonEncode(client.requests.single.body['messages']);
    }

    test('keeps the rooms it read, and tells the model of no other', () async {
      final g = graph();
      final nora = direct(g, ['nora']);
      List<WeftMessage> chatter(String room) => [
        for (var i = 0; i < 4; i++) ...[
          said('nora', room, body: 'Hello $i', at: i * 2),
          said('me', room, body: 'Moin $i', at: i * 2 + 1),
        ],
      ];
      await pass(
        g,
        hikers,
        chatter(hikers.id),
        '{"add":[{"fact":"Gets a surprise party","about":"Nora"}],'
        '"style":{"me":"Says ahoy","default":"Says ahoy","Nora":"Says yo"}}',
      );
      final request = await pass(
        g,
        nora,
        chatter('!nora:example.org'),
        '{"add":[{"fact":"Plays the cello","about":"Nora"}],'
        '"style":{"me":"Says moin","default":"Says moin"}}',
      );
      expect(request, isNot(contains('surprise')));
      expect(request, isNot(contains('ahoy')));
      expect(request, isNot(contains('Says yo')));

      final facts = memory.book.learnedFor(['handle:h_nora']);
      expect(
        {for (final f in facts) f.text: f.from},
        {
          'Gets a surprise party': [
            [hikers.id],
          ],
          'Says yo': [
            [hikers.id],
          ],
          'Plays the cello': [
            ['!nora:example.org'],
          ],
        },
      );
      // One chat does not rewrite the style of all.
      expect(memory.book.styleFor(const [kOwnStyleKey])!.text, 'Says ahoy');
    });
  });
}
