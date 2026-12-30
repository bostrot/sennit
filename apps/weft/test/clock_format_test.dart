// Times follow the device's 12- or 24-hour setting.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/invite_time_picker.dart';
import 'package:weft/features/chat/media_window.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/services/agenda/ics_calendar.dart';
import 'package:weft/services/attachments/media_windows.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';

/// `intl` puts a narrow no-break space before AM and PM.
String plain(String text) => text.replaceAll('\u202f', ' ');

/// Every time of day on screen, with its AM or PM.
List<String> timesOnScreen(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(find.byType(Text)))
    if (text.data case final data?)
      if (RegExp(r'^\d{1,2}:\d\d( [AP]M)?$').hasMatch(plain(data))) plain(data),
];

void main() {
  setUpAll(() async {
    await initializeDateFormatting();
  });
  tearDown(() => applyClockFormat(use24Hour: true));

  final afternoon = DateTime(2026, 12, 23, 15, 30);

  group('clockFormat', () {
    test('is a 24-hour clock when the device has one', () {
      applyClockFormat(use24Hour: true);
      expect(clockFormat('en').format(afternoon), '15:30');
      expect(
        DateFormat.MMMEd('en').addClock().format(afternoon),
        'Wed, Dec 23 15:30',
      );
    });

    test('is AM and PM in English when it does not', () {
      applyClockFormat(use24Hour: false);
      expect(plain(clockFormat('en').format(afternoon)), '3:30 PM');
      expect(
        plain(DateFormat.MMMEd('en').addClock().format(afternoon)),
        'Wed, Dec 23 3:30 PM',
      );
    });

    test('stays 24-hour in languages that never write AM and PM', () {
      applyClockFormat(use24Hour: false);
      for (final locale in ['de', 'fr', 'es', 'pt', 'zh']) {
        expect(clockFormat(locale).format(afternoon), '15:30', reason: locale);
      }
    });
  });

  test('an inbox time is rewritten when the setting changes', () {
    String? label() => formatInboxTime(
      afternoon,
      now: afternoon.add(const Duration(hours: 1)),
      justNow: 'Now',
    );
    expect(label(), '15:30');
    applyClockFormat(use24Hour: false);
    expect(plain(label()!), '3:30 PM');
  });

  test('a busy time up to midnight ends at 12:00 AM, not 24:00', () {
    applyClockFormat(use24Hour: false);
    final span = describeBusyOnDay(
      BusyBlock(start: DateTime(2030, 3, 4, 22), end: DateTime(2030, 3, 5, 2)),
      DateTime(2030, 3, 4),
      'all day',
    );
    expect(plain(span), '10:00 PM–12:00 AM');
  });

  for (final (name, screen) in [
    ('the inbox', const InboxShell()),
    ('an open chat', const ChatView(chatId: 'merged:anna')),
  ]) {
    testWidgets('$name follows the setting, also while it is open', (
      tester,
    ) async {
      final platform = tester.platformDispatcher
        ..alwaysUse24HourFormatTestValue = false;
      addTearDown(platform.clearAlwaysUse24HourTestValue);
      await pumpWeft(
        tester,
        screen,
        size: const Size(400, 900),
        deviceClock: true,
      );
      expect(timesOnScreen(tester), isNotEmpty);
      expect(timesOnScreen(tester), everyElement(endsWith('M')));

      // Off to the system's settings and back.
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      platform.alwaysUse24HourFormatTestValue = true;
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle(const Duration(milliseconds: 50));
      expect(timesOnScreen(tester), isNotEmpty);
      expect(timesOnScreen(tester), everyElement(isNot(endsWith('M'))));
    });

    // "10:45 PM" is wider than "22:45": nothing may overflow for it.
    for (final (surface, size, scale) in const [
      (WeftSurface.touch, Size(320, 700), 1.0),
      (WeftSurface.touch, Size(320, 700), 2.0),
      (WeftSurface.touch, Size(1200, 800), 2.0),
      (WeftSurface.mac, Size(1000, 700), 1.0),
      (WeftSurface.mac, Size(1000, 700), 1.5),
    ]) {
      testWidgets('$name fits AM and PM on ${surface.name}, '
          '${size.width.toInt()} wide at ${scale}x', (tester) async {
        final platform = tester.platformDispatcher
          ..alwaysUse24HourFormatTestValue = false;
        addTearDown(platform.clearAlwaysUse24HourTestValue);
        await pumpWeft(
          tester,
          screen,
          size: size,
          surface: surface,
          deviceClock: true,
          variant: WeftGoldenVariant(name: 'clock', textScale: scale),
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a media window follows the setting', (tester) async {
    final platform = tester.platformDispatcher
      ..alwaysUse24HourFormatTestValue = false;
    addTearDown(platform.clearAlwaysUse24HourTestValue);
    final previous = Intl.defaultLocale;
    addTearDown(() => Intl.defaultLocale = previous);
    await tester.pumpWidget(
      ProviderScope(
        child: MediaWindowApp(
          request: MediaWindowRequest(
            path: '/nowhere/report.zip',
            kind: MessageKind.file,
            fileName: 'report.zip',
            sender: 'Anna',
            timestamp: afternoon,
          ),
          onClose: () async {},
        ),
      ),
    );
    await tester.pump();
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => plain(t.data ?? ''));
    expect(texts, contains('Dec 23, 2026 3:30 PM'));
  });
}
