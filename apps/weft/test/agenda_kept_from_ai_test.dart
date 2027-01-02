/// What appointment detection may send to an AI: nothing of a chat or network
/// kept from AI, and no text message to Sennit AI.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/ai_sources.dart';
import 'package:weft/app/auto_reply_providers.dart';
import 'package:weft/app/billing_providers.dart' show sennitAiEnabledProvider;
import 'package:weft/app/image_reader_providers.dart';
import 'package:weft/app/search_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart' show setTodoChatExcluded;
import 'package:weft/services/agenda/agenda_service.dart';
import 'package:weft/services/ai/auto_reply_service.dart';
import 'package:weft/services/ai/image_reading.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_search/weft_search.dart';
import 'package:weft_store/weft_store.dart';

const _room = '!room:example.org';
const _other = '!other:example.org';

/// A day ahead, with neither a time nor a word for an appointment: only the
/// search model can admit it.
String _bareDate() {
  final d = DateTime.now().add(const Duration(days: 10));
  return '${d.day}.${d.month}.${d.year}';
}

WeftMessage _message(
  String id, {
  String body = '',
  ChatNetwork network = ChatNetwork.whatsapp,
  MessageKind kind = MessageKind.text,
  String room = _room,
}) => WeftMessage(
  eventId: id,
  roomId: room,
  network: network,
  senderId: '@lea:example.org',
  senderName: 'Lea',
  timestamp: DateTime.now().subtract(const Duration(hours: 2)),
  kind: kind,
  isOwn: false,
  body: body,
);

class _Recognizer implements ImageTextRecognizer {
  int calls = 0;

  @override
  Future<String?> recognize(Uint8List bytes) async {
    calls++;
    return 'dinner friday at 8pm';
  }
}

class _Search implements EmbeddingProvider {
  int calls = 0;

  @override
  String get modelId => 'own-search-model';

  @override
  Future<List<Int8List>> embed(List<String> texts) async {
    calls++;
    return [
      for (final _ in texts) Int8List.fromList([127, 0]),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Everything appointment detection could send, counted.
class _Rig {
  _Rig._(this.server, this.service, this.stores);

  static Future<_Rig> start({bool sennitAi = false}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final stores = WeftStores.inMemory();
    if (sennitAi) {
      stores.settings.setString(WeftSettings.aiSource, AiSource.sennitAi.id);
    }
    late final _Rig rig;
    final base = 'http://127.0.0.1:${server.port}/v1';
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        sennitAiEnabledProvider.overrideWithValue(true),
        autoReplyEndpointProvider.overrideWithValue(
          AutoReplyEndpoint(baseUrl: base, model: 'model'),
        ),
        embeddingProviderProvider.overrideWith((_) => rig.search),
        imageReaderProvider.overrideWith(
          (_) => ImageReader(
            vision: () => (baseUrl: base, model: 'model', apiKey: null),
            bytesOf: (_) async => Uint8List.fromList([1, 2, 3]),
            shrink: (bytes) async => (bytes: bytes, mimeType: 'image/jpeg'),
            recognizer: rig.recognizer,
            client: HttpLlmClient(
              MockClient((_) async {
                rig.picturesSent++;
                return http.Response('{}', 500);
              }),
            ),
          ),
        ),
      ],
    );
    rig = _Rig._(server, container.read(agendaServiceProvider), stores);
    server.listen((request) async {
      rig.asked.add(await utf8.decodeStream(request));
      request.response.statusCode = 500;
      await request.response.close();
    });
    addTearDown(() async {
      container.dispose();
      await server.close(force: true);
    });
    return rig;
  }

  final HttpServer server;
  final AgendaService service;
  final WeftStores stores;
  final recognizer = _Recognizer();
  final search = _Search();
  int picturesSent = 0;

  /// The bodies of the requests for a title.
  final asked = <String>[];

  /// A picture, a bare date and a tap on an appointment in [network].
  Future<void> useAll({ChatNetwork network = ChatNetwork.whatsapp}) async {
    final picture = await service.detect(
      _message(r'$picture', network: network, kind: MessageKind.image),
    );
    // Dates are still found on this device.
    expect(picture, isNotNull);
    await service.detect(
      _message(r'$bare', network: network, body: _bareDate()),
    );
    final text = _message(
      r'$text',
      network: network,
      body: 'dinner friday at 8pm',
    );
    final found = await service.detect(text);
    expect(found, isNotNull);
    await service.detailsFor(text, found!, conversation: [text]);
  }

  void expectNothingSent() {
    expect(picturesSent, 0, reason: 'picture');
    expect(search.calls, 0, reason: 'search model');
    expect(asked, isEmpty, reason: 'title');
    expect(recognizer.calls, 1);
  }
}

void main() {
  test('a chat kept from AI sends nothing', () async {
    final rig = await _Rig.start();
    setTodoChatExcluded(rig.stores.settings, _room, excluded: true);
    await rig.useAll();
    rig.expectNothingSent();
  });

  test('a network kept from AI sends nothing', () async {
    final rig = await _Rig.start();
    rig.stores.settings.setJson(WeftSettings.remoteExcludedNetworks, {
      'networks': [ChatNetwork.whatsapp.id],
    });
    await rig.useAll();
    rig.expectNothingSent();
  });

  test('MMS sends nothing to Sennit AI', () async {
    final rig = await _Rig.start(sennitAi: true);
    await rig.useAll(network: ChatNetwork.sms);
    // The search model here is the user's own, which may have a text.
    expect(rig.picturesSent, 0);
    expect(rig.asked, isEmpty);
    expect(rig.recognizer.calls, 1);
  });

  test('MMS may go to a model of the user\'s own', () async {
    final rig = await _Rig.start();
    await rig.useAll(network: ChatNetwork.sms);
    expect(rig.picturesSent, 1);
    expect(rig.search.calls, greaterThan(0));
    expect(rig.asked, hasLength(1));
  });

  test('a title asked of Sennit AI leaves out the text messages', () async {
    final rig = await _Rig.start(sennitAi: true);
    final sms = _message(
      r'$sms',
      network: ChatNetwork.sms,
      room: _other,
      body: 'the locksmith comes',
    );
    final text = _message(r'$text', body: 'dinner friday at 8pm');
    final found = await rig.service.detect(text);
    await rig.service.detailsFor(text, found!, conversation: [sms, text]);
    expect(rig.asked.single, contains('dinner friday'));
    expect(rig.asked.single, isNot(contains('locksmith')));
  });
}
