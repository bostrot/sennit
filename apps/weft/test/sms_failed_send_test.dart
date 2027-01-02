/// "Try again" and "Discard" on a text that did not go out, from the inbox
/// repository the chat screen talks to down to the phone's channel.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/sms_chat_repository.dart';
import 'package:weft/services/sms/sms_platform.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_sms/weft_sms.dart';
import 'package:weft_store/weft_store.dart';

import 'support/sms_fixtures.dart';

class _OfflineSession extends WeftMatrixSession {
  _OfflineSession(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _SignedInClient extends sdk.Client {
  _SignedInClient(
    super.clientName, {
    required super.database,
    super.httpClient,
  });

  @override
  String? get userID => '@me:example.org';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const room = 'sms:thread:7';
  const failed = 'sms:msg:11';

  late FakeSmsChannel platform;
  late SmsChatRepository sms;
  late SearchStore search;
  late MatrixChatRepository repository;

  setUp(() async {
    platform = FakeSmsChannel()
      ..threads = [smsThreadRow(snippet: 'on my way')]
      ..messages = [
        smsRow(id: '10', body: 'where are you?', timestamp: 1700000000000),
        smsRow(
          id: '11',
          body: 'on my way',
          timestamp: 1700000001000,
          type: SmsProviderType.failed,
        ),
      ];
    final gateway = SmsPlatform(channel: platform.channel);
    sms = SmsChatRepository(gateway: gateway);

    final db = WeftDatabase.openAt(':memory:');
    search = SearchStore(db);
    final name = 'sms-failed-${DateTime.now().microsecondsSinceEpoch}';
    final client = _SignedInClient(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
      httpClient: MockClient((_) async => http.Response('{}', 200)),
    );
    repository = MatrixChatRepository(
      _OfflineSession(client),
      sms: sms,
      searchStore: search,
    );
    addTearDown(() async {
      await repository.dispose();
      await gateway.dispose();
      platform.dispose();
      db.dispose();
    });
    await pumpEventQueue();
  });

  Future<List<String>> shown() async {
    final timeline = await repository.timelineFor(room);
    await timeline.loadMore();
    return [
      for (final m in timeline.view().messages) '${m.body} ${m.deliveryState}',
    ];
  }

  test('sent again, the text takes the place of the failed one', () async {
    expect(await shown(), [
      'on my way DeliveryState.failed',
      'where are you? null',
    ]);

    platform.sentRow = smsRow(
      id: '12',
      body: 'on my way',
      timestamp: 1700000009000,
      type: SmsProviderType.outbox,
    );
    await repository.retryFailedSend(room, failed);

    expect(platform.arguments['resendMessage'], {'id': '11'});
    expect(await shown(), [
      'on my way DeliveryState.sending',
      'where are you? null',
    ]);
    expect(sms.chats.single.lastMessage?.deliveryState, DeliveryState.sending);
    expect(await search.keywordSearch('way'), hasLength(1));
  });

  test('not sent again, the failed text stays and the screen hears', () async {
    platform.failures = {'resendMessage': 'not_stored'};
    await shown();

    await expectLater(
      repository.retryFailedSend(room, failed),
      throwsA(isA<SmsSendRefused>()),
    );

    expect((await shown()).first, 'on my way DeliveryState.failed');
  });

  test('discarded, the text is gone from chat, inbox and search', () async {
    await shown();
    platform
      ..threads = [smsThreadRow(snippet: 'where are you?')]
      ..messages = [platform.messages.first];

    await repository.discardFailedSend(room, failed);

    expect(platform.arguments['deleteFailedMessage'], {'id': '11'});
    expect(await shown(), ['where are you? null']);
    expect(sms.chats.single.lastMessage?.body, 'where are you?');
    expect(await search.keywordSearch('way'), isEmpty);
  });

  test('older messages stay within reach of a long thread', () async {
    platform.messages = [
      platform.messages.last,
      for (var i = 0; i < 300; i++)
        smsRow(id: 'old$i', timestamp: 1600000000000 - i * 1000),
    ];
    final timeline = await repository.timelineFor(room);

    await repository.discardFailedSend(room, failed);
    platform.messages = platform.messages.sublist(1);
    for (var i = 0; i < 12; i++) {
      await timeline.loadMore();
    }

    expect(timeline.view().messages, hasLength(300));
  });

  test('a thread with nothing but the discarded text goes with it', () async {
    platform.threads = const [];

    await repository.discardFailedSend(room, failed);

    expect(sms.chats, isEmpty);
  });

  test('a text that cannot be deleted stays, and the screen hears', () async {
    platform.deletes = false;
    await shown();

    await expectLater(
      repository.discardFailedSend(room, failed),
      throwsStateError,
    );

    expect((await shown()).first, 'on my way DeliveryState.failed');
  });
}
