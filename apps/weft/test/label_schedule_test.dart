import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/labels.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/labels_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/attachment_fixtures.dart';

/// Active hours on labels: Work chats leave the inbox and go quiet outside
/// them, and the background push isolate reads the same verdict out of the
/// settings store that the inbox reads out of its providers.
void main() {
  // 2026-01-15 is a Thursday. Local time, whatever the machine's zone: the
  // schedule is stamped with the offset of the clock that wrote it.
  final thursdayEvening = DateTime(2026, 1, 15, 20);
  final thursdayMorning = DateTime(2026, 1, 15, 10);

  Chat chat(String id) => Chat(
    id: id,
    title: id,
    sources: [ChatSource(roomId: id, network: ChatNetwork.whatsapp)],
  );

  group('inbox', () {
    late WeftStores stores;
    late StubChatRepository repository;

    setUp(() {
      stores = WeftStores.inMemory();
      repository = StubChatRepository();
    });

    tearDown(() {
      repository.dispose();
      stores.dispose();
    });

    Future<ProviderContainer> start() async {
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          chatRepositoryProvider.overrideWithValue(repository),
          chatsProvider.overrideWith(
            (ref) =>
                Stream.value([chat('!work'), chat('!both'), chat('!other')]),
          ),
        ],
      );
      addTearDown(container.dispose);
      container
        ..listen(visibleChatsProvider, (_, _) {})
        ..listen(labelFilterProvider, (_, _) {});
      await container.read(chatsProvider.future);
      container.read(chatLabelsProvider.notifier)
        ..toggle(['!work', '!both'], 'Work')
        ..toggle(['!both'], 'Family');
      return container;
    }

    List<String> visible(ProviderContainer container) => [
      for (final c in container.read(visibleChatsProvider)) c.id,
    ];

    test('outside the hours a Work-only chat leaves the inbox', () async {
      await withClock(Clock.fixed(thursdayEvening), () async {
        final container = await start();
        container
            .read(labelSchedulesProvider.notifier)
            .set('Work', LabelSchedule());
        expect(visible(container), unorderedEquals(['!both', '!other']));
        expect(container.read(hiddenLabelsProvider), {'Work'});
      });
    });

    test('inside the hours it stays', () async {
      await withClock(Clock.fixed(thursdayMorning), () async {
        final container = await start();
        container
            .read(labelSchedulesProvider.notifier)
            .set('Work', LabelSchedule());
        expect(visible(container), hasLength(3));
        expect(container.read(hiddenLabelsProvider), isEmpty);
      });
    });

    test('picking the label shows its off-duty chats', () async {
      await withClock(Clock.fixed(thursdayEvening), () async {
        final container = await start();
        container
            .read(labelSchedulesProvider.notifier)
            .set('Work', LabelSchedule());
        container.read(labelFilterProvider.notifier).select('Work');
        expect(visible(container), unorderedEquals(['!work', '!both']));
      });
    });

    test('mute only keeps the chat in the inbox', () async {
      await withClock(Clock.fixed(thursdayEvening), () async {
        final container = await start();
        container
            .read(labelSchedulesProvider.notifier)
            .set('Work', LabelSchedule(hideOutside: false));
        expect(visible(container), hasLength(3));
      });
    });

    test('the background reads the same verdict from the store', () async {
      await withClock(Clock.fixed(thursdayEvening), () async {
        final container = await start();
        container
            .read(labelSchedulesProvider.notifier)
            .set('Work', LabelSchedule());

        final foreground = container.read(labelSchedulesBookProvider);
        final background = LabelSchedules.fromJson(
          labels: stores.settings.getJson(kChatLabelsKey),
          schedules: stores.settings.getJson(kLabelSchedulesKey),
        );
        for (final at in [thursdayEvening, thursdayMorning]) {
          for (final id in ['!work', '!both', '!other']) {
            expect(
              background.isMutedAt(id, at),
              foreground.isMutedAt(id, at),
              reason: '$id at $at',
            );
          }
        }
        expect(background.isMutedAt('!work', thursdayEvening), isTrue);
        expect(background.isMutedAt('!work', thursdayMorning), isFalse);
      });
    });

    test('the offset is stamped from the clock that wrote it', () async {
      await withClock(Clock.fixed(thursdayEvening), () async {
        final container = await start();
        container
            .read(labelSchedulesProvider.notifier)
            .set('Work', LabelSchedule(offsetMinutes: 999));
        expect(
          container.read(labelSchedulesProvider)['Work']?.offsetMinutes,
          thursdayEvening.timeZoneOffset.inMinutes,
        );
        container.read(labelSchedulesProvider.notifier).set('Work', null);
        expect(stores.settings.getJson(kLabelSchedulesKey), isNull);
      });
    });
  });

  group('LabelScheduleScreen', () {
    Future<WeftStores> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [storesProvider.overrideWithValue(stores)],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: const LabelScheduleScreen(label: 'Work'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return stores;
    }

    LabelSchedule? stored(WeftStores stores) =>
        LabelSchedules.schedulesFromJson(
          stores.settings.getJson(kLabelSchedulesKey),
        )['Work'];

    testWidgets('starts without hours, with nothing below the switch', (
      tester,
    ) async {
      final stores = await pump(tester);
      expect(find.text('Active hours'), findsOneWidget);
      expect(find.text('Hide from inbox'), findsNothing);
      expect(stored(stores), isNull);
    });

    testWidgets('switching on stores weekdays nine to six, hide and mute', (
      tester,
    ) async {
      final stores = await pump(tester);
      await tester.tap(find.text('Active hours'));
      await tester.pumpAndSettle();

      final schedule = stored(stores)!;
      expect(schedule.days, {1, 2, 3, 4, 5});
      expect(schedule.startMinute, 9 * 60);
      expect(schedule.endMinute, 18 * 60);
      expect(schedule.hideOutside, isTrue);
      expect(schedule.muteOutside, isTrue);
      expect(find.text('Hide from inbox'), findsOneWidget);
      expect(find.text('Mute notifications'), findsOneWidget);
    });

    testWidgets('each choice is its own switch, and days toggle', (
      tester,
    ) async {
      final stores = await pump(tester);
      await tester.tap(find.text('Active hours'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Hide from inbox'));
      await tester.pumpAndSettle();
      expect(stored(stores)!.hideOutside, isFalse);
      expect(stored(stores)!.muteOutside, isTrue);

      await tester.tap(find.text('Sat'));
      await tester.pumpAndSettle();
      expect(stored(stores)!.days, {1, 2, 3, 4, 5, 6});
    });
  });

  group('summary', () {
    testWidgets('folds weekdays into runs', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(labelScheduleSummary(context, null), 'Always on');
      expect(
        labelScheduleSummary(context, LabelSchedule()),
        'Mon–Fri, 9:00 AM–6:00 PM',
      );
      expect(
        labelScheduleSummary(
          context,
          LabelSchedule(days: {6, 7}, startMinute: 0, endMinute: 0),
        ),
        'Sat · Sun, all day',
      );
    });
  });
}
