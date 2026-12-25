/// Photos taken with Sennit's camera button, kept in the photo library.
///
/// Off by default, only for shots from the camera, once each, and never in
/// the way of sending: a library that hangs or refuses changes nothing about
/// what reaches the chat.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/camera_photos.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/settings/keep_photos_tile.dart';
import 'package:weft/services/attachments/attachment_picker.dart';
import 'package:weft/services/attachments/photo_library.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

class _FakeLibrary implements PhotoLibrary {
  bool supported = true;
  bool allowed = true;
  int asked = 0;
  PhotoSaveProblem? problem;

  /// Set to keep a save from finishing.
  Completer<void>? hold;

  final List<(String, String)> added = [];

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> requestAccess() async {
    asked++;
    return allowed;
  }

  @override
  Future<void> addPhoto(File file, {required String name}) async {
    await hold?.future;
    if (problem case final problem?) throw PhotoSaveException(problem);
    added.add((file.path, name));
  }
}

class _FakePicker implements AttachmentPicker {
  bool hasCamera = true;

  @override
  bool supports(AttachmentPickSource source) =>
      source != AttachmentPickSource.camera || hasCamera;

  @override
  Future<List<AttachmentSource>> pick(AttachmentPickSource source) async => [
    _shot('/tmp/4f1c.jpg'),
  ];
}

AttachmentSource _shot(String path) => AttachmentSource(
  filename: path,
  sizeBytes: 96000,
  header: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xE0]),
);

