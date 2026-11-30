import 'package:flutter_test/flutter_test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

void main() {
  group('network blocking from room features', () {
    test('offered only where the bridge declares block_user', () {
      expect(
        canBlockOnNetworkFromFeatures([
          {'id': 'fi.mau.whatsapp.capabilities', 'block_user': true},
        ]),
        isTrue,
      );
      // A bridge built before the feature, or one that cannot: hidden in
      // Sennit only, never a promise the bridge then refuses.
      expect(
        canBlockOnNetworkFromFeatures([
          {'id': 'kleinanzeigen', 'delete_chat': true},
        ]),
        isFalse,
      );
      expect(canBlockOnNetworkFromFeatures(const []), isFalse);
      expect(
        canBlockOnNetworkFromFeatures([
          {'block_user': 'yes'},
        ]),
        isFalse,
      );
    });

    test('the block event is what bridgev2 reads', () {
      expect(kBlockUserEventType, 'com.beeper.block_user');
      expect(blockUserContent(block: true), {'block': true});
      expect(blockUserContent(block: false), {'block': false});
    });
  });

  group('report payload', () {
    test('event report carries the reason in English', () {
      expect(reportEventBody(ReportReason.spam), {'reason': 'Spam'});
      expect(
        reportEventPath('!room:example.org', r'$event'),
        '/client/v3/rooms/!room%3Aexample.org/report/%24event',
      );
    });

    test('user report goes to the reported user', () {
      expect(reportUserBody(ReportReason.harassment), {
        'reason': 'Harassment or abuse',
      });
      expect(
        reportUserPath('@pamel_wade2:matrix.org'),
        '/client/v3/users/%40pamel_wade2%3Amatrix.org/report',
      );
    });
  });

  group('block records', () {
    const bernd = BlockedPerson(
      userId: '@signal_b:example.org',
      network: ChatNetwork.signal,
      name: 'Bernd',
      roomId: '!b:example.org',
      blockedOnNetwork: true,
    );

    test('round-trip through account data', () {
      final content = blockedRecordsWith(null, bernd);
      expect(blockedRecordsOf(content), {bernd.userId: bernd});
      expect(
        blockedRecordsOf(blockedRecordsWithout(content, [bernd.userId])),
        isEmpty,
      );
    });

    test('a broken entry does not hide the rest', () {
      final content = {
        ...blockedRecordsWith(null, bernd),
        '@broken:example.org': 'not a map',
        '@also:example.org': {'net': 42},
      };
      expect(blockedRecordsOf(content).keys, [bernd.userId]);
    });
  });
}
