import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/bridge_endpoints.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/media_recovery.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/missing_media_source.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft/features/chat/media_gallery.dart';
import 'package:weft/services/attachments/local_media_storage.dart';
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
);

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
      for (var i = 0; i < 12; i++) {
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

    test('a few at a time', () async {
      server.found[_new] = MediaAvailability.available;
      bridge.hold = Completer();
      final recovery = container().read(mediaRecoveryProvider.notifier);
      final photos = [
        for (var i = 0; i < 6; i++) _photo(ChatNetwork.signal, id: '\$photo$i'),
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
