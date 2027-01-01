import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/notifications/unified_push.dart';
import 'package:weft/services/notifications/waiting_pushes.dart';

/// Pushes that come while the message index does not open.
void main() {
  late Directory folder;
  late _Notice notice;
  late WaitingPushes waiting;

  /// Every process has its own; the folder is what they share.
  WaitingPushes another() => WaitingPushes(
    words: () => 'New message',
    notice: notice,
    folder: () async => folder,
  );

  setUp(() {
    folder = Directory.systemTemp.createTempSync('waiting-pushes');
    notice = _Notice();
    waiting = another();
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Map<String, Object?> push(int n, {String room = '!a:example.org'}) => {
    'room_id': room,
    'event_id': '\$event_$n',
    'unread': '$n',
    'sender_display_name': 'Ada Invented',
    'content_body': 'Zwetschgenkuchen at noon',
  };

  Future<List<Object?>> settled() async {
    final seen = <Object?>[];
    await another().settle((push) async => seen.add(push['event_id']));
    return seen;
  }

  test('one notice stands for all of them, until the index opens', () async {
    await waiting.add(push(1));
    await waiting.add(push(2));
    await waiting.add(push(2));
    expect(notice.standing, isTrue);

    expect(await settled(), ['\$event_1', '\$event_2']);
    expect(notice.standing, isFalse);
    // Once each.
    expect(await settled(), isEmpty);
  });

  test('one that comes while the app waits for the index waits too', () async {
    final container = ProviderContainer(
      overrides: [
        storesBootstrapProvider.overrideWith(
          (ref) => Completer<WeftStores>().future,
        ),
        waitingPushesProvider.overrideWithValue(waiting),
      ],
    );
    addTearDown(container.dispose);

    // The plugin's own notification would have a sound, and it would stay.
    await container
        .read(unifiedPushServiceProvider)
        .handle(utf8.encode(jsonEncode({'notification': push(1)})));

    expect(notice.standing, isTrue);
    expect(await settled(), ['\$event_1']);
  });

  test('nothing but ids is written down', () async {
    await waiting.add(push(1));
    final text = folder
        .listSync()
        .whereType<File>()
        .map((file) => file.readAsStringSync())
        .join();
    expect(text, contains(r'$event_1'));
    expect(text, isNot(contains('Ada')));
    expect(text, isNot(contains('Zwetschgenkuchen')));
  });

  test('a chat read elsewhere takes its own off', () async {
    await waiting.add(push(1));
    await waiting.add(push(2, room: '!b:example.org'));
    await waiting.add({'room_id': '!a:example.org', 'unread': '0'});
    expect(notice.standing, isTrue);
    await waiting.add({'room_id': '!b:example.org', 'unread': '0'});
    expect(notice.standing, isFalse);
    expect(await settled(), isEmpty);
  });

  test('one that fails does not keep the others', () async {
    await waiting.add(push(1));
    await waiting.add(push(2));
    final seen = <Object?>[];
    await waiting.settle((push) async {
      if (seen.isEmpty) {
        seen.add('failed');
        throw StateError('gone');
      }
      seen.add(push['event_id']);
    });
    expect(seen, ['failed', r'$event_2']);
  });

  test('a list cut off while it was written is no obstacle', () async {
    File(
      p.join(folder.path, 'waiting_pushes.json'),
    ).writeAsStringSync('[{"room_id"');
    await waiting.add(push(3));
    expect(await settled(), [r'$event_3']);
  });

  group('a boot', () {
    testWidgets('is tried again while the key store is silent, and says so '
        'once', (tester) async {
      var boots = 0;
      var told = 0;
      String? got;
      unawaited(
        bootWhenKeyAnswers<String>(
          () async => ++boots < 4 ? null : 'up',
          silent: () => boots < 4,
          within: const Duration(seconds: 15),
          onSilence: () async => told++,
        ).then((value) => got = value),
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 2));
      }
      expect(got, 'up');
      expect((boots, told), (4, 1));
    });

    testWidgets('gives up with the wake-up', (tester) async {
      var boots = 0;
      var done = false;
      unawaited(
        bootWhenKeyAnswers<String>(
          () async {
            boots++;
            return null;
          },
          silent: () => true,
          within: const Duration(seconds: 15),
        ).then((_) => done = true),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done, isTrue);
      final then = boots;
      await tester.pump(const Duration(minutes: 5));
      expect(boots, then);
    });

    test('that failed on something else is left at that', () async {
      var boots = 0;
      final got = await bootWhenKeyAnswers<String>(
        () async {
          boots++;
          return null;
        },
        silent: () => false,
        within: const Duration(seconds: 15),
      );
      expect(got, isNull);
      expect(boots, 1);
    });
  });
}

class _Notice implements NeutralNotice {
  bool standing = false;

  @override
  Future<void> show() async => standing = true;

  @override
  Future<void> cancel() async => standing = false;
}
