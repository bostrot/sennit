import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Mutes carried to the network: the command a bridge reads, and Sennit
/// keeping it out of the conversation.
void main() {
  late sdk.Room room;

  setUpAll(() async {
    final client = sdk.Client(
      'weft-network-mute-test',
      database: await sdk.MatrixSdkDatabase.init(
        'weft-network-mute-test',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    );
    room = sdk.Room(id: '!room:example.org', client: client);
  });

  sdk.Event event(
    String type,
    Map<String, Object?> content, {
    String sender = '@me:example.org',
  }) => sdk.Event(
    type: type,
    content: content,
    eventId: r'$e',
    senderId: sender,
    originServerTs: DateTime(2026, 12, 7),
    room: room,
  );

  test('the command starts with the prefix the bridge named', () {
    expect(bridgeMuteCommand('!tg', muted: true), {
      'msgtype': 'm.notice',
      'body': '!tg mute',
      kBridgeCommandKey: true,
    });
    expect(bridgeMuteCommand('!wa', muted: false)['body'], '!wa unmute');
    expect(isBridgeCommand(bridgeMuteCommand('!tg', muted: true)), isTrue);
    expect(isBridgeCommand({'msgtype': 'm.text', 'body': '!tg mute'}), isFalse);
  });

  test('the command is not a message in the conversation', () {
    final command = event(
      sdk.EventTypes.Message,
      bridgeMuteCommand('!tg', muted: true),
    );
    expect(
      mapEvent(
        command,
        network: ChatNetwork.telegram,
        ownUserId: '@me:example.org',
      ),
      isNull,
    );
    expect(roomActivityOf(command), isNull);
  });

  test('a bridge bot ticking the command off is not activity', () {
    final tick = event(sdk.EventTypes.Reaction, {
      'm.relates_to': {
        'rel_type': sdk.RelationshipTypes.reaction,
        'event_id': r'$command',
        'key': '✅️',
      },
    }, sender: '@telegrambot:example.org');
    expect(roomActivityOf(tick), isNull);

    final person = event(sdk.EventTypes.Reaction, {
      'm.relates_to': {
        'rel_type': sdk.RelationshipTypes.reaction,
        'event_id': r'$m',
        'key': '👍',
      },
    }, sender: '@telegram_42:example.org');
    expect(roomActivityOf(person), RoomActivityKind.reaction);
  });

  test('a rule silences its room when no action notifies', () {
    expect(pushActionsSilence(const []), isTrue);
    expect(pushActionsSilence(const ['dont_notify']), isTrue);
    expect(pushActionsSilence(const ['notify']), isFalse);
    expect(
      pushActionsSilence(const [
        'notify',
        {'set_tweak': 'sound', 'value': 'default'},
      ]),
      isFalse,
    );
  });

  test('only bridges that can mute on the network are asked to', () {
    expect(kMuteRelayNetworks, contains(ChatNetwork.telegram));
    expect(kMuteRelayNetworks, contains(ChatNetwork.whatsapp));
    expect(kMuteRelayNetworks, isNot(contains(ChatNetwork.signal)));
    expect(kMuteRelayNetworks, isNot(contains(ChatNetwork.discord)));
  });
}
