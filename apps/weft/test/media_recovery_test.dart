import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/bridge_endpoints.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/media_recovery.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/missing_media_source.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft/features/chat/media_gallery.dart';
import 'package:weft/features/chat/media_viewer.dart';
import 'package:weft/features/chat/missing_media.dart';
import 'package:weft/services/attachments/local_media_storage.dart';
import 'package:weft/services/attachments/media_store.dart';
import 'package:weft/services/attachments/media_windows.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/attachment_fixtures.dart';

/// Pictures the server no longer has. The server, the bridges and the phone
/// are fakes; every name and address is invented.
class _Server extends StubChatRepository implements MissingMediaSource {
  /// What the server says about each address; the original is ''.
  final found = <String, MediaAvailability>{'': MediaAvailability.missing};
  final recovered = <String, String>{};
  int probes = 0;

  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) async => found[recovered[eventId] ?? ''] == MediaAvailability.available
      ? kPhoto
      : null;

  @override
  Future<MediaAvailability> probeMedia(String roomId, String eventId) async {
    probes++;
    return found[recovered[eventId] ?? ''] ?? MediaAvailability.missing;
  }

  @override
  Future<MediaAvailability> useRecoveredMedia(
    String roomId,
    String eventId,
    String mxc,
  ) async {
    final there = found[mxc] ?? MediaAvailability.missing;
    if (there == MediaAvailability.available) recovered[eventId] = mxc;
    return there;
  }
}

/// A bridge that answers [recover] calls from a script.
class _Bridge {
  final answers = <Object>[];
  final asked = <String>[];
  final failedUrls = <Object?>[];
  bool supported = true;
  bool offline = false;
  int open = 0;
  int mostOpen = 0;
  Completer<void>? hold;
  void Function()? onAnswer;

  http.Client get client => MockClient((request) async {
    if (offline) throw http.ClientException('offline');
    final event = request.url.pathSegments.last;
    if (!supported) return _json(404, {'errcode': 'M_UNRECOGNIZED'});
    if (event == r'$none') return _json(404, {'errcode': 'M_NOT_FOUND'});
    asked.add(event);
    failedUrls.add((jsonDecode(request.body) as Map)['failed_url']);
    open++;
    if (open > mostOpen) mostOpen = open;
    await hold?.future;
    open--;
    onAnswer?.call();
    final answer = answers.length > 1 ? answers.removeAt(0) : answers.first;
    return answer is int
        ? _json(answer, {'errcode': 'M_UNKNOWN', 'error': 'broken'})
        : _json(200, answer);
  });

  static http.Response _json(int status, Object body) =>
      http.Response(jsonEncode(body), status);
}

const _new = 'mxc://media.example.org/new';
const _ready = {'status': 'ready', 'url': _new};

WeftMessage _photo(
  ChatNetwork network, {
  String id = r'$photo',
  MessageKind kind = MessageKind.image,
  bool encrypted = false,
}) => WeftMessage(
  eventId: id,
  roomId: '!room:example.org',
  network: network,
  senderId: '@friend:example.org',
  senderName: 'Friend',
  timestamp: DateTime(2026, 6, 4, 12, 30),
  body: 'photo.jpg',
  kind: kind,
  isOwn: false,
  encrypted: encrypted,
);

/// Files that are only there once the messenger has brought them back.
class _Store implements MediaFileStore {
  _Store(this.server, this.file);

  final _Server server;
  final File file;

