import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_store/weft_store.dart';

/// The message index on a real platform: its key store, its file system and
/// the SQLite build the app ships there. Invented messages in a directory of
/// its own; no account is needed.
///
///     flutter test integration_test/index_encryption_test.dart -d DEVICE \
///       --dart-define=INDEX_MESSAGES=500000
const _messages = int.fromEnvironment('INDEX_MESSAGES', defaultValue: 50000);
const _word = 'Zwetschgenkuchen';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'converts, encrypts, searches and reopens',
    (tester) async {
      final support = await getApplicationSupportDirectory();
      final directory = Directory(p.join(support.path, 'index-test'));
      if (directory.existsSync()) directory.deleteSync(recursive: true);
      directory.createSync(recursive: true);
      addTearDown(() => directory.deleteSync(recursive: true));
      final keys = SecretStore().indexKeys;
      final path = p.join(directory.path, 'weft.db');

      final plain = WeftDatabase.openAt(path);
      _write(plain);
      final before = await _timings(plain);
      plain.dispose();
      expect(_readable(directory), contains('weft.db'));

      late WeftDatabase db;
      final clock = Stopwatch();
      var silence = 0;
      await tester.runAsync(() async {
        // The isolate that draws has to stay free while it works. Counting
        // frames would not show it: the test binding holds them back.
        final beat = Stopwatch()..start();
        void onBeat() {
          silence = max(silence, beat.elapsedMilliseconds);
          beat.reset();
        }

        final timer = Timer.periodic(
          const Duration(milliseconds: 8),
          (_) => onBeat(),
        );
        clock.start();
        db = await WeftDatabase.open(
          directoryOverride: directory.path,
          keys: keys,
          convert: true,
          onProgress: (_) {},
        );
        clock.stop();
        onBeat();
        timer.cancel();
      });
      expect(db.encryption, IndexEncryption.on);
      expect(SearchStore(db).indexedCount, _messages);
      expect(_readable(directory), isEmpty);
      final after = await _timings(db);
      db.dispose();
      expect(_readable(directory), isEmpty);

      final starts = <int>[];
      for (var i = 0; i < 5; i++) {
        final start = Stopwatch()..start();
        final again = await WeftDatabase.open(
          directoryOverride: directory.path,
          keys: keys,
        );
        starts.add(start.elapsedMicroseconds);
        expect(again.encryption, IndexEncryption.on);
        again.dispose();
      }
      starts.sort();
      // Printed before it is judged, so a failure shows its number.
      // ignore: avoid_print
      print(
        'BENCH index ${Platform.operatingSystem} $_messages msgs: conversion '
        '${clock.elapsedMilliseconds}ms, longest silence ${silence}ms, '
        'open with key '
        '${(starts[2] / 1000).toStringAsFixed(1)}ms\n'
        'BENCH plain $before\nBENCH encrypted $after',
      );
      expect(silence, lessThan(1000), reason: 'the app keeps drawing');
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}

Future<String> _timings(WeftDatabase db) async {
  final store = SearchStore(db);
  final out = <String>[];
  for (final word in ['plan', 'word77', _word]) {
    final times = <int>[];
    for (var i = 0; i < 5; i++) {
      final clock = Stopwatch()..start();
      await store.keywordSearch(word);
      times.add(clock.elapsedMicroseconds);
    }
    out.add(
      '$word first ${(times.first / 1000).toStringAsFixed(1)}ms then '
      '${((times..sort())[2] / 1000).toStringAsFixed(1)}ms',
    );
  }
  final clock = Stopwatch()..start();
  for (var i = 0; i < 50; i++) {
    db.raw.select(
      'SELECT * FROM search_message WHERE chat_id = ? '
      'ORDER BY timestamp DESC LIMIT 60 OFFSET ?',
      ['chat3', i * 60],
    );
  }
  return '${out.join(', ')}, 50 pages ${clock.elapsedMilliseconds}ms';
}

void _write(WeftDatabase db) {
  final random = Random(7);
  final insert = db.raw.prepare(
    'INSERT INTO search_message (event_id, room_id, chat_id, network, '
    'sender_id, timestamp, kind, body, sender_name, chat_title) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  );
  db.transaction(() {
    for (var i = 0; i < _messages; i++) {
      insert.execute([
        '\$event_$i',
        '!room${i % 200}:example.org',
        'chat${i % 200}',
        'whatsapp',
        '@peer${i % 500}:example.org',
        1700000000000 + i * 1000,
        'text',
        i == 7
            ? '$_word at noon'
            : [
                if (i % 20 == 0) 'plan',
                for (var j = 0; j < 11; j++) 'word${random.nextInt(20000)}',
              ].join(' '),
        'Peer ${i % 500}',
        'Chat ${i % 200}',
      ]);
    }
  });
  insert.close();
}

/// The files holding [_word] as it is, read a piece at a time.
List<String> _readable(Directory directory) {
  final found = <String>[];
  for (final file in directory.listSync().whereType<File>()) {
    final raf = file.openSync();
    var tail = '';
    while (true) {
      final chunk = raf.readSync(4 << 20);
      if (chunk.isEmpty) break;
      final text = tail + latin1.decode(chunk).toLowerCase();
      if (text.contains(_word.toLowerCase())) {
        found.add(p.basename(file.path));
        break;
      }
      tail = text.substring(max(0, text.length - _word.length));
    }
    raf.closeSync();
  }
  return found;
}
