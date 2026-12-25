import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_search/weft_search.dart';
import 'package:weft_store/weft_store.dart';

/// What one search by meaning costs over 20,000 messages at the size of
/// Sennit AI's vectors, and the longest it holds up a frame.
///
///   cd packages/weft_store
///   flutter test benchmark/vector_scan_benchmark.dart
void main() {
  test('scanning 20,000 vectors of 1024', () async {
    final db = WeftDatabase.openAt(':memory:');
    final store = SearchStore(db);
    addTearDown(db.dispose);
    final random = Random(1);
    Int8List vector() =>
        Int8List.fromList(List.generate(1024, (_) => random.nextInt(9) - 4));
    store.indexMessages([
      for (var i = 0; i < 20000; i++)
        WeftMessage(
          eventId: '\$$i',
          roomId: '!room:example.org',
          network: ChatNetwork.whatsapp,
          senderId: '@peer:example.org',
          senderName: 'Peer',
          timestamp: DateTime.utc(2026),
          kind: MessageKind.text,
          isOwn: false,
          body: 'Message $i',
        ),
    ], chatId: 'chat');
    db.transaction(() {
      for (final item in store.nextEmbeddingBatch(limit: 20000)) {
        store.saveEmbedding(rowId: item.rowId, vector: vector(), model: 'm');
      }
    });

    final index = FlatVectorIndex(() => store.streamVectors(model: 'm'));
    var longest = 0;
    var done = false;
    Future<void> frames() async {
      final clock = Stopwatch()..start();
      while (!done) {
        await Future<void>.delayed(Duration.zero);
        longest = max(longest, clock.elapsedMilliseconds);
        clock.reset();
      }
    }

    final watching = frames();
    final clock = Stopwatch()..start();
    // The query and four of its words, the most a search asks for.
    await index.searchAll([for (var i = 0; i < 5; i++) vector()], limit: 200);
    final total = clock.elapsedMilliseconds;
    done = true;
    await watching;
    // ignore: avoid_print
    print(
      'BENCH vector_scan 20000x1024: ${total}ms, longest hold ${longest}ms',
    );
  });
}
