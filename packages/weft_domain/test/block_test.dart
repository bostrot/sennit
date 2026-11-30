import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  const wa = BlockLeg(
    userId: '@whatsapp_4915100012345:example.org',
    network: ChatNetwork.whatsapp,
    name: 'Anna',
    roomId: '!wa:example.org',
    canBlockOnNetwork: true,
  );
  const kleinanzeigen = BlockLeg(
    userId: '@kleinanzeigen_77:example.org',
    network: ChatNetwork.kleinanzeigen,
    name: 'Anna K.',
    roomId: '!ka:example.org',
  );
  const matrix = BlockLeg(
    userId: '@anna:matrix.org',
    network: ChatNetwork.matrix,
    name: 'Anna',
    roomId: '!mx:example.org',
  );

  group('BlockTarget', () {
    test('splits a merged contact into network blocks and hidden-only', () {
      const target = BlockTarget(
        chatId: 'merged:anna',
        name: 'Anna',
        legs: [wa, kleinanzeigen, matrix],
      );
      expect(target.networkBlockable, [ChatNetwork.whatsapp]);
      // Matrix is neither: the ignore list is the whole block there.
      expect(target.hiddenOnly, [ChatNetwork.kleinanzeigen]);
    });

    test('travels to Sennit Web and back unchanged', () {
      const target = BlockTarget(
        chatId: 'merged:anna',
        name: 'Anna',
        legs: [wa, matrix],
        canReport: true,
        latestEventId: r'$spam',
      );
      final back = BlockTarget.fromJson(target.toJson());
      expect(back.legs, target.legs);
      expect(back.canReport, isTrue);
      expect(back.latestEventId, r'$spam');
      expect(back.name, 'Anna');
    });
  });

  test('options and outcome survive the wire', () {
    const options = BlockOptions(
      leave: true,
      report: ReportReason.harassment,
      blockOnNetwork: true,
    );
    final back = BlockOptions.fromJson(options.toJson());
    expect(back.leave, isTrue);
    expect(back.report, ReportReason.harassment);
    expect(back.blockOnNetwork, isTrue);
    expect(BlockOptions.fromJson(const BlockOptions().toJson()).report, isNull);

    const outcome = BlockOutcome(
      blockedOnNetwork: [ChatNetwork.signal],
      networkRefused: [ChatNetwork.whatsapp],
      reportFailed: true,
    );
    final o = BlockOutcome.fromJson(outcome.toJson());
    expect(o.blockedOnNetwork, [ChatNetwork.signal]);
    expect(o.networkRefused, [ChatNetwork.whatsapp]);
    expect(o.reportFailed, isTrue);
    expect(o.reported, isFalse);
  });

  test('report reasons reach the admins in English', () {
    expect(ReportReason.spam.reportText, 'Spam');
    expect(ReportReason.scam.reportText, 'Scam or fraud');
  });

  group('ignore list', () {
    test('adds and removes without losing what others wrote', () {
      final current = {
        'ignored_users': {
          '@old:example.org': {'note': 'from another client'},
        },
        'extra': 1,
      };
      final added = ignoredUsersContent(current, add: ['@new:example.org']);
      expect(ignoredUsersOf(added), {'@old:example.org', '@new:example.org'});
      expect((added['ignored_users']! as Map)['@old:example.org'], {
        'note': 'from another client',
      });
      expect(added['extra'], 1);

      final removed = ignoredUsersContent(added, remove: ['@old:example.org']);
      expect(ignoredUsersOf(removed), {'@new:example.org'});
    });

    test('starts from nothing', () {
      expect(ignoredUsersOf(null), isEmpty);
      expect(ignoredUsersOf(ignoredUsersContent(null, add: ['@a:b'])), {
        '@a:b',
      });
    });
  });

  group('blockedPeople', () {
    test('the ignore list decides who is blocked; records only name them', () {
      final people = blockedPeople(
        ignored: ['@whatsapp_1:example.org', '@zed:other.org'],
        records: {
          '@whatsapp_1:example.org': const BlockedPerson(
            userId: '@whatsapp_1:example.org',
            network: ChatNetwork.whatsapp,
            name: 'Bernd',
            blockedOnNetwork: true,
          ),
          // Unblocked from another client: the record outlived the entry.
          '@gone:example.org': const BlockedPerson(
            userId: '@gone:example.org',
            network: ChatNetwork.signal,
            name: 'Gone',
          ),
        },
        networkOf: (id) => ChatNetwork.matrix,
      );
      expect(
        [for (final p in people) p.displayName],
        ['@zed:other.org', 'Bernd'],
      );
      expect(people.last.blockedOnNetwork, isTrue);
      expect(people.first.network, ChatNetwork.matrix);
    });
  });
}
