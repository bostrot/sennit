/// The invitation card in a chat: accepting saves a device event that then
/// follows the invitation, the sender can call it off, and an answer to an
/// invitation from across a bridge goes back as text in the replier's
/// language.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/native_calendar_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/fake_native_calendar.dart';
import 'support/seeded_repository.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  final start = DateTime(2026, 8, 22, 19, 30);

  WeftMessage inviteMessage({
    required String uid,
    bool own = false,
    bool cancelled = false,
  }) =>
      seededMessage(
        eventId: r'$invite',
        body: '📅 Grillen',
        isOwn: own,
        minutesAgo: 5,
      ).copyWith(
        calendarInvite: CalendarInvite(
          uid: uid,
          title: 'Grillen',
          start: start,
          cancelled: cancelled,
        ),
      );

  late DemoChatRepository demo;
  late WeftStores stores;
  late FakeNativeCalendar device;
  late SeededChatRepository repository;
  late List<String> opened;

  setUp(() {
    clearMessageDocumentCache();
    demo = DemoChatRepository(uploadTick: Duration.zero);
    stores = WeftStores.inMemory();
    device = FakeNativeCalendar();
    opened = [];
  });
  tearDown(() => demo.dispose());

  Future<void> pump(
    WidgetTester tester,
    WeftMessage message, {
    Size size = const Size(900, 1400),
    Locale locale = const Locale('en'),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    repository = SeededChatRepository(demo, messages: [message]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          storesProvider.overrideWithValue(stores),
          nativeCalendarProvider.overrideWithValue(device),
          openInCalendarAppProvider.overrideWithValue(({
            required title,
            required start,
            required chooserTitle,
            end,
            allDay = false,
            uid,
            location,
            description,
            origin,
          }) async {
            opened.add('$title|${start.toIso8601String()}|$uid|$chooserTitle');
            expect(origin, isNotNull);
          }),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          locale: locale,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          theme: WeftTheme.build(),
          home: const ChatView(chatId: 'seeded:chat'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('accepting saves the event under the invitation uid', (
    tester,
  ) async {
    await pump(tester, inviteMessage(uid: 'weft-1@weft.bostrot.com'));
    await tester.tap(find.text(en.commonAccept));
    await tester.pumpAndSettle();

    expect(device.stored.single.inviteUid, 'weft-1@weft.bostrot.com');
    expect(device.stored.single.start, start);
    expect(find.text(en.chatInviteSavedIn('Familie')), findsOneWidget);
    expect(find.text(en.chatInviteInCalendar), findsOneWidget);
    // A native invitation answers natively; no text line is needed.
    final call = repository.calls.singleWhere(
      (c) => c.method == 'respondCalendarInvite',
    );
    expect(call.key, 'accepted');
    expect(call.body, isNull);
  });

  testWidgets('an answer across a bridge is text in the reader language', (
    tester,
  ) async {
    await pump(tester, inviteMessage(uid: r'bridged-$invite'));
    await tester.tap(find.text(en.commonDecline));
    await tester.pumpAndSettle();

    final call = repository.calls.singleWhere(
      (c) => c.method == 'respondCalendarInvite',
    );
    expect(call.key, 'declined');
    expect(
      call.body,
      startsWith(
        '❌ ${en.chatInviteBridgedDeclined}: 📅 Grillen — 2026-08-22 19:30',
      ),
    );
    expect(device.stored, isEmpty);
  });

  testWidgets('the sender can call it off, and the card says so', (
    tester,
  ) async {
    await pump(
      tester,
      inviteMessage(uid: 'weft-2@weft.bostrot.com', own: true),
    );
    await tester.tap(find.text(en.chatInviteAddToCalendar));
    await tester.pumpAndSettle();
    expect(device.stored, hasLength(1));

    await tester.tap(find.byTooltip(en.chatInviteCancel));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(en.chatInviteCancel),
      ),
    );
    await tester.pumpAndSettle();

    final call = repository.calls.singleWhere(
      (c) => c.method == 'editCalendarInvite',
    );
    expect(call.key, 'cancelled');
    expect(call.body, startsWith('🚫 ${en.chatInviteCancelled}: 📅 Grillen'));
    expect(device.stored, isEmpty);
  });

  testWidgets('a cancelled invitation has nothing left to answer', (
    tester,
  ) async {
    await pump(
      tester,
      inviteMessage(uid: 'weft-3@weft.bostrot.com', cancelled: true),
    );
    expect(find.text(en.chatInviteCancelled), findsOneWidget);
    expect(find.text(en.commonAccept), findsNothing);
    expect(find.text(en.commonDecline), findsNothing);
  });

  testWidgets('a calendar app can take it before and after it was added', (
    tester,
  ) async {
    await pump(
      tester,
      inviteMessage(uid: 'weft-4@weft.bostrot.com', own: true),
    );
    final expected =
        'Grillen|${start.toIso8601String()}|weft-4@weft.bostrot.com|'
        '${en.eventSheetOpenApp}';
    await tester.tap(find.byTooltip(en.eventSheetOpenApp));
    await tester.pumpAndSettle();
    expect(opened, [expected]);
    expect(device.stored, isEmpty);

    await tester.tap(find.text(en.chatInviteAddToCalendar));
    await tester.pumpAndSettle();
    // The line says it; a button that looks switched off no longer does.
    expect(find.text(en.chatInviteInCalendar), findsOneWidget);
    expect(find.text(en.chatInviteAddToCalendar), findsNothing);

    await tester.tap(find.byTooltip(en.eventSheetOpenApp));
    await tester.pumpAndSettle();
    expect(opened, [expected, expected]);
    expect(device.stored, hasLength(1));
  });

  testWidgets('a received invitation has the calendar app button too', (
    tester,
  ) async {
    await pump(tester, inviteMessage(uid: 'weft-5@weft.bostrot.com'));
    expect(find.byTooltip(en.chatInviteNewTime), findsOneWidget);
    await tester.tap(find.byTooltip(en.eventSheetOpenApp));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
  });

  testWidgets('no calendar app button where nothing can open one', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    try {
      await pump(
        tester,
        inviteMessage(uid: 'weft-6@weft.bostrot.com', own: true),
      );
      expect(find.byTooltip(en.chatInviteCancel), findsOneWidget);
      expect(find.byTooltip(en.eventSheetOpenApp), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final locale in AppL10n.supportedLocales) {
    testWidgets('fits a narrow phone in $locale, at any text size', (
      tester,
    ) async {
      final l10n = lookupAppL10n(locale);
      for (final (own, scale) in [
        (true, 1.0),
        (true, 2.0),
        (false, 1.0),
        (false, 2.0),
      ]) {
        await pump(
          tester,
          inviteMessage(uid: 'weft-$own-$scale@weft.bostrot.com', own: own),
          size: const Size(320, 800),
          locale: locale,
          textScale: scale,
        );
        final labels = [
          l10n.eventSheetOpenApp,
          if (own) ...[l10n.chatInviteChangeTime, l10n.chatInviteCancel],
          if (!own) l10n.chatInviteNewTime,
        ];
        void iconsOnOneRow() {
          expect(tester.takeException(), isNull);
          final tops = <double>{};
          for (final label in labels) {
            final button = find.ancestor(
              of: find.byTooltip(label),
              matching: find.byType(IconButton),
            );
            final rect = tester.getRect(button);
            expect(rect.width, greaterThanOrEqualTo(48), reason: label);
            expect(rect.height, greaterThanOrEqualTo(48), reason: label);
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(320));
            tops.add(rect.top);
          }
          expect(tops, hasLength(1));
        }

        iconsOnOneRow();
        if (own) {
          await tester.tap(find.text(l10n.chatInviteAddToCalendar));
          await tester.pumpAndSettle();
          expect(find.text(l10n.chatInviteAddToCalendar), findsNothing);
          iconsOnOneRow();
        }
        await tester.pumpWidget(const SizedBox());
      }
    });
  }
}
