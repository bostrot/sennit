/// The start tab on two devices of one account: every kind of question it and
/// its page "Nobody forgotten" ask, answered on one and gone on the other.
///
/// Two real in-memory stores sync through one map standing in for the account
/// data, as in `todo_sync_test.dart`.
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/ai_features.dart';
import 'package:weft/app/now_ai_providers.dart';
import 'package:weft/app/now_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/services/now/now_forgotten.dart';
import 'package:weft/services/now/now_marks.dart';
import 'package:weft/services/now/now_web.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore;
import 'package:weft_sync/weft_sync.dart';

import 'support/now_fixtures.dart';

class _Channel implements SyncChannel {
  _Channel(this.data);
  final Map<String, Map<String, Object?>> data;
  static int writes = 0;

  @override
  Future<String?> backupSecret() async =>
      base64.encode(List<int>.generate(32, (i) => i));

  @override
  Map<String, Object?>? read(String type) => data[type];

  @override
  Future<Map<String, Object?>?> fetch(String type) async => data[type];

  @override
  Future<void> write(String type, Map<String, Object?> content) async {
    writes++;
    data[type] = jsonDecode(jsonEncode(content)) as Map<String, Object?>;
  }
}

/// What time it is on every device.
var _time = nowClock;

/// One device: its store, its chats, the start tab's providers and its sync.
class _Device {
  _Device(this.name, Map<String, Map<String, Object?>> server) {
    sync = DeviceSync(
      channel: _Channel(server),
      local: StoreSyncLocal(
        stores,
        onSettingsChanged: () =>
            ref.read(settingsRevisionProvider.notifier).bump(),
        onMergesChanged: () {},
        chats: () => repository.chats,
        now: () => _time,
      ),
      deviceId: name,
      now: () => _time.millisecondsSinceEpoch,
    );
  }

  final String name;
  final WeftStores stores = WeftStores.inMemory();
  final repository = NowChatRepository([...nowScene(), ...nowForgottenScene()]);
  late final DeviceSync sync;
  late WidgetRef ref;

  SettingsStore get settings => stores.settings;

  Widget get app => ProviderScope(
    key: ValueKey(name),
    overrides: [
      chatRepositoryProvider.overrideWithValue(repository),
      clockProvider.overrideWithValue(() => _time),
      storesProvider.overrideWithValue(stores),
      storesBootstrapProvider.overrideWith((ref) async => stores),
    ],
    child: Consumer(
      builder: (context, ref, _) {
        this.ref = ref;
        ref
          ..watch(nowRoundProvider)
          ..watch(nowForgottenProvider);
        return const SizedBox.shrink();
      },
    ),
  );

  /// Whom the start tab asks about.
  Set<String> get asked => {
    for (final chat in ref.read(nowRoundProvider)!.queue.waiting) chat.title,
  };

  int get done => ref.read(nowRoundProvider)!.done.length;
  int get later => ref.read(nowRoundProvider)!.queue.later;

  /// The rows of "Nobody forgotten".
  Set<String> get owed => {for (final row in _rows) row.id};
  List<NowOwed> get _rows => ref.read(nowForgottenProvider);

  Chat chat(String title) =>
      repository.chats.firstWhere((chat) => chat.title == title);

  VoidCallback putOff(String title, {int hours = 5}) => markOnNow(
    ref,
    chat(title),
    NowMarkKind.later,
    until: _time.add(Duration(hours: hours)),
  );

  VoidCallback needsNone(String title) =>
      markOnNow(ref, chat(title), NowMarkKind.noAnswer);

  VoidCallback leaveOut(String id) =>
      leaveOutOfNow(ref, _rows.firstWhere((row) => row.id == id));
}

