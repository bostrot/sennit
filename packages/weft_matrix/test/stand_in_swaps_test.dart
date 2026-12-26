import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Whose stand-in an account replaced, read from a group's membership events
/// as a homeserver returns them after a bridge has made the exchange.
void main() {
  const bot = '@signalbot:example.org';
  const tom = '@tomexample:example.org';
  const ada = '@adasample:example.org';
  const tomSignal = '@signal_0a1b2c3d:example.org';
  const adaSignal = '@signal_4e5f6a7b:example.org';
  const gone = 'User is not in remote chat';

  var count = 0;
  sdk.MatrixEvent event(
    String userId,
    String membership,
    int second, {
    String? by,
    Map<String, Object?> also = const {},
  }) => sdk.MatrixEvent(
    type: 'm.room.member',
    stateKey: userId,
    senderId: by ?? userId,
    eventId: '\$${count++}',
    originServerTs: DateTime(2026, 12).add(Duration(seconds: second)),
    content: {'membership': membership, ...also},
  );
  sdk.MatrixEvent invite(String id, int second, {String by = bot}) => event(
    id,
    'invite',
    second,
    by: by,
    also: {'fi.mau.will_auto_accept': true},
  );
  sdk.MatrixEvent removed(
    String id,
    int second, {
    String by = bot,
    String? reason = gone,
  }) => event(
    id,
    'leave',
    second,
    by: by,
    also: {'reason': ?reason, 'displayname': 'Tom Example (Signal)'},
  );

  Map<String, String> swaps(List<sdk.MatrixEvent> events) => {
    for (final MapEntry(:key, :value) in standInSwaps(
      events,
      bot: bot,
      network: ChatNetwork.signal,
    ).entries)
      key: value.userId,
  };

  test('the account in the exchange belongs to the stand-in taken out', () {
    final found = standInSwaps(
      [removed(tomSignal, 102), event(tom, 'join', 101), invite(tom, 100)],
      bot: bot,
      network: ChatNetwork.signal,
    );
    expect(found.keys, [tom]);
    expect(found[tom]!.userId, tomSignal);
    expect(found[tom]!.name, 'Tom Example (Signal)');
  });

  test('two exchanges far apart are two people', () {
    expect(
      swaps([
        invite(tom, 0),
        event(tom, 'join', 1),
        removed(tomSignal, 2),
        invite(ada, 1000),
        event(ada, 'join', 1001),
        removed(adaSignal, 1002),
      ]),
      {tom: tomSignal, ada: adaSignal},
    );
  });

  group('nothing is said when', () {
    test('two accounts come in together', () {
      expect(
        swaps([
          invite(tom, 0),
          event(tom, 'join', 1),
          invite(ada, 2),
          event(ada, 'join', 3),
          removed(tomSignal, 4),
        ]),
        isEmpty,
      );
    });

    test('two stand-ins are taken out together', () {
      expect(
        swaps([
          invite(tom, 0),
          event(tom, 'join', 1),
          removed(tomSignal, 2),
          removed(adaSignal, 3),
        ]),
        isEmpty,
      );
    });

    test('somebody left the group of their own accord', () {
      expect(
        swaps([
          invite(tom, 0),
          event(tom, 'join', 1),
          event(adaSignal, 'leave', 2),
          removed(adaSignal, 3, reason: null),
        ]),
        isEmpty,
      );
    });

    test('anybody but the bridge invited or removed them', () {
      expect(
        swaps([
          invite(tom, 0, by: ada),
          event(tom, 'join', 1),
          removed(tomSignal, 2),
        ]),
        isEmpty,
      );
      expect(
        swaps([
          invite(tom, 0),
          event(tom, 'join', 1),
          removed(tomSignal, 2, by: ada),
        ]),
        isEmpty,
      );
    });

    test('the account never joined', () {
      expect(swaps([invite(tom, 0), removed(tomSignal, 2)]), isEmpty);
    });

    test('the stand-in was taken out at another time', () {
      expect(
        swaps([
          invite(tom, 0),
          event(tom, 'join', 1),
          removed(tomSignal, 3600),
        ]),
        isEmpty,
      );
    });

    test('the stand-in came back', () {
      expect(
        swaps([
          invite(tom, 0),
          event(tom, 'join', 1),
          removed(tomSignal, 2),
          event(tomSignal, 'join', 9000),
        ]),
        isEmpty,
      );
    });

    test('two exchanges name different people', () {
      expect(
        swaps([
          invite(tom, 0),
          event(tom, 'join', 1),
          removed(tomSignal, 2),
          invite(tom, 9000),
          event(tom, 'join', 9001),
          removed(adaSignal, 9002),
        ]),
        isEmpty,
      );
    });
  });
}
