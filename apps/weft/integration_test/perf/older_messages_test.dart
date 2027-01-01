import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:weft/app/design_strings.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/history_footer.dart';
import 'package:weft/features/chat/message_bubble.dart';
import 'package:weft_design/weft_design.dart';

import '../../test/support/account_server.dart';

/// Scrolls one person's chat over seven networks back to its first message on
/// a real device: the real client and its database, against a server inside
/// the test that takes its time to answer. Every message is invented.
///
///     flutter drive --profile --no-dds -d DEVICE \
///       --driver test_driver/perf_driver.dart \
///       --target integration_test/perf/older_messages_test.dart
///
/// It fails when a message is missing, there twice or out of order, when the
/// scroll ends at the button, or when the list jumps, and it prints the frame
/// times. With `SHOTS=true` it stands still at each `SHOT name` line.
const _shots = bool.fromEnvironment('SHOTS');

/// A simulator only runs the debug build, which is many times slower.
const _patience = Duration(minutes: kDebugMode ? 15 : 4);
const _language = String.fromEnvironment('LANGUAGE', defaultValue: 'en');

/// Network, messages, hours between two.
const _rooms = [
  ('matrix', 260, 7),
  ('whatsapp', 700, 5),
  ('signal', 300, 11),
  ('telegram', 40, 60),
  ('discord', 25, 90),
  ('instagram', 170, 13),
  ('slack', 5, 200),
];

