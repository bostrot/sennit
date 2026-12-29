import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/memory_places.dart';
import 'package:weft/app/person_memory_providers.dart';
import 'package:weft/data/room_history.dart';
import 'package:weft/services/ai/auto_reply_service.dart';
import 'package:weft/services/ai/person_memory.dart';
import 'package:weft/services/ai/writing_style.dart';
import 'package:weft_ai/testing.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

const _noraRoom = '!nora:example.org';
const _nora2Room = '!nora2:example.org';
const _omarRoom = '!omar:example.org';
const _hikersRoom = '!hikers:example.org';
const _noraKeys = ['handle:h_nora'];

/// Who the homeserver says was in a group.
class _Rooms implements RoomHistory {
  _Rooms({this.inGroups = const {}});

  final Set<String> inGroups;
  final List<Set<String>> asked = [];

  /// What happens while the server is asked.
  void Function()? meanwhile;

  @override
  final Map<String, String> replacedRooms = const {};

  @override
  Future<({Set<String> never, bool complete})> neverInGroup(
    Set<String> userIds,
  ) async {
    asked.add(userIds);
    meanwhile?.call();
    return (never: userIds.difference(inGroups), complete: true);
  }
}

/// Facts from before rooms were kept with them, from devices and backups that
/// do not keep them, and from rooms that are not there any more.
void main() {
  final before = DateTime(2026, 12, 1);
  final day = DateTime(2026, 12, 20, 12);
  final installed = DateTime(2026, 11, 25);

  NetworkHandle handle(String name) => NetworkHandle(
    id: 'h_$name',
    network: ChatNetwork.whatsapp,
    remoteId: name,
    matrixUserId: '@$name:example.org',
    roomId: '!$name:example.org',
    displayName: name,
  );
  IdentityGraph graph() => IdentityGraph(
    handles: [
      for (final n in const ['nora', 'nora2', 'omar']) handle(n),
    ],
  );

  Chat chatIn(IdentityGraph graph, List<String> rooms, {String of = 'nora'}) =>
      Chat(
        id: rooms.length == 1 ? rooms.single : 'merged:x',
        title: 'Nora',
        contactId: graph.contactIdOf('h_$of'),
        sources: [
          for (final room in rooms)
            ChatSource(roomId: room, network: ChatNetwork.whatsapp),
        ],
      );
  const hikers = Chat(
    id: _hikersRoom,
    title: 'Hikers',
    isGroup: true,
    sources: [ChatSource(roomId: _hikersRoom, network: ChatNetwork.whatsapp)],
  );

  WeftMessage said(int i, DateTime at, {String room = _noraRoom}) =>
      WeftMessage(
        eventId: '\$$i',
        roomId: room,
        network: ChatNetwork.whatsapp,
        senderId: '@nora:example.org',
        senderName: 'Nora',
        timestamp: at,
        kind: MessageKind.text,
        isOwn: false,
        body: 'Message number $i',
      );

  LearnedFact fact(
    String text, {
    DateTime? at,
    List<List<String>> from = const [],
    List<List<String>> over = const [],
    bool style = false,
    bool pinned = false,
  }) => LearnedFact(
    text,
    at: at ?? before,
    from: from,
    over: over,
    style: style,
    pinned: pinned,
    checked: true,
  );

  MemoryBook learn(
    MemoryBook book,
    MemoryUpdate update, {
    Set<String> rooms = const {_noraRoom},
    Set<String>? read,
    List<String> keys = _noraKeys,
    DateTime? at,
  }) {
    final people = <MemoryPerson>[(name: 'Nora', keys: keys)];
    return book
        .applyLearning(
          update,
          chatKeys: keys,
          people: people,
          numbered: book.numberedFacts(keys, people, rooms: rooms),
          ownStyleKeys: [for (final r in rooms) 'room:$r'],
          rooms: rooms,
          read: read,
          now: at ?? day,
        )
        .book;
  }

  List<String> texts(
    MemoryBook book, {
    Set<String> rooms = const {_noraRoom},
    bool only = false,
    List<String> keys = _noraKeys,
  }) => [
    for (final f in book.learnedFor(keys, rooms: rooms, only: only)) f.text,
  ];

  group('new facts and those from before', () {
    MemoryBook old(int count, {List<String> keys = _noraKeys}) => MemoryBook(
      learned: {
        for (final key in keys)
          key: [for (var i = 0; i < count; i++) fact('Old thing ${i}x')],
      },
    );
    MemoryUpdate news(int count) => MemoryUpdate(
      adds: [for (var i = 0; i < count; i++) MemoryAddition('News ${i}y')],
    );

    test('push none out, and the new ones have the whole limit', () {
      final book = learn(old(kChatLearnedLimit), news(kChatLearnedLimit + 5));
      final all = texts(book);
      expect(all.where((t) => t.startsWith('Old')), hasLength(24));
      expect(all.where((t) => t.startsWith('News')), hasLength(24));
    });

    test('nor for a person in a group', () {
      const people = <MemoryPerson>[(name: 'Nora', keys: _noraKeys)];
      final book = old(kPersonLearnedLimit)
          .applyLearning(
            MemoryUpdate(
              adds: [
                for (var i = 0; i < 12; i++)
                  MemoryAddition('News ${i}y', about: 'Nora'),
              ],
            ),
            chatKeys: chatMemoryKeys(hikers),
            people: people,
            numbered: const [],
            rooms: const {_hikersRoom},
            now: day,
          )
          .book;
      final all = texts(book, rooms: const {_hikersRoom});
      expect(all.where((t) => t.startsWith('Old')), hasLength(10));
      expect(all.where((t) => t.startsWith('News')), hasLength(10));
    });

    test('take the place only of one that says the same', () {
      final book = learn(
        MemoryBook(
          learned: {
            _noraKeys.single: [fact('Has a dog'), fact('Has two kids')],
          },
        ),
        const MemoryUpdate(
          adds: [
            MemoryAddition('Has a dog that bites'),
            MemoryAddition('has two kids.'),
          ],
        ),
      );
      expect(texts(book), [
        'Has a dog',
        'has two kids.',
        'Has a dog that bites',
      ]);
      expect(texts(book, only: true), [
        'has two kids.',
        'Has a dog that bites',
      ]);
    });

    test('keep the styles from before, too', () {
      final book = learn(
        MemoryBook(
          learned: {
            _noraKeys.single: [fact('Writes a lot', style: true)],
          },
        ),
        const MemoryUpdate(styles: {'Nora': 'Writes in one word'}),
      );
      expect(texts(book), ['Writes a lot', 'Writes in one word']);
      expect(
        book.styleFor(_noraKeys, rooms: {_noraRoom})!.text,
        'Writes in one word',
      );
    });
  });

  group('the room of an old fact', () {
    late ProviderContainer container;
    late PersonMemoryNotifier memory;
    late IdentityGraph g;
    setUp(() {
      container = ProviderContainer();
      addTearDown(container.dispose);
      memory = container.read(personMemoryProvider.notifier);
      g = graph();
    });

    Future<List<String>> placed(
      Map<String, List<LearnedFact>> learned, {
      List<Chat>? chats,
      _Rooms? rooms,
      List<String> read = const [_noraRoom],
    }) async {
      memory.restore(MemoryBook(learned: learned), replace: true);
      await placeOldFacts(
        memory: () => memory,
        graph: () => g,
        chats: () =>
            chats ??
            [
              chatIn(g, [_noraRoom]),
              hikers,
            ],
        rooms: rooms ?? _Rooms(),
        readRooms: read,
        since: installed,
      );
      return texts(memory.book, only: true);
    }

    final birthday = {
      _noraKeys.single: [fact('Birthday on 3 July')],
    };

    test('is that of the only chat there ever was', () async {
      final rooms = _Rooms();
      expect(await placed(birthday, rooms: rooms), ['Birthday on 3 July']);
      expect(rooms.asked, [
        {'@nora:example.org'},
      ]);
    });

    test('is not known for somebody in a group', () async {
      expect(
        await placed(birthday, rooms: _Rooms(inGroups: {'@nora:example.org'})),
        isEmpty,
      );
    });

    test('is not known once they were merged, or it was refused', () async {
      g
        ..merge('h_nora', 'h_omar')
        ..unmerge('h_omar');
      final rooms = _Rooms();
      expect(await placed(birthday, rooms: rooms), isEmpty);
      expect(rooms.asked, isEmpty);
      g = graph()..reject('h_nora', 'h_omar');
      expect(await placed(birthday), isEmpty);
    });

    test(
      'is not known when they are merged while the server is asked',
      () async {
        final rooms = _Rooms()
          ..meanwhile = () {
            g.merge('h_nora', 'h_omar');
          };
        expect(await placed(birthday, rooms: rooms), isEmpty);
      },
    );

    test('is not known with two chats with the same person', () async {
      expect(
        await placed(
          birthday,
          chats: [
            chatIn(g, [_noraRoom]),
            chatIn(g, ['!old:example.org']),
          ],
        ),
        isEmpty,
      );
    });

    test('is not known when a room that was read is gone', () async {
      expect(
        await placed(birthday, read: [_noraRoom, '!left:example.org']),
        isEmpty,
      );
      expect(
        await placed({
          ...birthday,
          'room:!left:example.org': [fact('Meets on Mondays')],
        }),
        isEmpty,
      );
      // The chat with a known person is no group.
      expect(await placed(birthday, read: [_noraRoom, _omarRoom]), [
        'Birthday on 3 July',
      ]);
    });

    test('is not known for one filed under somebody else, or from before the '
        'records of this device, or a style', () async {
      expect(
        await placed({
          _noraKeys.single: [
            fact('Had an operation'),
            fact('Plays the cello', at: DateTime(2026, 11, 24)),
            fact('Writes a lot', style: true),
            fact('Birthday on 3 July'),
          ],
          'handle:h_omar': [fact('Had an operation')],
        }),
        ['Birthday on 3 July'],
      );
    });

    test(
      'in a group stays open: it was written beside private notes',
      () async {
        await placed({
          'room:$_hikersRoom': [fact('Next hike is on Sunday')],
        });
        expect(
          memory.book.unplacedFor(const ['room:$_hikersRoom']),
          hasLength(1),
        );
      },
    );
  });

  group('Learn now', () {
    const endpoint = AutoReplyEndpoint(
      baseUrl: 'https://api.example.org/v1',
      model: 'm',
    );
    final most = endpoint.budget.forFeature(AiFeature.learnFacts).maxMessages;

    Future<({List<String> requests, DateTime? since, MemoryBook book})> tap(
      List<LearnedFact> facts,
      List<WeftMessage> messages,
      List<String> answers,
    ) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final memory = container.read(personMemoryProvider.notifier)
        ..restore(MemoryBook(learned: {_noraKeys.single: facts}));
      final requests = <String>[];
      DateTime? asked;
      final g = graph();
      final chat = chatIn(g, [_noraRoom]);
      final client = FakeLlmClient(
        respond: (request) {
          requests.add(jsonEncode(request.body['messages']));
          return FakeLlmReply.text(
            answers.elementAtOrNull(requests.length - 1) ?? '{"add":[]}',
          );
        },
      );
      await learnNow(
        settings: const PersonMemorySettings(useInAi: true),
        endpoint: endpoint,
        memory: memory,
        chat: chat,
        people: memoryPeopleFor(g, chat, const []),
        load: (wanted, {since}) async {
          expect(wanted, most);
          asked = since;
          return messages;
        },
        client: client,
      );
      return (requests: requests, since: asked, book: memory.book);
    }

    test('reads back to where the old facts were learned', () async {
      final messages = [
        said(1, DateTime(2026, 11, 28)),
        for (var i = 2; i < most + 2; i++)
          said(i, DateTime(2026, 12, 10).add(Duration(minutes: i))),
      ];
      final result = await tap(
        [fact('Birthday on 3 July'), fact('Plays chess', at: day)],
        messages,
        [
          '{"add":[{"fact":"Has a birthday on 3 July","about":"Nora"}],'
              '"style":{"Nora":"Old way"}}',
          '{"add":[]}',
        ],
      );
      expect(result.since, before);
      expect(result.requests.length, inInclusiveRange(2, kLearnNowPasses));
      // Not one is left out between the parts.
      for (final m in messages) {
        expect(
          result.requests.where(RegExp('${m.body}(?!\\d)').hasMatch),
          hasLength(1),
          reason: m.body,
        );
      }
      expect(result.requests.first, contains('Message number 1\\n'));
      expect(result.requests.last, isNot(contains('Message number 1\\n')));
      expect(result.requests.last, contains('Message number ${most + 1}'));
      expect(texts(result.book, only: true), ['Has a birthday on 3 July']);
    });

    test('reads once where every fact has its room', () async {
      final result = await tap(
        [
          fact(
            'Plays chess',
            from: [
              [_noraRoom],
            ],
          ),
        ],
        [for (var i = 0; i < most * 3; i++) said(i, day)],
        ['{"add":[]}'],
      );
      expect(result.since, isNull);
      expect(result.requests, hasLength(1));
    });

    test('older messages add, and rewrite nothing', () async {
      final messages = [
        said(1, DateTime(2026, 11, 28)),
        for (var i = 2; i < most + 2; i++)
          said(i, DateTime(2026, 12, 10).add(Duration(minutes: i))),
      ];
      final result = await tap(
        [
          fact('Birthday on 3 July'),
          fact(
            'Moved to Oslo',
            from: [
              [_noraRoom],
            ],
          ),
        ],
        messages,
        [
          '{"update":[{"id":1,"fact":"Lives in Rome"}],"drop":[1]}',
          '{"add":[]}',
        ],
      );
      expect(texts(result.book), ['Birthday on 3 July', 'Moved to Oslo']);
    });

    test('never makes more than so many requests', () {
      final messages = [
        for (var i = 0; i < 100; i++) said(i, day.add(Duration(minutes: i))),
      ];
      List<String> parts(List<int> learnedOn) => [
        for (final part in learningParts(
          messages,
          maxMessages: 10,
          maxChars: 1 << 20,
          learnedOn: [for (final i in learnedOn) messages[i].timestamp],
        ))
          '${part.first.eventId}-${part.last.eventId}'.replaceAll(r'$', ''),
      ];
      expect(parts([90]), ['80-89', '90-99']);
      // What the old facts were learned from comes before what lies between.
      expect(parts([20, 50]), [
        '10-19',
        '40-49',
        '60-69',
        '70-79',
        '80-89',
        '90-99',
      ]);
      expect(parts([]), ['0-99']);
      // Nobody kept the day: as far back as there are requests for.
      expect(
        learningParts(
          messages,
          maxMessages: 10,
          maxChars: 1 << 20,
          learnedOn: [kLearnedSometime],
        ).length,
        lessThanOrEqualTo(kLearnNowPasses),
      );
    });

    test('no part is longer than the model takes', () {
      final parts = learningParts(
        [for (var i = 0; i < 12; i++) said(i, day)],
        maxMessages: 10,
        maxChars: 150,
        learnedOn: [day],
      );
      expect(parts.expand((p) => p), hasLength(12));
      expect(parts.length, greaterThan(2));
    });
  });

  test('the usual style from before stays as it is, and out of '
      'suggestions', () {
    final g = graph();
    final chat = chatIn(g, [_noraRoom]);
    final people = memoryPeopleFor(g, chat, const []);
    final book = learn(
      MemoryBook(
        learned: {
          kOwnStyleKey: [fact('Says ahoy', style: true)],
        },
      ),
      const MemoryUpdate(adds: [MemoryAddition('Plays the cello')]),
    );
    final memory = aiMemoryFrom(book, chat, people)!;
    expect(memory.style.usual, 'Says ahoy');
    expect(memory.ofThisChatOnly.style.usual, isEmpty);
    expect(styleLearningFor(book, chat, people, const []).usualKept, isTrue);
  });

  group('an old backup', () {
    const note = 'Prefers calls\n- never before nine';
    final book = MemoryBook.fromArchive({
      'handle:h_nora': '$note\n\n- Omar plans a surprise party\n- Has a dog',
      'handle:h_omar': note,
      'room:$_hikersRoom': '- Nora is looking for a new job',
      'dm:!x:example.org': 'About work\n\n- one\n  and more of it',
    });

    test('brings learned facts back as facts nobody knows the chat of', () {
      expect(book.notes, {
        'handle:h_nora': note,
        'handle:h_omar': note,
        'dm:!x:example.org': 'About work\n\n- one\n  and more of it',
      });
      expect(texts(book), ['Omar plans a surprise party', 'Has a dog']);
      expect(texts(book, only: true), isEmpty);
      expect(book.unplacedFor(_noraKeys), hasLength(2));
    });

    test('nothing of it reaches a suggestion or a group reply', () {
      final g = graph();
      final nora = chatIn(g, [_noraRoom]);
      final own = aiMemoryFrom(book, nora, memoryPeopleFor(g, nora, const []))!;
      expect(own.chat, contains('surprise'));
      expect(own.ofThisChatOnly.chat, note);
      final group = aiMemoryFrom(book, hikers, const [])!;
      expect(group.chat, contains('job'));
      expect(group.ofThisChatOnly.chat, isEmpty);
    });

    test('is not taken for something this device could prove', () {
      expect(
        book.placed([(keys: _noraKeys, room: _noraRoom)], since: installed),
        same(book),
      );
    });

    test('a new one keeps notes that look like that', () {
      const list = MemoryBook(
        notes: {'handle:h_nora': '- my own line'},
        learned: {},
      );
      final again = MemoryBook.fromArchive(
        MemoryBook(
          notes: list.notes,
          learned: {
            'handle:h_omar': [fact('Has a cat')],
          },
        ).toArchive,
      );
      expect(again.notes, list.notes);
    });
  });

  group('an older app on another device', () {
    /// What it writes back after reading [book].
    MemoryBook throughOldApp(MemoryBook book) {
      Object? strip(Object? v) => switch (v) {
        Map() => {
          for (final e in v.entries)
            if (e.key != 'from' && e.key != 'over') e.key: strip(e.value),
        },
        List() => [for (final x in v) strip(x)],
        _ => v,
      };
      return MemoryBook.decode(jsonEncode(strip(jsonDecode(book.encode()))));
    }

    const both = {_noraRoom, _nora2Room};
    final here = learn(
      learn(
        MemoryBook.empty,
        const MemoryUpdate(
          adds: [MemoryAddition('Lives in Rome'), MemoryAddition('Has a dog')],
        ),
        at: before,
      ),
      const MemoryUpdate(
        updates: [(id: 1, fact: 'Moved to Oslo', until: null, after: null)],
      ),
      rooms: both,
    );

    test(
      'does not take the rooms away, nor bring back what is out of date',
      () {
        expect(texts(here, rooms: both), ['Moved to Oslo', 'Has a dog']);
        final back = throughOldApp(here);
        expect(texts(back, rooms: both), contains('Lives in Rome'));
        final kept = back.withRoomsOf(here);
        expect(texts(kept, rooms: both, only: true), texts(here, rooms: both));
        expect(kept.learned, here.learned);
        expect(texts(kept, only: true), ['Lives in Rome', 'Has a dog']);
      },
    );

    test('nor when the last update here is undone', () {
      final kept = throughOldApp(here).withRoomsOf(here).undoAutomatic();
      expect(texts(kept, only: true), ['Lives in Rome', 'Has a dog']);
    });

    test('what it changed is kept, and a fact it learned has no room', () {
      final there = throughOldApp(here)
          .deleteLearned(_noraKeys, fact('Has a dog'))
          .applyLearning(
            const MemoryUpdate(adds: [MemoryAddition('Plays chess')]),
            chatKeys: _noraKeys,
            people: const [],
            numbered: const [],
            now: day.add(const Duration(days: 1)),
          )
          .book;
      final kept = there.withRoomsOf(here);
      expect(texts(kept, rooms: both), ['Moved to Oslo', 'Plays chess']);
      expect(texts(kept, rooms: both, only: true), ['Moved to Oslo']);
    });

    test('an update here that it saved over is made again', () {
      const one = {_noraRoom};
      final first = learn(
        MemoryBook.empty,
        const MemoryUpdate(
          adds: [MemoryAddition('Lives in Rome'), MemoryAddition('Has a dog')],
        ),
        at: before,
      );
      final mine = learn(
        first,
        const MemoryUpdate(
          updates: [(id: 1, fact: 'Moved to Oslo', until: null, after: null)],
        ),
      );
      final kept = throughOldApp(
        first,
      ).deleteLearned(_noraKeys, fact('Has a dog')).withRoomsOf(mine);
      expect(texts(kept, rooms: one, only: true), ['Moved to Oslo']);
    });

    test('nothing to add is the very same book', () {
      expect(here.withRoomsOf(here), same(here));
      expect(here.withRoomsOf(MemoryBook.empty), same(here));
    });

    test('two devices that changed it at once end with both changes', () {
      final base = learn(
        MemoryBook.empty,
        const MemoryUpdate(
          adds: [
            MemoryAddition('Lives in Rome'),
            MemoryAddition('Has a dog'),
            MemoryAddition('Plays chess'),
          ],
        ),
        at: before,
      ).withNote(_noraKeys, 'My cousin');
      final mine = learn(
        base,
        const MemoryUpdate(
          updates: [(id: 1, fact: 'Moved to Oslo', until: null, after: null)],
        ),
      );
      final theirs = throughOldApp(base)
          .deleteLearned(_noraKeys, fact('Has a dog'))
          .withNote(_noraKeys, 'My cousin, in debt');
      for (final (a, b) in [(mine, theirs), (theirs, mine)]) {
        final merged = MemoryBook.decode(
          MemoryBook.merge(
            base: base.encode(),
            mine: a.encode(),
            theirs: b.encode(),
          ),
        );
        expect(
          texts(merged, only: true),
          unorderedEquals(['Moved to Oslo', 'Plays chess']),
        );
        expect(merged.noteFor(_noraKeys), 'My cousin, in debt');
        expect(merged.dismissed[_noraKeys.single], ['Has a dog']);
      }
    });

    test('forgotten on one, it does not come back from the other', () {
      final base = here.encode();
      final added = here.withNote(const ['handle:h_omar'], 'Tall').encode();
      final merged = MemoryBook.decode(
        MemoryBook.merge(base: base, mine: null, theirs: added),
      );
      expect(merged.learned, isEmpty);
      expect(merged.notes, {'handle:h_omar': 'Tall'});
      expect(MemoryBook.merge(base: base, mine: base, theirs: null), isNull);
      // Unreadable is not the same as forgotten.
      expect(MemoryBook.merge(base: base, mine: base, theirs: '?'), base);
    });
  });

  group('a room that was replaced', () {
    const newRoom = '!noraNew:example.org';

    test('its facts are used in the new one', () {
      final book = learn(
        MemoryBook.empty,
        const MemoryUpdate(
          adds: [MemoryAddition('Has a dog')],
          styles: {'me': 'Short'},
        ),
      );
      expect(texts(book, rooms: {newRoom}, only: true), isEmpty);
      final next = book.withRoomsReplaced(const {_noraRoom: newRoom});
      expect(texts(next, rooms: {newRoom}, only: true), ['Has a dog']);
      expect(
        next.styleFor(const ['room:$newRoom'], rooms: {newRoom})!.text,
        'Short',
      );
      expect(next.withRoomsReplaced(const {_noraRoom: newRoom}), same(next));
      expect(book.withRoomsReplaced(const {_omarRoom: newRoom}), same(book));
    });

    test('what was out of date stays so', () {
      const both = {_noraRoom, _nora2Room};
      final book = learn(
        learn(
          MemoryBook.empty,
          const MemoryUpdate(adds: [MemoryAddition('Lives in Rome')]),
        ),
        const MemoryUpdate(
          updates: [(id: 1, fact: 'Moved to Oslo', until: null, after: null)],
        ),
        rooms: both,
      );
      const now = {_noraRoom, newRoom};
      expect(texts(book, rooms: now, only: true), ['Lives in Rome']);
      expect(
        texts(
          book.withRoomsReplaced(const {_nora2Room: newRoom}),
          rooms: now,
          only: true,
        ),
        ['Moved to Oslo'],
      );
    });

    test('a group takes its memory along', () {
      final book = const MemoryBook(
        notes: {'room:$_hikersRoom': 'Sundays'},
      ).withRoomsReplaced(const {_hikersRoom: '!up:example.org'});
      expect(book.notes, {'room:!up:example.org': 'Sundays'});
    });

    test('the housekeeper carries it over once the chats are known', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final memory = container.read(personMemoryProvider.notifier)
        ..restore(
          learn(
            MemoryBook.empty,
            const MemoryUpdate(adds: [MemoryAddition('Has a dog')]),
          ),
        );
      var replaced = const <String, String>{};
      final keeper = MemoryHousekeeper(
        memory: () => memory,
        mayAsk: () => false,
        endpoint: () => null,
        replacedRooms: () => replaced,
      )..start();
      addTearDown(keeper.dispose);
      keeper.directChatsKnown(const []);
      expect(texts(memory.book, rooms: {newRoom}, only: true), isEmpty);
      replaced = const {_noraRoom: newRoom};
      keeper.directChatsKnown(const []);
      expect(texts(memory.book, rooms: {newRoom}, only: true), ['Has a dog']);
    });
  });

  group('while two people are merged', () {
    const both = {_noraRoom, _omarRoom};
    const keys = ['handle:h_nora', 'handle:h_omar'];
    MemoryBook omars(LearnedFact f) => MemoryBook(
      learned: {
        for (final key in keys) key: [f],
      },
    );
    final trip = fact(
      'Had an operation in Lisbon',
      from: [
        [_omarRoom],
      ],
    );
    MemoryBook asked(MemoryBook book) => learn(
      book,
      const MemoryUpdate(
        adds: [MemoryAddition('Asked how the operation went')],
      ),
      rooms: both,
      read: const {_noraRoom},
      keys: keys,
    );

    test("what is written with one's facts in sight is not the other's "
        'alone', () {
      final book = asked(omars(trip));
      expect(texts(book, rooms: both, only: true), hasLength(2));
      expect(texts(book, only: true), isEmpty);
      expect(book.learned[keys.first]!.last.from, [
        [_noraRoom, _omarRoom],
      ]);
    });

    test('the same for a pinned fact, a style and a note', () {
      for (final book in [
        omars(trip.copyWith(pinned: true)),
        omars(
          fact(
            'Says yo',
            style: true,
            from: [
              [_omarRoom],
            ],
          ),
        ),
        MemoryBook.empty.withNote(const ['handle:h_omar'], 'In hospital'),
      ]) {
        final next = asked(book);
        expect(
          next
              .learnedFor(keys, rooms: {_noraRoom}, only: true)
              .where((f) => f.text.startsWith('Asked')),
          isEmpty,
          reason: '$book',
        );
      }
    });

    test('with nothing of the other in sight, it is of the room read', () {
      final book = asked(
        omars(
          fact(
            'Plays the cello',
            from: [
              [_noraRoom],
            ],
          ),
        ),
      );
      expect(texts(book, only: true), [
        'Plays the cello',
        'Asked how the operation went',
      ]);
    });
  });
}
