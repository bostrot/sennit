/// The sheet between a date in a chat and an event in a calendar: what the
/// model suggests fills in, what the user typed stays, and nothing is written
/// before Save.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/native_calendar_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/event_sheet.dart';
import 'package:weft/services/agenda/agenda_service.dart';
import 'package:weft/services/agenda/event_detector.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft/services/ai/event_title.dart' show EventDetails;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/fake_native_calendar.dart';

class _FakeAgenda extends AgendaService {
  _FakeAgenda(super.ref, this.answer);

  final Completer<EventDetails>? answer;

  @override
  bool get suggests => answer != null;

  @override
  Future<EventDetails> detailsFor(
    WeftMessage message,
    AgendaCandidate candidate, {
    Iterable<WeftMessage> conversation = const [],
  }) => answer!.future;
}

void main() {
  final en = lookupAppL10n(const Locale('en'));
  final start = DateTime(2026, 12, 12, 18);
  final message = WeftMessage(
    eventId: r'$m1',
    roomId: '!r:x',
    network: ChatNetwork.whatsapp,
    senderId: '@whatsapp_tom:x',
    senderName: 'Tom',
    timestamp: DateTime(2026, 12, 10, 12),
    kind: MessageKind.text,
    isOwn: false,
    body: 'Grillen Samstag um 18 Uhr?',
  );
  final candidate = AgendaCandidate(
    start: start,
    hasTime: true,
    keywordMatched: false,
    title: 'Grillen',
  );

  late FakeNativeCalendar device;

  Future<void> pump(
    WidgetTester tester, {
    Completer<EventDetails>? answer,
  }) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesProvider.overrideWithValue(WeftStores.inMemory()),
          nativeCalendarProvider.overrideWithValue(device),
          agendaServiceProvider.overrideWith((ref) => _FakeAgenda(ref, answer)),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showEventSheet(
                  context,
                  message: message,
                  candidate: candidate,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump();
  }

  setUp(() => device = FakeNativeCalendar());

  testWidgets('the suggestion fills in, and nothing is saved before Save', (
    tester,
  ) async {
    final answer = Completer<EventDetails>();
    await pump(tester, answer: answer);
    expect(find.text(en.eventSheetSuggesting), findsOneWidget);

    answer.complete((
      title: 'Grillen bei Tom',
      place: 'Toms Garten',
      minutes: 180,
    ));
    await tester.pumpAndSettle();

    expect(find.text(en.eventSheetSuggested), findsOneWidget);
    expect(find.text('Grillen bei Tom'), findsOneWidget);
    expect(find.text('Toms Garten'), findsOneWidget);
    expect(device.stored, isEmpty, reason: 'a suggestion is not a save');

    await tester.tap(find.byKey(const ValueKey('event-save')));
    await tester.pumpAndSettle();
    final saved = device.stored.single;
    expect(saved.title, 'Grillen bei Tom');
    expect(saved.location, 'Toms Garten');
    expect(saved.start, start);
    expect(saved.end, start.add(const Duration(hours: 3)));
    expect(saved.inviteUid, messageEventUid(message));
  });

  testWidgets('what the user typed beats a late suggestion', (tester) async {
    final answer = Completer<EventDetails>();
    await pump(tester, answer: answer);
    await tester.enterText(find.byKey(const ValueKey('event-title')), 'BBQ');
    answer.complete((title: 'Grillen bei Tom', place: null, minutes: null));
    await tester.pumpAndSettle();
    expect(find.text('BBQ'), findsOneWidget);
    expect(find.text('Grillen bei Tom'), findsNothing);
  });

  testWidgets('without a model it says nothing is written yet', (tester) async {
    await pump(tester);
    await tester.pumpAndSettle();
    expect(find.text(en.eventSheetNotice), findsOneWidget);
    expect(find.text('Grillen'), findsOneWidget);
  });

  testWidgets('saving twice from one message moves one event', (tester) async {
    await pump(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('event-save')));
    await tester.pumpAndSettle();
    await pump(tester);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('event-title')), 'BBQ');
    await tester.tap(find.byKey(const ValueKey('event-save')));
    await tester.pumpAndSettle();
    expect(device.stored.single.title, 'BBQ');
  });

  testWidgets('without write access the button hands it to the calendar app', (
    tester,
  ) async {
    device.accessNow = CalendarAccess.notAsked;
    await pump(tester);
    await tester.pumpAndSettle();
    expect(find.text(en.eventSheetOpenApp), findsOneWidget);
    expect(find.text(en.commonSave), findsNothing);
  });

  testWidgets('the event can go into another calendar', (tester) async {
    await pump(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('event-calendar')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Work (me@work.example)').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('event-save')));
    await tester.pumpAndSettle();
    expect(device.stored.single.calendarId, 'work');
  });

  testWidgets('the picker names each calendar with its account', (
    tester,
  ) async {
    device = FakeNativeCalendar(
      calendars: const [
        DeviceCalendarInfo(
          id: 'local',
          name: 'My calendar',
          account: 'My calendar',
          accountType: 'LOCAL',
          localOnly: true,
          primary: true,
        ),
        DeviceCalendarInfo(
          id: 'google',
          name: 'Eric',
          account: 'eric@gmail.example',
          accountType: 'com.google',
          primary: true,
        ),
      ],
    );
    await pump(tester);
    await tester.pumpAndSettle();
    // The Google calendar is the default, not the local one listed first.
    expect(find.text('Eric (Google)'), findsOneWidget);
    expect(find.byKey(const ValueKey('event-calendar-hint')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('event-calendar')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.text('My calendar (${en.calendarAccountOnPhone})').last,
    );
    await tester.pumpAndSettle();
    expect(find.text(en.eventSheetLocalOnly), findsOneWidget);
  });

  testWidgets('the picked calendar is remembered for next time', (
    tester,
  ) async {
    await pump(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('event-calendar')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Work').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('event-save')));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.text('open')),
    );
    expect(container.read(nativeCalendarChoiceProvider).targetId, 'work');
  });

  testWidgets('a save the calendar did not keep says so and stays open', (
    tester,
  ) async {
    device.dropWrites = true;
    await pump(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('event-save')));
    await tester.pumpAndSettle();
    expect(find.text(en.eventSheetNotSaved), findsOneWidget);
    expect(find.text(en.chatInviteSaved), findsNothing);
    expect(find.textContaining('Saved in'), findsNothing);
    expect(find.byKey(const ValueKey('event-open-app')), findsOneWidget);
  });

  testWidgets('a saved event can be opened in the calendar', (tester) async {
    await pump(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('event-save')));
    await tester.pumpAndSettle();
    expect(find.text(en.chatInviteSavedIn('Familie')), findsOneWidget);
    await tester.tap(find.text(en.commonOpen));
    await tester.pumpAndSettle();
    expect(device.opened, [device.stored.single.id]);
  });

  testWidgets('with only phone-kept calendars the calendar app leads', (
    tester,
  ) async {
    device = FakeNativeCalendar(
      calendars: const [
        DeviceCalendarInfo(
          id: 'local',
          name: 'My calendar',
          accountType: 'LOCAL',
          localOnly: true,
          primary: true,
        ),
      ],
    );
    await pump(tester);
    await tester.pumpAndSettle();
    expect(find.text(en.eventSheetNoSyncedCalendar), findsOneWidget);
    final lead = tester.widget<ButtonStyleButton>(
      find.byKey(const ValueKey('event-open-app')),
    );
    expect(lead, isA<FilledButton>());
    expect(find.byKey(const ValueKey('event-save')), findsOneWidget);
  });
}