const _lines = [
  'Did you find the tent poles?',
  'Yes, behind the shelf in the cellar.',
  'Great 🙌',
  'The bus leaves at nine, so let us meet ten minutes earlier at the fountain '
      'and get something for breakfast on the way.',
  'ok',
  'I will bring the map and the stove.',
  'How was the concert?',
  'Loud, long and lovely. The second half was the better one.',
  'See you there',
  'Can you water the plants until Sunday?',
];

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets(
    'seven networks scroll back to the first message',
    (tester) async {
      await initializeDateFormatting();
      final now = DateTime.now();
      final server = AccountServer()
        ..historyDelay = const Duration(milliseconds: 150);
      final all = <({String id, int at})>[];
      for (final (r, (network, count, hours)) in _rooms.indexed) {
        final room = server.addRoom(
          FakeRoom(
            '!$network:example.org',
            peer: network == 'matrix'
                ? '@sam:example.org'
                : '@${network}_1:example.org',
            name: 'Sam Rivers',
            encrypted: network == 'matrix',
            network: network == 'matrix' ? null : network,
            window: 10,
            messages: 0,
          ),
        );
        for (var i = 0; i < count; i++) {
          final at = now
              .subtract(Duration(hours: (count - i) * hours, minutes: 7 * r))
              .millisecondsSinceEpoch;
          final id = '\$${network}_$i';
          room.timeline.add({
            'type': 'm.room.message',
            'sender': i % 3 == 1 ? accountUser : room.peer,
            'event_id': id,
            'origin_server_ts': at,
            'content': {
              'msgtype': 'm.text',
              'body': _lines[(i * 7 + r) % _lines.length],
            },
          });
          all.add((id: id, at: at));
        }
      }
      all.sort((a, b) => b.at.compareTo(a.at));

      // As 1.0.51 left it: read back a way, one more sync, and started again.
      late FakeDevice phone;
      late String chatId;
      await tester.runAsync(() async {
        phone = await FakeDevice.signIn(server, 'phone', oldStore: true);
        await phone.catchUp();
        String peer(int i) => server.rooms.values.elementAt(i).peer;
        for (var i = 1; i < _rooms.length; i++) {
          await phone.repository.mergeHandles(peer(0), peer(i));
        }
        final chat = (await phone.chats).singleWhere((c) => c.isMerged);
        expect(chat.networks, hasLength(_rooms.length));
        chatId = chat.id;
        final timeline = await phone.repository.timelineFor(chatId);
        for (var i = 0; i < 6; i++) {
          await timeline.loadMoreUntilVisibleGrowth();
        }
        final signal = server.rooms['!signal:example.org']!;
        server.write(signal.id, r'$signal_new');
        signal.timeline.last
          ..['type'] = 'm.room.message'
          ..['origin_server_ts'] = now.millisecondsSinceEpoch
          ..['content'] = {'msgtype': 'm.text', 'body': 'Are you back?'};
        all.insert(0, (id: r'$signal_new', at: now.millisecondsSinceEpoch));
        await phone.catchUp();
        phone = await phone.restart();
        await phone.catchUp();
      });
      addTearDown(phone.close);

      final container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(phone.repository),
          storesProvider.overrideWithValue(phone.stores),
          storesBootstrapProvider.overrideWith((ref) async => phone.stores),
          catchingUpProvider.overrideWith((ref) => Stream.value(false)),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: const Locale(_language),
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: const WeftAppearance(seed: Color(0xFF00A884)).themeFor(
              Brightness.light,
              surface: WeftSurface.touch,
              pointer: false,
            ),
            builder: (context, child) => WeftDesignStringsScope(
              strings: weftDesignStringsFrom(context.l10n),
              child: child ?? const SizedBox.shrink(),
            ),
            home: ChatView(chatId: chatId),
          ),
        ),
      );
      await _run(tester, const Duration(seconds: 2));

      final timeline = await phone.repository.timelineFor(chatId);
      final list = find
          .descendant(
            of: find.byType(ChatView),
            matching: find.byType(Scrollable),
          )
          .first;
      final position = tester.state<ScrollableState>(list).position;
      final seen = <String>{};
      void look() => seen.addAll([
        for (final b in tester.widgetList<MessageBubble>(
          find.byType(MessageBubble, skipOffstage: false),
        ))
          b.message.eventId,
      ]);
      HistoryState? top() => tester
          .widgetList<HistoryFooter>(find.byType(HistoryFooter))
          .firstOrNull
          ?.state;
      Future<void> shot(String name) async {
        // ignore: avoid_print
        print('SHOT $name');
        if (_shots) await _run(tester, const Duration(seconds: 4));
      }

      look();
      await shot('start');
      var offered = 0;
      var waited = 0;
      var jumps = 0;
      var frames = 0;
      final clock = Stopwatch()..start();
      // One steady pull after the other, as a thumb does it, and every bubble
      // on the way is looked at: `seen` is what a reader saw, not what was
      // loaded.
      Future<void> scroll() async {
        while (clock.elapsed < _patience) {
          if (top() == HistoryState.bridgedBeginning) return;
          final gesture = await tester.startGesture(tester.getCenter(list));
          for (var i = 0; i < 12; i++) {
            final before = position.pixels;
            await gesture.moveBy(const Offset(0, 60));
            await tester.pump(const Duration(milliseconds: 16));
            frames++;
            if (position.pixels < before - 1) jumps++;
            look();
          }
          await gesture.up();
          await tester.pump(const Duration(milliseconds: 16));
          look();
          if (top() == HistoryState.more) offered++;
          if (top() == HistoryState.loading) waited++;
        }
      }

      await binding.watchPerformance(scroll, reportKey: 'older_messages');
      final summary = (binding.reportData!['older_messages']! as Map)
          .cast<String, Object?>();
      await shot('beginning');

      final view = timeline.view();
      final shown = [for (final m in view.messages) m.eventId];
      // ignore: avoid_print
      print(
        'OLDER ${jsonEncode({
          'platform': defaultTargetPlatform.name,
          'mode': kProfileMode
              ? 'profile'
              : kDebugMode
              ? 'debug'
              : 'release',
          'server': all.length,
          'loaded': shown.length,
          'distinct': shown.toSet().length,
          'seen': seen.length,
          'button': offered,
          'waited': waited,
          'jumps': jumps,
          'frames': frames,
          'seconds': clock.elapsed.inSeconds,
          for (final key in ['90th_percentile_frame_build_time_millis', '99th_percentile_frame_build_time_millis', 'worst_frame_build_time_millis', 'missed_frame_build_budget_count', '90th_percentile_frame_rasterizer_time_millis', 'frame_count']) key: summary[key],
        })}',
      );
      expect(top(), HistoryState.bridgedBeginning);
      expect(shown, [for (final e in all) e.id]);
      expect(seen, {for (final e in all) e.id});
      expect(offered, 0, reason: 'the scroll ended at the button');
      expect(jumps, 0, reason: 'the list jumped');
    },
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

/// Lets real frames run for [duration].
Future<void> _run(WidgetTester tester, Duration duration) async {
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}