void main() {
  const roomId = '!design_room:example.org';
  final en = lookupAppL10n(const Locale('en'));

  late WeftStores stores;
  late _FakeLibrary library;
  late _FakePicker picker;

  setUp(() {
    stores = WeftStores.inMemory();
    library = _FakeLibrary();
    picker = _FakePicker();
  });

  void switchOn() =>
      stores.settings.setBool(WeftSettings.mediaKeepCameraPhotos, value: true);

  group('the keeper', () {
    late CameraPhotoKeeper keeper;

    setUp(() {
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          photoLibraryProvider.overrideWithValue(library),
          clockProvider.overrideWithValue(() => DateTime(2026, 3, 4, 9, 30, 5)),
        ],
      );
      addTearDown(container.dispose);
      keeper = container.read(cameraPhotoKeeperProvider);
    });

    test('keeps nothing until it is switched on', () async {
      keeper.onPicked(AttachmentPickSource.camera, [_shot('/tmp/a.jpg')]);
      expect(await keeper.takeProblem(), isNull);
      expect(library.added, isEmpty);
      expect(library.asked, 0);
    });

    test('keeps a camera shot once, under a readable name', () async {
      switchOn();
      keeper.onPicked(AttachmentPickSource.camera, [_shot('/tmp/a.jpg')]);
      expect(await keeper.takeProblem(), isNull);
      expect(library.added, [('/tmp/a.jpg', 'IMG_20260304_093005.jpg')]);
    });

    test('never keeps a picked photo or file', () async {
      switchOn();
      for (final source in AttachmentPickSource.values) {
        if (source == AttachmentPickSource.camera) continue;
        keeper.onPicked(source, [_shot('/tmp/a.jpg')]);
      }
      await keeper.takeProblem();
      expect(library.added, isEmpty);
    });

    test('a full phone is reported once, until a photo fits again', () async {
      switchOn();
      Future<PhotoSaveProblem?> shoot() {
        keeper.onPicked(AttachmentPickSource.camera, [_shot('/tmp/a.jpg')]);
        return keeper.takeProblem();
      }

      library.problem = PhotoSaveProblem.noSpace;
      expect(await shoot(), PhotoSaveProblem.noSpace);
      expect(await shoot(), isNull);
      library.problem = null;
      expect(await shoot(), isNull);
      library.problem = PhotoSaveProblem.noSpace;
      expect(await shoot(), PhotoSaveProblem.noSpace);
      expect(keepsCameraPhotos(stores.settings), isTrue);
    });

    test('a permission taken away later turns the switch off', () async {
      switchOn();
      library.problem = PhotoSaveProblem.notAllowed;
      keeper.onPicked(AttachmentPickSource.camera, [
        _shot('/tmp/a.jpg'),
        _shot('/tmp/b.jpg'),
      ]);
      expect(await keeper.takeProblem(), PhotoSaveProblem.notAllowed);
      expect(await keeper.takeProblem(), isNull);
      expect(keepsCameraPhotos(stores.settings), isFalse);
    });
  });

  group('the switch', () {
    Future<void> pumpTile(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            photoLibraryProvider.overrideWithValue(library),
            attachmentPickerProvider.overrideWithValue(picker),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: Scaffold(body: ListView(children: const [KeepPhotosTile()])),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    bool shownOn(WidgetTester tester) =>
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value;

    testWidgets('is off, and asks for permission only when turned on', (
      tester,
    ) async {
      await pumpTile(tester);
      expect(shownOn(tester), isFalse);
      expect(library.asked, 0);

      await tester.tap(find.text(en.keepPhotosTitle));
      await tester.pumpAndSettle();
      expect(library.asked, 1);
      expect(shownOn(tester), isTrue);
      expect(keepsCameraPhotos(stores.settings), isTrue);

      await tester.tap(find.text(en.keepPhotosTitle));
      await tester.pumpAndSettle();
      expect(library.asked, 1);
      expect(shownOn(tester), isFalse);
    });

    testWidgets('stays off and says why when permission is refused', (
      tester,
    ) async {
      library.allowed = false;
      await pumpTile(tester);
      await tester.tap(find.text(en.keepPhotosTitle));
      await tester.pumpAndSettle();
      expect(shownOn(tester), isFalse);
      expect(find.text(en.keepPhotosNotAllowed), findsOneWidget);
    });

    testWidgets('is hidden without a camera button', (tester) async {
      picker.hasCamera = false;
      await pumpTile(tester);
      expect(find.byType(SwitchListTile), findsNothing);
    });

    testWidgets('is hidden where adding would need a broad permission', (
      tester,
    ) async {
      library.supported = false;
      await pumpTile(tester);
      expect(find.byType(SwitchListTile), findsNothing);
    });
  });

  group('in a chat', () {
    Future<DemoChatRepository> pump(WidgetTester tester, Widget home) async {
      final repository = DemoChatRepository(uploadTick: Duration.zero);
      addTearDown(repository.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            photoLibraryProvider.overrideWithValue(library),
            chatRepositoryProvider.overrideWithValue(repository),
            attachmentPickerProvider.overrideWithValue(picker),
            attachmentFileReaderProvider.overrideWithValue(
              (source) async => source.header,
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: home,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return repository;
    }

    Future<void> shootAndSend(WidgetTester tester, String row) async {
      await tester.tap(find.byTooltip('Attach'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(row));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await tester.pumpAndSettle();
    }

    Future<MessageKind> lastSent(DemoChatRepository repository) async {
      final chats = await repository.watchChats().first;
      return chats.firstWhere((c) => c.id == roomId).lastMessage!.kind;
    }

    testWidgets('a photo taken is sent and kept once', (tester) async {
      switchOn();
      final repository = await pump(tester, const ChatView(chatId: roomId));
      await shootAndSend(tester, en.attachSourceCamera);
      expect(await lastSent(repository), MessageKind.image);
      expect(library.added, hasLength(1));
      expect(library.added.single.$1, '/tmp/4f1c.jpg');
    });

    testWidgets('a photo from the gallery is not kept', (tester) async {
      switchOn();
      final repository = await pump(tester, const ChatView(chatId: roomId));
      await shootAndSend(tester, 'Photo or video');
      expect(await lastSent(repository), MessageKind.image);
      expect(library.added, isEmpty);
    });

    testWidgets('sending does not wait for the photo library', (tester) async {
      switchOn();
      library.hold = Completer<void>();
      final repository = await pump(tester, const ChatView(chatId: roomId));
      await shootAndSend(tester, en.attachSourceCamera);
      expect(await lastSent(repository), MessageKind.image);
      expect(library.added, isEmpty);
      library.hold!.complete();
      await tester.pumpAndSettle();
      expect(library.added, hasLength(1));
    });

    testWidgets('a full phone still sends, and says so afterwards', (
      tester,
    ) async {
      switchOn();
      library.problem = PhotoSaveProblem.noSpace;
      final repository = await pump(tester, const ChatView(chatId: roomId));
      await shootAndSend(tester, en.attachSourceCamera);
      expect(await lastSent(repository), MessageKind.image);
      expect(find.text(en.keepPhotosNoSpace), findsOneWidget);
    });
  });

  group('the platform channel', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = PlatformPhotoLibrary.channel;

    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    for (final (code, problem) in [
      ('not_allowed', PhotoSaveProblem.notAllowed),
      ('no_space', PhotoSaveProblem.noSpace),
      ('write_failed', PhotoSaveProblem.failed),
    ]) {
      test('$code is ${problem.name}', () async {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: code),
        );
        await expectLater(
          const PlatformPhotoLibrary().addPhoto(File('a.jpg'), name: 'a.jpg'),
          throwsA(
            isA<PhotoSaveException>().having(
              (e) => e.problem,
              'problem',
              problem,
            ),
          ),
        );
      });
    }

    test('a desktop has no photo library', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(await const PlatformPhotoLibrary().isSupported(), isFalse);
    });
  });

  test('iPhone asks to add only, and Android for no storage', () {
    expect(
      File('ios/Runner/Info.plist').readAsStringSync(),
      contains('NSPhotoLibraryAddUsageDescription'),
    );
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(manifest, isNot(contains('EXTERNAL_STORAGE')));
    expect(manifest, isNot(contains('READ_MEDIA')));
  });
}