  @override
  Future<File> stage(
    WeftMessage message, {
    required ChatRepository repository,
    void Function(int received)? onBytes,
    Future<bool> Function()? shouldContinue,
    bool viaRepository = false,
  }) async => server.recovered.containsKey(message.eventId)
      ? file
      : throw const MediaUnavailableException('gone');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoWindows implements MediaWindowLauncher {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  late _Server server;
  late _Bridge bridge;

  setUp(() {
    server = _Server();
    bridge = _Bridge()..answers.add(_ready);
  });

  // ignore: strict_raw_type
  List overrides({bool autoDownload = true, bool published = true}) => [
    chatRepositoryProvider.overrideWithValue(server),
    mediaAutoDownloadProvider.overrideWithValue(autoDownload),
    bridgeEndpointsProvider.overrideWith(
      (ref) async => published
          ? {
              for (final network in ['signal', 'whatsapp', 'telegram'])
                network: Uri.parse('https://bridge.example.org/$network'),
            }
          : const {},
    ),
    mediaRecoveryClientProvider.overrideWithValue(
      (url) => BridgeProvisioningClient(
        baseUrl: url,
        accessToken: 'token',
        httpClient: bridge.client,
      ),
    ),
  ];

  ProviderContainer container({
    bool autoDownload = true,
    bool published = true,
  }) {
    final container = ProviderContainer(
      overrides: overrides(
        autoDownload: autoDownload,
        published: published,
      ).cast(),
    );
    addTearDown(container.dispose);
    return container;
  }

  group('finding out', () {
    test('a file that is there is not called missing', () async {
      for (final found in [
        MediaAvailability.available,
        MediaAvailability.unknown,
      ]) {
        server.found[''] = found;
        final recovery = container().read(mediaRecoveryProvider.notifier);
        await recovery.check(_photo(ChatNetwork.signal));
        expect(recovery.phaseOf(_photo(ChatNetwork.signal)), isNull);
        expect(await recovery.recover(_photo(ChatNetwork.signal)), isFalse);
      }
      expect(bridge.asked, isEmpty);
    });

    test('a phone is only asked after a tap', () async {
      for (final network in [ChatNetwork.signal, ChatNetwork.whatsapp]) {
        final recovery = container().read(mediaRecoveryProvider.notifier);
        await recovery.check(_photo(network));
        await pumpEventQueue();
        expect(recovery.phaseOf(_photo(network)), MediaRecoveryPhase.offered);
      }
      expect(bridge.asked, isEmpty);
    });

    test('a network with its own copy is asked by itself, once', () async {
      server.found[_new] = MediaAvailability.available;
      final recovery = container().read(mediaRecoveryProvider.notifier);
      final photo = _photo(ChatNetwork.telegram);
      await recovery.check(photo);
      await pumpEventQueue();
      expect(recovery.phaseOf(photo), MediaRecoveryPhase.ready);

      // The new address stopped working too.
      server.found[_new] = MediaAvailability.missing;
      await recovery.check(photo);
      await pumpEventQueue();
      expect(recovery.phaseOf(photo), MediaRecoveryPhase.offered);
      expect(bridge.asked, hasLength(1));
    });

    test('nothing starts by itself with automatic download off', () async {
      final recovery = container(
        autoDownload: false,
      ).read(mediaRecoveryProvider.notifier);
      await recovery.check(_photo(ChatNetwork.telegram));
      await pumpEventQueue();
      expect(
        recovery.phaseOf(_photo(ChatNetwork.telegram)),
        MediaRecoveryPhase.offered,
      );
      expect(bridge.asked, isEmpty);
    });

    test('without a bridge that can, it is just gone', () async {
      bridge.supported = false;
      for (final (published, network) in [
        (true, ChatNetwork.signal),
        (true, ChatNetwork.matrix),
        (true, ChatNetwork.unknown),
        (false, ChatNetwork.signal),
      ]) {
        final recovery = container(
          published: published,
        ).read(mediaRecoveryProvider.notifier);
        await recovery.check(_photo(network));
        expect(
          recovery.phaseOf(_photo(network)),
          MediaRecoveryPhase.unavailable,
        );
        expect(await recovery.recover(_photo(network)), isFalse);
      }
      expect(bridge.asked, isEmpty);
    });
  });

  group('asking', () {
    Future<MediaRecoveryPhase?> ask(List<Object> answers) async {
      server.recovered.clear();
      bridge.answers
        ..clear()
        ..addAll(answers);
      final recovery = container().read(mediaRecoveryProvider.notifier);
      await recovery.recover(_photo(ChatNetwork.signal));
      return recovery.phaseOf(_photo(ChatNetwork.signal));
    }

    test('every final answer has its own state', () async {
      server.found[_new] = MediaAvailability.available;
      expect(await ask([_ready]), MediaRecoveryPhase.ready);
      expect(
        await ask([
          {'status': 'gone'},
        ]),
        MediaRecoveryPhase.gone,
      );
      expect(
        await ask([
          {'status': 'no_answer'},
        ]),
        MediaRecoveryPhase.noAnswer,
      );
      expect(
        await ask([
          {'status': 'later', 'retry_after_ms': 3600000},
        ]),
        MediaRecoveryPhase.later,
      );
      expect(await ask([500]), MediaRecoveryPhase.failed);
    });

    testWidgets('keeps waiting for a slow phone, but not forever', (
      tester,
    ) async {
      server.found[_new] = MediaAvailability.available;
      final recovery = container().read(mediaRecoveryProvider.notifier);
      final photo = _photo(ChatNetwork.signal);
      bridge.answers
        ..clear()
        ..addAll([
          {'status': 'later', 'retry_after_ms': 3000},
          {'status': 'waiting', 'retry_after_ms': 1000},
          _ready,
        ]);
      unawaited(recovery.recover(photo));
      await tester.pump();
      expect(recovery.phaseOf(photo), MediaRecoveryPhase.loading);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(recovery.phaseOf(photo), MediaRecoveryPhase.ready);
      expect(bridge.asked, hasLength(3));

      final other = _photo(ChatNetwork.signal, id: r'$other');
      bridge.answers
        ..clear()
        ..add({'status': 'waiting', 'retry_after_ms': 20000});
      unawaited(recovery.recover(other));
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(seconds: 20));
        expect(
          recovery.phaseOf(other),
          MediaRecoveryPhase.waitingForPhone,
          reason: 'it may be uploading for the five minutes a bridge allows',
        );
      }
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 20));
      }
      expect(recovery.phaseOf(other), MediaRecoveryPhase.noAnswer);
    });

    test('an address that does not work is reported back', () async {
      server.found['mxc://media.example.org/newer'] =
          MediaAvailability.available;
      expect(
        await ask([
          _ready,
          {'status': 'ready', 'url': 'mxc://media.example.org/newer'},
        ]),
        MediaRecoveryPhase.ready,
      );
      expect(bridge.failedUrls, [null, _new]);

      bridge.failedUrls.clear();
      server.recovered.clear();
      expect(await ask([_ready]), MediaRecoveryPhase.failed);
      expect(bridge.failedUrls, [null, _new], reason: 'asked twice, no loop');
    });

    test('a phone that is still sending is not called silent', () async {
      // The file is slow to come back, at the address it always had.
      final recovery = container().read(mediaRecoveryProvider.notifier);
      final photo = _photo(ChatNetwork.whatsapp);
      bridge.answers
        ..clear()
        ..addAll([
          _ready,
          {'status': 'waiting', 'retry_after_ms': 1},
          _ready,
        ]);
      bridge.onAnswer = () {
        if (bridge.asked.length == 3) {
          server.found[_new] = MediaAvailability.available;
        }
      };
      expect(await recovery.recover(photo), isTrue);
      expect(bridge.failedUrls, [null, _new, _new]);
    });

    test('one slow upload does not hold up the other taps', () async {
      server.found[_new] = MediaAvailability.available;
      bridge.hold = Completer();
      final recovery = container().read(mediaRecoveryProvider.notifier);
      final all = [
        for (var i = 0; i < 4; i++)
          recovery.recover(_photo(ChatNetwork.signal, id: '\$photo$i')),
      ];
      await pumpEventQueue();
      expect(bridge.asked, hasLength(4));
      bridge.hold!.complete();
      expect(await Future.wait(all), everyElement(isTrue));
      expect(bridge.asked, hasLength(4));
    });

    test('a few at a time', () async {
      server.found[_new] = MediaAvailability.available;
      bridge.hold = Completer();
      final recovery = container(
        autoDownload: false,
      ).read(mediaRecoveryProvider.notifier);
      final photos = [
        for (var i = 0; i < 6; i++)
          _photo(ChatNetwork.telegram, id: '\$photo$i'),
      ];
      final all = [for (final photo in photos) recovery.recover(photo)];
      // A second tap on one of them does not ask twice.
      all.add(recovery.recover(photos.first));
      await pumpEventQueue();
      expect(bridge.asked, hasLength(MediaRecovery.maxAtOnce));
      bridge.hold!.complete();
      expect(await Future.wait(all), everyElement(isTrue));
      expect(bridge.mostOpen, MediaRecovery.maxAtOnce);
      expect(bridge.asked, hasLength(photos.length));
    });

    test('an opened file is fetched again after it came back', () async {
      server.found[_new] = MediaAvailability.available;
      final recovery = container().read(mediaRecoveryProvider.notifier);
      final photo = _photo(ChatNetwork.signal);
      var runs = 0;
      Future<String> stage() async {
        runs++;
        if (server.recovered.isEmpty) throw const HttpException('404');
        return 'file';
      }

      expect(await recovery.staged(photo, stage), 'file');
      expect(runs, 2);

      server.found[''] = MediaAvailability.unknown;
      server.recovered.clear();
      final other = _photo(ChatNetwork.signal, id: r'$other');
      await expectLater(
        recovery.staged(other, stage),
        throwsA(isA<HttpException>()),
      );
      expect(runs, 3, reason: 'an ordinary failure is not tried again');
    });
  });

  group('in an encrypted chat', () {
    late WeftStores stores;
    setUp(() {
      stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      server.found[_new] = MediaAvailability.available;
    });

    Future<ProviderContainer> encryptedContainer() async {
      final container = ProviderContainer(
        overrides: [
          ...overrides(),
          storesBootstrapProvider.overrideWith((ref) async => stores),
        ].cast(),
      );
      addTearDown(container.dispose);
      await container.read(storesBootstrapProvider.future);
      return container;
    }

    test('nothing is asked for before the note was agreed to', () async {
      final first = await encryptedContainer();
      final recovery = first.read(mediaRecoveryProvider.notifier);
      final signal = _photo(ChatNetwork.signal, encrypted: true);
      final telegram = _photo(
        ChatNetwork.telegram,
        id: r'$telegram',
        encrypted: true,
      );
      var shown = 0;
      var answer = false;
      first.read(mediaRecoveryNoteProvider).show = () async {
        shown++;
        return answer;
      };

      await recovery.check(telegram);
      await pumpEventQueue();
      expect(recovery.phaseOf(telegram), MediaRecoveryPhase.offered);
      expect(shown, 0, reason: 'nobody tapped');

      expect(await recovery.recover(signal), isFalse);
      expect(recovery.phaseOf(signal), MediaRecoveryPhase.offered);
      expect(shown, 1);
      expect(bridge.asked, isEmpty);

      answer = true;
      expect(
        await Future.wait([
          recovery.recover(signal),
          recovery.recover(telegram),
        ]),
        everyElement(isTrue),
      );
      expect(shown, 2, reason: 'one note for two taps');

      // Agreed to once, also for the next start and for files that load by
      // themselves.
      final second = await encryptedContainer();
      second.read(mediaRecoveryNoteProvider).show = () async => fail('again');
      server.recovered.clear();
      final next = second.read(mediaRecoveryProvider.notifier);
      await next.check(telegram);
      await pumpEventQueue();
      expect(next.phaseOf(telegram), MediaRecoveryPhase.ready);
    });

    test('without the note, other chats are not affected', () async {
      final container = await encryptedContainer();
      container.read(mediaRecoveryNoteProvider).show = () async =>
          fail('not encrypted');
      expect(
        await container
            .read(mediaRecoveryProvider.notifier)
            .recover(_photo(ChatNetwork.signal)),
        isTrue,
      );
    });

    testWidgets('the note says it in every language', (tester) async {
      tester.view
        ..physicalSize = const Size(320, 568)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final locale in AppL10n.supportedLocales) {
        bool? agreed;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(locale),
            theme: WeftTheme.build(),
            locale: locale,
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async =>
                    agreed = await showMediaRecoveryNote(context),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.byType(FilledButton));
        await tester.pumpAndSettle();
        expect(agreed, isTrue, reason: '$locale');
        expect(tester.takeException(), isNull, reason: '$locale');
      }
    });
  });

  group('in the full-screen viewer', () {
    late File picture;
    setUp(() {
      final directory = Directory.systemTemp.createTempSync('sennit-test');
      addTearDown(() => directory.deleteSync(recursive: true));
      picture = File('${directory.path}/photo.jpg')..writeAsBytesSync(kPhoto);
    });

    Future<void> openViewer(WidgetTester tester, List<WeftMessage> items) =>
        tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...overrides(),
              mediaFileStoreProvider.overrideWithValue(_Store(server, picture)),
              mediaWindowsProvider.overrideWithValue(
                MediaWindows(_NoWindows(), supported: false),
              ),
            ].cast(),
            child: MaterialApp(
              theme: WeftTheme.build(),
              localizationsDelegates: weftLocalizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: MediaViewer(items: items, initialIndex: 0),
            ),
          ),
        );

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    for (final network in kPhoneKeepsMedia) {
      testWidgets('swiping never asks the phone (${network.name})', (
        tester,
      ) async {
        server.found[_new] = MediaAvailability.available;
        await openViewer(tester, [
          for (var i = 0; i < 6; i++) _photo(network, id: '\$page$i'),
        ]);
        await settle(tester);
        for (var i = 0; i < 5; i++) {
          await tester.fling(
            find.byType(PageView),
            const Offset(-400, 0),
            1000,
          );
          await settle(tester);
        }
        expect(bridge.asked, isEmpty);
        expect(find.text('No longer on the server'), findsOneWidget);

        await tester.tap(find.text('Load from ${network.label}'));
        await settle(tester);
        expect(bridge.asked, [r'$page5'], reason: 'one tap, one request');
        expect(find.text('No longer on the server'), findsNothing);
        expect(find.byType(Image), findsOneWidget);
      });
    }
  });

  group('on screen', () {
    Future<void> show(
      WidgetTester tester,
      Widget child, {
      Locale locale = const Locale('en'),
      bool published = true,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: overrides(published: published).cast(),
          child: MaterialApp(
            theme: WeftTheme.build(),
            locale: locale,
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(body: Center(child: child)),
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    testWidgets('a pause says when to try again', (tester) async {
      applyClockFormat(use24Hour: true);
      Future<void> tap(Map<String, Object> answer, String id) async {
        bridge.answers
          ..clear()
          ..add(answer);
        await show(
          tester,
          MediaAttachment(
            key: ValueKey(id),
            message: _photo(ChatNetwork.signal, id: id),
            own: false,
          ),
        );
        await tester.tap(find.text('Load from Signal'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
      }

      await withClock(
        Clock.fixed(DateTime(2026, 12, 27, 14, 20, 30)),
        () async {
          const minutes = 60000;
          await tap({
            'status': 'no_answer',
            'retry_after_ms': 15 * minutes,
          }, r'$offline');
          // 14:35:30 is not over yet at 14:35.
          expect(
            find.textContaining(
              RegExp(r'didn’t answer. Try again after 14:36$'),
            ),
            findsOneWidget,
          );
          await tap({
            'status': 'later',
            'retry_after_ms': 20 * 60 * minutes,
          }, r'$limit');
          expect(
            find.textContaining(
              RegExp(r'Too many at once. Try again after Mon.* 10:21$'),
            ),
            findsOneWidget,
          );
        },
      );
    });

    testWidgets('a tap loads the picture from the messenger', (tester) async {
      final semantics = tester.ensureSemantics();
      server.found[_new] = MediaAvailability.available;
      bridge.hold = Completer();
      await show(
        tester,
        MediaAttachment(message: _photo(ChatNetwork.signal), own: false),
      );
      expect(find.text('No longer on the server'), findsOneWidget);
      expect(find.text('Load from Signal'), findsOneWidget);
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      expect(
        find.bySemanticsLabel(
          RegExp('No longer on the server.*Load from Signal'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Load from Signal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('Loading from Signal…'), findsOneWidget);
      bridge.hold!.complete();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Loading from Signal…'), findsNothing);
      semantics.dispose();
    });

    testWidgets('says plainly when nobody has it any more', (tester) async {
      bridge.answers
        ..clear()
        ..add({'status': 'gone'});
      await show(
        tester,
        MediaAttachment(message: _photo(ChatNetwork.signal), own: false),
      );
      await tester.tap(find.text('Load from Signal'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('Signal no longer has it'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('a phone that is off can be asked again', (tester) async {
      server.found[_new] = MediaAvailability.available;
      bridge.answers
        ..clear()
        ..addAll([
          {'status': 'no_answer'},
          _ready,
        ]);
      await show(
        tester,
        MediaAttachment(message: _photo(ChatNetwork.whatsapp), own: false),
      );
      await tester.tap(find.text('Load from WhatsApp'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('Your phone didn’t answer'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('an older server gets a plain line and no button', (
      tester,
    ) async {
      await show(
        tester,
        MediaAttachment(message: _photo(ChatNetwork.signal), own: false),
        published: false,
      );
      expect(find.text('No longer on the server'), findsOneWidget);
      expect(find.textContaining('Load from'), findsNothing);
    });

    testWidgets('an ordinary failure looks as before', (tester) async {
      server.found[''] = MediaAvailability.unknown;
      await show(
        tester,
        MediaAttachment(message: _photo(ChatNetwork.signal), own: false),
      );
      expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    });

    testWidgets('a small album tile shows a symbol and loads on a tap', (
      tester,
    ) async {
      server.found[_new] = MediaAvailability.available;
      await show(
        tester,
        MediaTile(
          message: _photo(ChatNetwork.signal),
          label: 'Photo 1 of 4',
          size: 100,
        ),
      );
      expect(find.byIcon(Icons.cloud_download_outlined), findsOneWidget);
      await tester.tap(find.byType(MediaTile));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('the words fit in every language and at large text sizes', (
      tester,
    ) async {
      for (final locale in AppL10n.supportedLocales) {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await show(
          tester,
          MediaAttachment(
            key: ValueKey(locale),
            message: _photo(ChatNetwork.signal),
            own: false,
          ),
          locale: locale,
        );
        expect(tester.takeException(), isNull, reason: '$locale');
        expect(find.textContaining('Signal'), findsOneWidget);
      }
    });
  });
}
