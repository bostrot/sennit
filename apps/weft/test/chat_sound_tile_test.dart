import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/contact/chat_sound_tile.dart';
import 'package:weft/features/settings/notification_sound_picker.dart';
import 'package:weft/services/notifications/notification_sounds.dart';
import 'package:weft/services/notifications/chat_sound_settings.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

void main() {
  const chat = Chat(
    id: '!grace:example.org',
    title: 'Grace',
    sources: [
      ChatSource(roomId: '!grace:example.org', network: ChatNetwork.signal),
    ],
  );

  late Directory temp;
  late NotificationSoundLibrary library;
  // What the picker hands back; null is the user cancelling.
  PickedSoundFile? picked;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('chat_sound');
    library = NotificationSoundLibrary(
      Directory('${temp.path}/kept'),
      // A file whose first byte is 0 does not play.
      probe: (path) async => File(path).readAsBytesSync().first == 0
          ? null
          : const Duration(seconds: 1),
    );
    final file = File('${temp.path}/pick')..writeAsBytesSync([1, 2, 3]);
    picked = (path: file.path, name: 'bell.mp3');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Future<WeftStores> pump(
    WidgetTester tester, {
    Widget home = const ChatSoundTile(chat: chat),
    NotificationPolicy? policy,
  }) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    if (policy != null) {
      stores.settings.setJson(WeftSettings.notifyPolicy, policy.toJson());
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesProvider.overrideWithValue(stores),
          notificationSoundLibraryProvider.overrideWith((ref) => library),
          soundFilePickerProvider.overrideWithValue(() async => picked),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: Scaffold(body: home),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return stores;
  }

  /// Taps [finder] and lets the real file work behind it run until [done]
  /// holds, or thirty seconds have passed: a loaded machine takes its time.
  Future<void> tapAndWait(
    WidgetTester tester,
    Finder finder, {
    required bool Function() done,
  }) async {
    await tester.tap(finder);
    for (var i = 0; i < 300 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  NotificationPolicy persisted(WeftStores stores) =>
      NotificationPolicy.fromJson(
        stores.settings.getJson(WeftSettings.notifyPolicy),
      );

  testWidgets('a chat can be set to silent and back', (tester) async {
    final stores = await pump(tester);
    expect(find.text('Default'), findsOneWidget);

    await tester.tap(find.text('Notification sound'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Silent').last);
    await tester.pumpAndSettle();

    expect(persisted(stores).overrideFor(chat.id).silent, isTrue);
    // The row behind the sheet follows.
    expect(find.text('Silent'), findsNWidgets(2));

    await tester.tap(find.text('Default').last);
    await tester.pumpAndSettle();
    expect(persisted(stores).overrideFor(chat.id).silent, isFalse);
    // Back to nothing at all, rather than an entry saying nothing.
    expect(persisted(stores).chats, isEmpty);
  });

  testWidgets('choosing a sound is offered only where the system keeps one', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await pump(tester);
    await tester.tap(find.text('Notification sound'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a sound'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('on Android, choosing a sound opens this conversation', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('com.bostrot.weft/intents');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    expect(canChooseChatSound, isTrue);
    await pump(tester);
    await tester.tap(find.text('Notification sound'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose a sound'));
    await tester.pumpAndSettle();

    expect(calls.single.method, 'openConversationNotificationSettings');
    expect(calls.single.arguments, {
      'channelId': 'weft.messages.signal',
      'shortcutId': isNotEmpty,
    });
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a chat can play a sound file of its own, and be reset', (
    tester,
  ) async {
    final stores = await pump(tester);
    await tester.tap(find.text('Notification sound'));
    await tester.pumpAndSettle();
    await tapAndWait(
      tester,
      find.text('Choose sound file'),
      done: () => persisted(stores).overrideFor(chat.id).sound != null,
    );

    final sound = persisted(stores).overrideFor(chat.id).sound;
    expect(sound, matches(RegExp(r'^bell-[0-9a-f]{8}\.mp3$')));
    expect(library.resolve(sound), isNotNull, reason: 'kept in app storage');
    // Shown on the sheet, with a preview, and on the row behind it.
    expect(find.text('bell'), findsNWidgets(2));
    expect(find.byTooltip('Play sound'), findsOneWidget);
    // A chat with its own file posts on its own channel: the system's page
    // for the conversation would not change it.
    expect(find.text('Choose a sound'), findsNothing);

    await tester.tap(find.text('Reset to default'));
    await tester.pumpAndSettle();
    expect(persisted(stores).chats, isEmpty);
  });

  testWidgets('a file that cannot be played is refused with a reason', (
    tester,
  ) async {
    File(picked!.path).writeAsBytesSync([0, 1, 2]);
    final stores = await pump(tester);
    await tester.tap(find.text('Notification sound'));
    await tester.pumpAndSettle();
    await tapAndWait(
      tester,
      find.text('Choose sound file'),
      done: () => find.byType(SnackBar).evaluate().isNotEmpty,
    );

    expect(persisted(stores).chats, isEmpty);
    expect(
      find.text('This file couldn’t be played. Pick another one.'),
      findsOneWidget,
    );
  });

  testWidgets('a sound whose file is gone says the default plays', (
    tester,
  ) async {
    await pump(
      tester,
      policy: NotificationPolicy().withChatOverride(
        chat.id,
        const ChatNotificationOverride(sound: 'gone-00000000.mp3'),
      ),
    );
    expect(
      find.text('Sound file missing, the default sound plays'),
      findsOneWidget,
    );
  });

  testWidgets('the sound for all chats is picked in the settings', (
    tester,
  ) async {
    final stores = await pump(tester, home: const NotificationSoundTile());
    expect(find.text('Default'), findsOneWidget);
    await tester.tap(find.text('Notification sound'));
    await tester.pumpAndSettle();
    await tapAndWait(
      tester,
      find.text('Choose sound file'),
      done: () => persisted(stores).sound != null,
    );

    final sound = persisted(stores).sound;
    expect(sound, isNotNull);
    expect(persisted(stores).soundFor(chat.id), sound);

    await tester.tap(find.text('Reset to default'));
    await tester.pumpAndSettle();
    expect(persisted(stores).sound, isNull);
  });

  testWidgets('a chat without its own sound names the one all chats play', (
    tester,
  ) async {
    await pump(tester, policy: NotificationPolicy(sound: 'bell-1a2b3c4d.mp3'));
    await tester.tap(find.text('Notification sound'));
    await tester.pumpAndSettle();
    expect(find.text('Same as all chats: bell'), findsOneWidget);
  });
}
