import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

void main() {
  late sdk.Room room;

  setUpAll(() async {
    final client = sdk.Client(
      'weft-ghost-names-test',
      database: await sdk.MatrixSdkDatabase.init(
        'weft-ghost-names-test',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    );
    room = sdk.Room(id: '!group:example.org', client: client);
  });

  sdk.User user(String id, {String? name}) =>
      sdk.User(id, room: room, displayName: name, membership: 'join');

  test('drops the network tag a bridge puts on a ghost name', () {
    expect(stripNetworkTag('Anna (WA)'), 'Anna');
    expect(stripNetworkTag('Anna (Signal)'), 'Anna');
    expect(stripNetworkTag('Team (Berlin)'), 'Team (Berlin)');
    expect(stripNetworkTag('(WA)'), '(WA)');
  });

  test('a ghost id stands for its id on the remote network', () {
    expect(
      ghostRemoteId('@whatsapp_4915112345678:hs', ChatNetwork.whatsapp),
      '4915112345678',
    );
    expect(
      ghostRemoteId('@_telegram_123456:hs', ChatNetwork.telegram),
      '123456',
    );
    expect(ghostRemoteId('@anna:hs', ChatNetwork.matrix), '@anna:hs');
  });

  test('a named ghost is called by its name, without the tag', () {
    expect(
      ghostDisplayName(
        user('@whatsapp_4915112345678:hs', name: 'Anna (WA)'),
        ChatNetwork.whatsapp,
      ),
      'Anna',
    );
  });

  test('an unnamed phone-number ghost is shown as the number', () {
    expect(
      ghostDisplayName(
        user('@whatsapp_4915112345678:hs'),
        ChatNetwork.whatsapp,
      ),
      '+4915112345678',
    );
  });

  test('an unnamed Matrix user keeps the SDK fallback', () {
    expect(ghostDisplayName(user('@anna:hs'), ChatNetwork.matrix), 'Anna');
  });
}