void main() {
  const everyone = {'Nora Lind', 'Theo Falk', 'Ida Holm'};
  const sofia = 'answer/!sofia:example.org';
  const photos = 'todo/photos';
  const mara = 'quiet/!mara:example.org';
  const jonas = 'quiet/!jonas:example.org';

  late Map<String, Map<String, Object?>> server;
  late _Device phone;
  late _Device desk;
  late List<_Device> devices;

  setUp(() {
    server = {};
    _time = nowClock;
    phone = _Device('phone', server);
    desk = _Device('desk', server);
    devices = [phone, desk];
  });

  tearDown(() {
    for (final device in devices) {
      device.stores.dispose();
    }
  });

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      Column(children: [for (final device in devices) device.app]),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> run(WidgetTester tester, _Device device) async {
    expect(await tester.runAsync(device.sync.run), SyncOutcome.synced);
    await tester.pump();
    await tester.pump();
  }

  /// Every device, often enough that each has seen what the others wrote.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      for (final device in devices) {
        await run(tester, device);
      }
    }
  }

  testWidgets('put off on one, put off on the other until then', (
    tester,
  ) async {
    await show(tester);
    expect(desk.asked, everyone);
    phone.putOff('Nora Lind');
    await settle(tester);
    expect(phone.asked, {'Theo Falk', 'Ida Holm'});
    expect(desk.asked, {'Theo Falk', 'Ida Holm'});
    // Counted as dealt with there too, and as coming back.
    expect((desk.done, desk.later), (1, 1));

    _time = _time.add(const Duration(hours: 6));
    for (final device in devices) {
      device.ref.invalidate(nowRoundProvider);
    }
    await settle(tester);
    expect(phone.asked, everyone);
    expect(desk.asked, everyone);
  });

  testWidgets('no answer needed, until they write again', (tester) async {
    await show(tester);
    desk.needsNone('Theo Falk');
    await settle(tester);
    expect(phone.asked, {'Nora Lind', 'Ida Holm'});

    for (final device in devices) {
      device.repository.chats = [
        for (final chat in device.repository.chats)
          if (chat.title == 'Theo Falk')
            nowChat(
              'theo',
              'Theo Falk',
              'Or on Sunday?',
              event: r'$sunday',
              ago: Duration.zero,
            )
          else
            chat,
      ];
    }
    await settle(tester);
    expect(phone.asked, everyone);
    expect(desk.asked, everyone);
  });

  testWidgets('Undo takes it back on both', (tester) async {
    await show(tester);
    final undo = phone.needsNone('Nora Lind');
    await settle(tester);
    expect(desk.asked, isNot(contains('Nora Lind')));
    undo();
    await settle(tester);
    expect(phone.asked, everyone);
    expect(desk.asked, everyone);
  });

  testWidgets('every kind of row of "Nobody forgotten" goes on both', (
    tester,
  ) async {
    fillNowForgotten(phone.settings);
    await show(tester);
    await settle(tester);
    for (final (i, id) in [sofia, photos, mara, jonas].indexed) {
      expect(desk.owed, contains(id));
      // From either side.
      final undo = devices[i % 2].leaveOut(id);
      await settle(tester);
      expect(phone.owed, isNot(contains(id)));
      expect(desk.owed, isNot(contains(id)));
      undo();
      await settle(tester);
      expect(phone.owed, contains(id));
      expect(desk.owed, contains(id));
    }
    // Somebody heard from lately has a birthday row of their own.
    for (final device in devices) {
      device.repository.chats = [
        for (final chat in device.repository.chats)
          if (chat.title == 'Mara Reyes')
            nowChat(
              'mara',
              'Mara Reyes',
              'See you soon',
              ago: const Duration(days: 5),
              own: true,
              unread: 0,
            )
          else
            chat,
      ];
    }
    await settle(tester);
    const birthday = 'birthday/!mara:example.org';
    expect(desk.owed, contains(birthday));
    phone.leaveOut(birthday);
    await settle(tester);
    expect(desk.owed, isNot(contains(birthday)));
  });

  testWidgets('a to-do done on one is done on the other', (tester) async {
    fillNowForgotten(phone.settings);
    await show(tester);
    await settle(tester);
    expect(desk.owed, contains(photos));
    desk.ref.read(todoListProvider.notifier).setDone('photos', done: true);
    await settle(tester);
    expect(phone.owed, isNot(contains(photos)));
    expect(phone.ref.read(todoListProvider).single.done, isTrue);
  });

  testWidgets('the offer of "Good to know" is answered once', (tester) async {
    const feature = AiFeatureSwitch.goodToKnow;
    await show(tester);
    answerGoodToKnow(phone.ref, on: false);
    await settle(tester);
    expect(desk.ref.read(aiFeatureSwitchedOffProvider(feature)), isTrue);
    answerGoodToKnow(desk.ref, on: true);
    await settle(tester);
    expect(phone.ref.read(aiFeatureSwitchedOffProvider(feature)), isFalse);
  });

  testWidgets('a chat merged on one device only, or as another person', (
    tester,
  ) async {
    // Every device names a merged chat for itself.
    Chat merged(String name) {
      final nora = nowScene()[1];
      return Chat(
        id: 'merged:$name',
        title: nora.title,
        unreadCount: 1,
        sources: [
          const ChatSource(
            roomId: '!nora-telegram:example.org',
            network: ChatNetwork.telegram,
          ),
          ...nora.sources,
        ],
        lastMessage: nora.lastMessage,
      );
    }

    final laptop = _Device('laptop', server);
    devices.add(laptop);
    phone.repository.chats = [merged('a')];
    desk.repository.chats = [merged('b')];
    laptop.repository.chats = [nowScene()[1]];
    await show(tester);
    for (final device in devices) {
      expect(device.asked, {'Nora Lind'}, reason: device.name);
    }
    phone.needsNone('Nora Lind');
    await settle(tester);
    for (final device in devices) {
      expect(device.asked, isEmpty, reason: device.name);
    }
  });

  testWidgets('answered on both without a connection, nothing is lost', (
    tester,
  ) async {
    await show(tester);
    await settle(tester);
    phone
      ..needsNone('Ida Holm')
      ..needsNone('Nora Lind')
      ..putOff('Theo Falk', hours: 1);
    _time = _time.add(const Duration(minutes: 1));
    desk
      ..putOff('Nora Lind')
      ..putOff('Theo Falk', hours: 8);
    await settle(tester);
    expect(phone.asked, isEmpty);
    expect(desk.asked, isEmpty);
    // "No answer needed" before a later "Tonight", and the later of two.
    for (final device in devices) {
      final marks = NowMarkStore.read(device.settings);
      expect(marks['!nora:example.org']!.kind, NowMarkKind.noAnswer);
      expect(
        marks['!theo:example.org']!.until!.isAfter(
          _time.add(const Duration(hours: 7)),
        ),
        isTrue,
      );
      expect(marks, hasLength(3));
    }
    expect(NowMarkStore.read(phone.settings), NowMarkStore.read(desk.settings));
  });

  testWidgets('what each had answered before is put together', (tester) async {
    // As the version before kept them, on each device for itself.
    await show(tester);
    phone.needsNone('Nora Lind');
    desk
      ..needsNone('Theo Falk')
      ..leaveOut(sofia);
    await settle(tester);
    for (final device in devices) {
      expect(device.asked, {'Ida Holm'}, reason: device.name);
      expect(device.owed, isNot(contains(sofia)), reason: device.name);
    }
    // Nothing was done to a chat for it.
    for (final device in devices) {
      expect(device.repository.calls, isEmpty);
    }

    // Nor does a new sign-in ask again.
    final tablet = _Device('tablet', server);
    devices.add(tablet);
    await show(tester);
    await settle(tester);
    expect(tablet.asked, {'Ida Holm'});
    expect(tablet.owed, isNot(contains(sofia)));
  });

  testWidgets('the server is told no word and no name, and little', (
    tester,
  ) async {
    await show(tester);
    phone
      ..needsNone('Nora Lind')
      ..leaveOut(jonas);
    await settle(tester);
    final held = jsonEncode(server);
    for (final word in ['Nora', 'nora', 'clinic', 'now.mark', 'no_answer']) {
      expect(held, isNot(contains(word)));
    }
    // Not even inside: ids and times are all there is.
    for (final MapEntry(:key, :value) in phone.settings.all().entries) {
      if (!key.startsWith(NowMarkStore.prefix)) continue;
      expect(
        (jsonDecode(value) as Map).keys,
        everyElement(isIn(['kind', 'event', 'sent', 'until'])),
      );
    }

    // And with nothing new, nothing is written.
    _Channel.writes = 0;
    await settle(tester);
    expect(_Channel.writes, 0);

    // Months later it is gone from the devices, and from the shared copy
    // with the next change.
    _time = _time.add(const Duration(days: 61));
    await settle(tester);
    expect(_Channel.writes, 0);
    phone.settings.setString('appearance.theme_mode', 'dark');
    await settle(tester);
    for (final device in devices) {
      expect(NowMarkStore.read(device.settings), isEmpty);
      expect(
        device.stores.syncState.load().map((row) => row.key),
        everyElement(isNot(contains('now.mark'))),
      );
    }
  });

  testWidgets('a text message is this phone\'s own question', (tester) async {
    final sms = Chat(
      id: 'sms:thread:4',
      title: 'Old Friend',
      unreadCount: 1,
      sources: const [
        ChatSource(roomId: 'sms:thread:4', network: ChatNetwork.sms),
      ],
      lastMessage: WeftMessage(
        eventId: 'sms:msg:7',
        roomId: 'sms:thread:4',
        network: ChatNetwork.sms,
        senderId: '+15550100',
        senderName: 'Old Friend',
        timestamp: nowClock.subtract(const Duration(minutes: 20)),
        kind: MessageKind.text,
        isOwn: false,
        body: 'Are you home?',
      ),
    );
    for (final device in devices) {
      device.repository.chats = [sms];
    }
    await show(tester);
    phone.needsNone('Old Friend');
    await settle(tester);
    expect(phone.asked, isEmpty);
    // The same number is somebody else there.
    expect(desk.asked, {'Old Friend'});
  });

  group('in Sennit Web', () {
    late SettingsStore browser;
    late NowAnswerMirror mirror;

    setUp(() {
      final tab = WeftStores.inMemory();
      addTearDown(tab.dispose);
      browser = tab.settings;
      mirror = NowAnswerMirror(
        browser,
        // As the phone answers the browser.
        (rows) async => saveNowAnswers(
          phone.settings,
          (jsonDecode(jsonEncode({'rows': rows})) as Map).cast(),
        ),
      );
    });

    String mark(NowMarkKind kind, {int? hours}) => jsonEncode(
      NowMark(
        kind: kind,
        eventId: r'$nora',
        sentAt: nowClock,
        until: hours == null ? null : nowClock.add(Duration(hours: hours)),
      ).toJson(),
    );
    const key = '${NowMarkStore.prefix}!nora:example.org';

    test('answers and what takes them back reach the phone', () async {
      mirror.start({'appearance.theme_mode': 'dark'});
      browser
        ..setString(key, mark(NowMarkKind.later, hours: 5))
        ..setString('todo.item.photos', '{"done":true}')
        ..setString('ai.llm_base_url', 'https://example.org');
      await mirror.push();
      expect(phone.settings.getString(key), isNotNull);
      expect(phone.settings.getString('todo.item.photos'), '{"done":true}');
      // No other setting is the browser's to change.
      expect(phone.settings.getString('ai.llm_base_url'), isNull);
      browser.remove(key);
      await mirror.push();
      expect(phone.settings.getString(key), isNull);
    });

    test('the phone is not told what it said', () async {
      var sent = 0;
      final quiet = NowAnswerMirror(browser, (_) async => sent++);
      final row = mark(NowMarkKind.noAnswer);
      quiet.start({key: row});
      browser.setString(key, row);
      await quiet.push();
      quiet.take({key: null});
      browser.remove(key);
      await quiet.push();
      expect(sent, 0);
    });

    test('what the phone dropped meanwhile does not come back', () async {
      browser.setString('todo.item.old', '{}');
      mirror.start({key: mark(NowMarkKind.noAnswer)});
      await mirror.push();
      expect(browser.getString('todo.item.old'), isNull);
      expect(phone.settings.getString('todo.item.old'), isNull);
    });

    test('the phone\'s own answer to the same question counts too', () {
      phone.settings.setString(key, mark(NowMarkKind.noAnswer));
      saveNowAnswers(phone.settings, {
        'rows': {key: mark(NowMarkKind.later, hours: 5)},
      });
      expect(phone.settings.getString(key), mark(NowMarkKind.noAnswer));
    });

    test('and nothing else is taken', () {
      for (final other in ['lock.enabled', 'ai.llm_base_url', 'web.paired']) {
        expect(
          () => saveNowAnswers(phone.settings, {
            'rows': {other: 'x'},
          }),
          throwsArgumentError,
        );
      }
    });
  });
}
