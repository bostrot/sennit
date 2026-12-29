import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/ai/person_memory.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

/// Two devices that pin and let go of facts in any order, one of them with an
/// app from before pins were marked: they end with the same memory, and only
/// a pin made in the new app counts as confirmed.
void main() {
  const person = ['handle:h_nora'];
  const memoryKey = '${SyncKeys.secret}${SecretStore.personMemory}';
  const gate = '${SyncKeys.setting}${SyncPolicy.secretsGate}';

  /// What an older app writes back: it knows neither rooms nor the mark.
  String throughOldApp(MemoryBook book) {
    Object? strip(Object? v) => switch (v) {
      Map() => {
        for (final e in v.entries)
          if (!const ['rooms', 'overRooms', 'ok'].contains(e.key))
            e.key: strip(e.value),
      },
      List() => [for (final x in v) strip(x)],
      _ => v,
    };
    return jsonEncode(strip(jsonDecode(book.encode())));
  }

  for (final withOldApp in [true, false]) {
    test(
      'settles ${withOldApp ? 'with an older app' : 'with two new apps'}',
      () {
        for (var seed = 0; seed < 150; seed++) {
          final random = Random(seed);
          final old = [false, withOldApp];
          final names = ['alpha', 'beta', 'gamma'];
          final value = <String?>[
            MemoryBook(
              learned: {
                person.single: [
                  for (final (i, name) in names.indexed)
                    LearnedFact(
                      name,
                      at: DateTime(2026, 12, 1 + i),
                      pinned: i == 1,
                      checked: true,
                      from: [
                        if (i == 2) ['!nora:example.org'],
                      ],
                    ),
                ],
              },
            ).encode(),
            null,
          ];
          var time = 1000;
          final state = <Map<String, SyncRecord>>[{}, {}];
          final clocks = [
            for (final id in ['a', 'b']) HlcClock(id, now: () => time),
          ];
          SyncDocument? server;
          bool round(int d) {
            time += 10;
            final out = reconcile(
              state: state[d],
              local: {gate: 'true', memoryKey: ?value[d]},
              remote: server,
              clock: clocks[d],
              mergeFor: (k) =>
                  k == memoryKey && !old[d] ? MemoryBook.merge : null,
            );
            state[d] = out.state;
            if (out.apply.containsKey(memoryKey)) {
              final came = out.apply[memoryKey];
              final book = MemoryBook.decode(came);
              final next = old[d]
                  ? book
                  : book.withRoomsOf(MemoryBook.decode(value[d]));
              value[d] = identical(next, book) ? came : next.encode();
            }
            if (out.upload) server = out.document;
            return out.upload || out.apply.isNotEmpty;
          }

          for (var i = 0; i < 4; i++) {
            round(0);
            round(1);
          }
          final confirmed = <String>{};
          for (var i = 0; i < 6; i++) {
            final d = random.nextInt(2);
            final book = MemoryBook.decode(value[d]);
            final fact = book.learnedFor(person)[random.nextInt(3)];
            final pin = random.nextBool();
            final next = book.pinLearned(person, fact, pinned: pin);
            value[d] = old[d] ? throughOldApp(next) : next.encode();
            if (pin && !old[d]) confirmed.add(fact.text);
            if (random.nextBool()) round(random.nextInt(2));
          }
          var quiet = 0;
          var rounds = 0;
          while (quiet < 2) {
            expect(++rounds, lessThan(20), reason: 'seed $seed never settles');
            quiet = round(rounds % 2) ? 0 : quiet + 1;
          }
          expect(value[0], value[1], reason: 'seed $seed');
          final end = MemoryBook.decode(value[0]).learnedFor(person);
          expect({for (final f in end) f.text}, names.toSet());
          for (final f in end.where((f) => f.byUser)) {
            expect(confirmed, contains(f.text), reason: 'seed $seed');
          }
        }
      },
    );
  }
}
