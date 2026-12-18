import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft/services/notifications/notification_sounds.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/notification_fixtures.dart';

final DateTime _now = DateTime.utc(2026, 1, 15, 21);

NotificationContent _content() => NotificationContent(
  eventId: r'$event_1',
  roomId: '!wa:example.org',
  groupKey: 'merged:contact_1',
  title: 'Grace',
  body: 'hello',
  senderName: 'Grace',
  timestamp: _now,
  network: ChatNetwork.whatsapp,
  deepLink: notificationLinkFor('merged:contact_1'),
);

const _bell = NotificationSoundFile(
  name: 'bell-1a2b3c4d.wav',
  path: '/sounds/bell-1a2b3c4d.wav',
);

void main() {
  group('NotificationSoundLibrary', () {
    late Directory temp;
    late Directory folder;
    Duration? length;

    NotificationSoundLibrary library() =>
        NotificationSoundLibrary(folder, probe: (_) async => length);

    File source(String name, {int bytes = 64}) {
      final file = File('${temp.path}/$name')
        ..writeAsBytesSync(List.filled(bytes, 7));
      return file;
    }

    setUp(() {
      temp = Directory.systemTemp.createTempSync('sounds');
      folder = Directory('${temp.path}/kept');
      length = const Duration(seconds: 2);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      temp.deleteSync(recursive: true);
    });

    test('a picked file is kept under a safe name and resolves', () async {
      final result = await library().import(
        source('pick.tmp').path,
        fileName: 'My Bell (1).mp3',
      );
      expect(result.error, isNull);
      final sound = result.sound!;
      expect(sound.name, matches(RegExp(r'^My_Bell_1-[0-9a-f]{8}\.mp3$')));
      expect(sound.label, 'My Bell 1');
      expect(File(sound.path).existsSync(), isTrue);
      expect(library().resolve(sound.name), sound);
      expect(
        sound.androidUri,
        'content://com.bostrot.weft.sounds/${sound.name}',
      );
    });

    test('the same file picked twice is one file', () async {
      final a = await library().import(source('a.mp3').path);
      final b = await library().import(source('b.mp3').path, fileName: 'a.mp3');
      expect(a.sound!.name, b.sound!.name);
      expect(folder.listSync(), hasLength(1));
    });

    test(
      'a file of the wrong type, too large or too long is refused',
      () async {
        expect(
          (await library().import(source('a.exe').path)).error,
          SoundImportError.unsupportedType,
        );
        expect(
          (await library().import(
            source('big.mp3', bytes: kMaxNotificationSoundBytes + 1).path,
          )).error,
          SoundImportError.tooLarge,
        );
        length = const Duration(seconds: 31);
        expect(
          (await library().import(source('long.mp3').path)).error,
          SoundImportError.tooLong,
        );
        length = null;
        expect(
          (await library().import(source('broken.mp3').path)).error,
          SoundImportError.unreadable,
        );
        expect(
          (await library().import(source('empty.mp3', bytes: 0).path)).error,
          SoundImportError.unreadable,
        );
        // Nothing refused was kept.
        expect(folder.existsSync() ? folder.listSync() : const [], isEmpty);
      },
    );

    test('iOS and macOS take only the formats they can play', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(
        (await library().import(source('a.mp3').path)).error,
        SoundImportError.unsupportedType,
      );
      expect((await library().import(source('a.caf').path)).error, isNull);
    });

    test('a missing file, or a name that is a path, plays the default', () {
      expect(library().resolve('gone-00000000.wav'), isNull);
      expect(library().resolve('../secret'), isNull);
      expect(library().resolve(null), isNull);
    });

    test('pruning deletes only the sounds no chat plays', () async {
      final kept = (await library().import(source('a.mp3').path)).sound!;
      final dropped = (await library().import(
        source('b.mp3', bytes: 65).path,
      )).sound!;
      final foreign = File('${folder.path}/Glass.aiff')..writeAsStringSync('x');

      await library().prune({kept.name});
      expect(File(kept.path).existsSync(), isTrue);
      expect(File(dropped.path).existsSync(), isFalse);
      expect(foreign.existsSync(), isTrue, reason: 'not one of ours');
    });
  });

  group('a message with a custom sound', () {
    test('posts on the sound\'s own Android channel', () {
      final p = NotificationPresentation.forMessage(
        content: _content(),
        sound: _bell,
        soundSupport: CustomSoundSupport.channel,
      );
      final android = p.details.android!;
      expect(android.channelId, 'weft.sound.bell-1a2b3c4d.wav');
      expect(
        (android.sound! as UriAndroidNotificationSound).sound,
        'content://com.bostrot.weft.sounds/bell-1a2b3c4d.wav',
      );
      expect(p.inAppSoundPath, isNull);
    });

    test('names the file on iOS and macOS', () {
      final p = NotificationPresentation.forMessage(
        content: _content(),
        sound: _bell,
        soundSupport: CustomSoundSupport.named,
      );
      expect(p.details.iOS!.sound, 'bell-1a2b3c4d.wav');
      expect(p.details.iOS!.presentSound, isTrue);
      expect(p.details.macOS!.sound, 'bell-1a2b3c4d.wav');
    });

    test('is played by the app on Windows and Linux, quietly posted', () {
      final p = NotificationPresentation.forMessage(
        content: _content(),
        sound: _bell,
        soundSupport: CustomSoundSupport.inApp,
      );
      expect(p.inAppSoundPath, _bell.path);
      expect(p.details.windows!.audio!.isSilent, isTrue);
      expect(p.details.linux!.suppressSound, isTrue);
    });

    test('stays quiet when silent or an update', () {
      for (final (silent, update) in [(true, false), (false, true)]) {
        final p = NotificationPresentation.forMessage(
          content: _content(),
          sound: _bell,
          silent: silent,
          update: update,
          soundSupport: CustomSoundSupport.inApp,
        );
        expect(p.inAppSoundPath, isNull);
      }
    });

    test('without one, the network channel and system sound as before', () {
      final p = NotificationPresentation.forMessage(
        content: _content(),
        soundSupport: CustomSoundSupport.inApp,
      );
      expect(p.details.android!.channelId, 'weft.messages.whatsapp');
      expect(p.details.android!.sound, isNull);
      expect(p.details.iOS!.sound, isNull);
      expect(p.details.windows!.audio, isNull);
      expect(p.details.linux!.suppressSound, isFalse);
      expect(p.inAppSoundPath, isNull);
    });
  });

  test('the service asks for each chat\'s sound as it posts', () async {
    final chat = Chat(
      id: 'merged:contact_1',
      title: 'Grace',
      sources: const [
        ChatSource(roomId: '!wa:example.org', network: ChatNetwork.whatsapp),
      ],
    );
    final sink = RecordingNotificationSink();
    final session = FakeNotificationSession();
    final pipeline = MatrixNotificationPipeline(
      session: session,
      chatForRoom: (roomId) => roomId == '!wa:example.org' ? chat : null,
      policy: NotificationPolicy.new,
      now: () => _now,
    );
    final asked = <String>[];
    final service = WeftNotificationService(
      sink: sink,
      pipeline: pipeline,
      chatForRoom: (roomId) => chat,
      soundFor: (chatId) {
        asked.add(chatId);
        return _bell;
      },
    );
    addTearDown(() async {
      await service.dispose();
      await pipeline.dispose();
      await session.close();
    });
    await service.start();
    await pipeline.handleMessage(
      WeftMessage(
        eventId: r'$1',
        roomId: '!wa:example.org',
        network: ChatNetwork.whatsapp,
        senderId: '@whatsapp_grace:example.org',
        senderName: 'Grace',
        timestamp: _now,
        kind: MessageKind.text,
        isOwn: false,
        body: 'hello',
      ),
    );
    await pumpEventQueue();

    expect(asked, contains('merged:contact_1'));
    expect(sink.shown.single.details.iOS!.sound, 'bell-1a2b3c4d.wav');
  });

  test('labels drop the hash and the extension', () {
    expect(notificationSoundLabel('bell-1a2b3c4d.wav'), 'bell');
    expect(
      notificationSoundLabel('morning_chime-00ff00ff.mp3'),
      'morning chime',
    );
    expect(notificationSoundLabel('plain.wav'), 'plain');
  });
}
