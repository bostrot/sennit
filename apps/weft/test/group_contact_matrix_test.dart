import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/chat_nicknames.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_richtext/weft_richtext.dart';

import 'support/bridged_group.dart';

/// A merged contact is the same person in a group as in their own chat,
/// whichever of their accounts is in it and however they were merged.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BridgedGroup account;
  late MatrixChatRepository repository;

  setUp(() async => account = await BridgedGroup.open());
  tearDown(() => repository.dispose());

  String picture(String id) => repository.avatarUrlFor(id, roomId: groupRoom)!;

  Future<Map<String, WeftMessage>> timeline() async {
    final timeline = await repository.timelineFor(
      repository.chatForRoom(groupRoom)!.id,
    );
    var view = timeline.view();
    while (view.messages.every((m) => m.eventId != r'$one') &&
        timeline.hasMoreHistory) {
      view = await timeline.loadMoreUntilVisibleGrowth();
    }
    return {for (final m in view.messages) m.eventId: m};
  }

  /// The three chats with Mara, merged by hand, or the two of the bridges as
  /// they were once merged without being asked.
  Future<void> start({required bool byHand, required String inGroup}) async {
    account
      ..direct(maraMatrixRoom, maraMatrix, byHand ? null : 'Mara Sample')
      ..direct(
        maraWhatsAppRoom,
        maraWhatsApp,
        byHand ? 'Mara S. (WA)' : 'Mara Lou Sample (WA)',
        picture: 'mxc://example.org/mara',
      )
      ..direct(
        maraSignalRoom,
        maraSignal,
        byHand ? 'M. (Signal)' : 'Mara Sample (Signal)',
      );
    if (!byHand) {
      for (final (id, network, chat) in [
        (maraWhatsAppRoom, 'whatsapp', '4915100012345@s.whatsapp.net'),
        (maraSignalRoom, 'signal', '0a1b2c3d'),
      ]) {
        final room = account.client.getRoomById(id)!;
        account.portal(room, network, chat);
        // Written to before, so it is no message request.
        await account.say(room, '\$own-$network', me, 'Hello');
      }
    }
    final room = account.group({
      inGroup: inGroup == maraSignal ? 'M. (Signal)' : 'marasample',
      jule: 'Jule (Signal)',
      tilman: 'Tilman (Signal)',
    });
    await account.say(room, r'$one', inGroup, 'Who brings the ladder?');
    await account.say(room, r'$two', jule, 'Me', replyTo: r'$one');
    await account.say(
      room,
      r'$three',
      tilman,
      'Thanks marasample!',
      html: 'Thanks ${mentionOf(inGroup, 'marasample')}!',
    );
    await account.react(room, r'$like', inGroup, r'$three');
    repository = await account.repository(
      store: byHand
          ? null
          : BridgedGroup.mergedBefore(maraWhatsApp, maraSignal),
    );
    if (byHand) {
      await repository.mergeHandles(maraMatrix, maraWhatsApp);
      await repository.mergeHandles(maraMatrix, maraSignal);
      repository.debugRebuild();
    } else {
      final graph = repository.identityGraph;
      expect(graph.contactIdOf(maraWhatsApp), graph.contactIdOf(maraSignal));
      // An account of their own the user has to vouch for.
      expect(
        graph.contactIdOf(maraMatrix),
        isNot(graph.contactIdOf(maraSignal)),
      );
      await repository.mergeHandles(maraWhatsApp, maraMatrix);
      repository.debugRebuild();
    }
    expect(repository.identityGraph.contactIdForUser(maraMatrix), isNotNull);
    expect(
      {
        for (final id in [maraMatrix, maraWhatsApp, maraSignal])
          repository.identityGraph.contactIdForUser(id),
      },
      hasLength(1),
      reason: 'the three accounts are one contact',
    );
  }

  for (final byHand in [true, false]) {
    for (final inGroup in [maraSignal, maraMatrix]) {
      final how = byHand ? 'merged by hand' : 'merged by itself';
      final who = inGroup == maraSignal ? 'stand-in' : 'own Matrix account';
      final name = byHand ? 'Mara S.' : 'Mara Lou Sample';

      group('$how, in the group with the $who:', () {
        setUp(() => start(byHand: byHand, inGroup: inGroup));

        test('the contact page and the member list agree', () async {
          final own = repository.chatForRoom(maraWhatsAppRoom)!;
          expect(own.title, name);
          final members = await repository.membersOf(
            repository.chatForRoom(groupRoom)!.id,
          );
          expect([
            for (final m in members) m.displayName,
          ], unorderedEquals(['Robin', name, 'Jule', 'Tilman']));
          final mara = members.firstWhere((m) => m.userId == inGroup);
          expect(mara.avatarUrl, own.avatarUrl);
          expect(mara.avatarUrl, contains('mara'));
          expect(ChatMember.countOf(members), 4);
        });

        test('messages, quotes, mentions and pictures do too', () async {
          final messages = await timeline();
          expect(messages[r'$one']!.senderName, name);
          expect(messages[r'$two']!.senderName, 'Jule');
          expect(messages[r'$two']!.replyPreview!.senderName, name);
          expect(plainTextOf(messages[r'$three']!), 'Thanks $name!');
          // What was sent stays what was sent.
          expect(messages[r'$three']!.body, 'Thanks marasample!');
          expect(picture(inGroup), contains('mara'));
          expect(
            messages[r'$three']!.reactions.single.senderIds.map(
              (id) => repository.personFor(id)?.name,
            ),
            [name],
          );
        });

        test('the chat list preview too', () async {
          Chat group() => repository.chatForRoom(groupRoom)!;
          expect(plainTextOf(group().lastMessage!), contains(name));
          await account.say(
            account.client.getRoomById(groupRoom)!,
            r'$four',
            inGroup,
            'See you',
          );
          repository.debugRebuild();
          expect(group().lastMessage!.senderName, name);
        });

        test('typing and notifications too', () async {
          final room = account.client.getRoomById(groupRoom)!;
          room.ephemerals['m.typing'] = sdk.BasicEvent(
            type: 'm.typing',
            content: {
              'user_ids': [inGroup],
            },
          );
          expect(repository.typingIn(groupRoom), [name]);

          final session = MatrixNotificationSession.forClient(
            account.client,
            people: repository.personFor,
          );
          final message = await session.messageFor(
            roomId: groupRoom,
            eventId: r'$one',
          );
          expect(message!.senderName, name);
          final mention = await session.messageFor(
            roomId: groupRoom,
            eventId: r'$three',
          );
          final shown = NotificationContent.forMessage(
            chat: repository.chatForRoom(groupRoom)!,
            message: mention!,
            policy: NotificationPolicy(),
          );
          expect(shown.body, contains('Thanks $name!'));
        });
      });
    }
  }

  test('an unmerged person keeps what the group calls them', () async {
    await start(byHand: true, inGroup: maraSignal);
    await repository.unmergeHandle(maraSignal);
    repository.debugRebuild();

    final messages = await timeline();
    expect(messages[r'$one']!.senderName, 'M.');
    final members = await repository.membersOf(groupRoom);
    expect(members.map((m) => m.displayName), contains('M.'));
  });

  test('a nickname and picture the user gave win, and changing them moves an '
      'open chat', () async {
    await start(byHand: true, inGroup: maraMatrix);
    expect((await timeline())[r'$one']!.senderName, 'Mara S.');
    repository
      ..setNicknames(
        const ChatNicknames(
          names: {maraWhatsAppRoom: 'Mausi'},
          photos: {maraWhatsAppRoom: 'data:image/png;base64,AA=='},
        ),
      )
      ..debugRebuild();

    final messages = await timeline();
    expect(messages[r'$one']!.senderName, 'Mausi');
    expect(picture(maraMatrix), 'data:image/png;base64,AA==');
  });

  test(
    'a story reply sends the name the network has, and shows ours',
    () async {
      await start(byHand: true, inGroup: maraMatrix);
      repository
        ..setNicknames(const ChatNicknames(names: {maraWhatsAppRoom: 'Mausi'}))
        ..debugRebuild();
      await repository.sendStoryReply(
        repository.chatForRoom(maraWhatsAppRoom)!.id,
        'Lovely',
        story: WeftMessage(
          eventId: r'$story',
          roomId: maraWhatsAppRoom,
          network: ChatNetwork.whatsapp,
          senderId: maraWhatsApp,
          senderName: 'Mausi',
          timestamp: DateTime(2026, 12, 20),
          kind: MessageKind.text,
          isOwn: false,
          body: 'With marasample',
          formattedBody: 'With ${mentionOf(maraMatrix, 'marasample')}',
          mentionNames: const {maraMatrix: 'Mausi'},
        ),
      );
      final content = account.sent.single;
      expect('$content', isNot(contains('Mausi')));
      expect((content[kStoryReplyKey]! as Map)['sender_name'], 'Mara S.');
      expect(
        storyReplyPreview(
          content,
          network: ChatNetwork.whatsapp,
          people: repository.personFor,
        )!.senderName,
        'Mausi',
      );
    },
  );

  test('a chat with one account only is no merged contact: its nickname stays '
      'out of the group', () async {
    account.direct('!jule:example.org', jule, 'Jule (Signal)');
    account.group({jule: 'Jule (Signal)', tilman: 'Tilman (Signal)'});
    repository = await account.repository();
    repository
      ..setNicknames(
        const ChatNicknames(names: {'!jule:example.org': 'Neighbour'}),
      )
      ..debugRebuild();

    final members = await repository.membersOf(groupRoom);
    expect(
      members.map((m) => m.displayName),
      unorderedEquals(['Robin', 'Jule', 'Tilman']),
    );
  });

  group('one person with two accounts in the group', () {
    Future<List<ChatMember>> membersWith(Map<String, String?> accounts) async {
      account
        ..direct(maraMatrixRoom, maraMatrix, null)
        ..direct(maraWhatsAppRoom, maraWhatsApp, 'Mara S. (WA)')
        ..direct(maraSignalRoom, maraSignal, 'M. (Signal)')
        ..direct(
          '!dm-signal-2:example.org',
          maraSecondSignal,
          'Mara 2 (Signal)',
        )
        ..group({...accounts, jule: 'Jule (Signal)'});
      repository = await account.repository();
      for (final id in [maraWhatsApp, maraSignal, maraSecondSignal]) {
        await repository.mergeHandles(maraMatrix, id);
      }
      repository.debugRebuild();
      return repository.membersOf(groupRoom);
    }

    test('stand-in and own Matrix account: one row, one member', () async {
      final members = await membersWith({
        maraSignal: 'M. (Signal)',
        maraMatrix: 'marasample',
      });
      expect(members, hasLength(3));
      expect(ChatMember.countOf(members), 3);
      final mara = members.firstWhere((m) => m.userId == maraSignal);
      expect(mara.otherUserIds, [maraMatrix]);
      expect(mara.memberCount, 1);
      // Whoever has read it with both accounts is one of two readers.
      expect(repository.chatForRoom(groupRoom)!.participantCount, 2);
    });

    test('two Signal accounts: one row, two members', () async {
      final members = await membersWith({
        maraSignal: 'M. (Signal)',
        maraSecondSignal: 'Mara 2 (Signal)',
      });
      expect(members, hasLength(3));
      expect(ChatMember.countOf(members), 4);
      expect(
        members.firstWhere((m) => m.otherUserIds.isNotEmpty).memberCount,
        2,
      );
      expect(repository.chatForRoom(groupRoom)!.participantCount, 3);
    });
  });

  test('names that look alike are never folded into one', () async {
    account
      ..direct('!t1:example.org', tilman, 'Tilman (Signal)')
      ..group({
        tilman: 'Tilman (Signal)',
        tilmanLong: 'Tilman Sample (Signal)',
        unknown: 'Unknown user',
      });
    repository = await account.repository();

    final members = await repository.membersOf(groupRoom);
    expect(
      members.map((m) => m.displayName),
      unorderedEquals(['Robin', 'Tilman', 'Tilman Sample', 'Unknown user']),
    );
    expect(ChatMember.countOf(members), 4);
  });

  test("the user's own accounts stay the user", () async {
    account
      ..direct(maraMatrixRoom, maraMatrix, 'Mara Sample')
      ..group({jule: 'Jule (Signal)'});
    repository = await account.repository();
    expect(repository.personFor(me), isNull);
    expect(
      (await repository.membersOf(
        groupRoom,
      )).firstWhere((m) => m.isSelf).displayName,
      'Robin',
    );
  });

  test('thread replies kept from before the merge are renamed', () async {
    account
      ..direct(maraMatrixRoom, maraMatrix, null)
      ..direct(maraWhatsAppRoom, maraWhatsApp, 'Mara S. (WA)');
    final room = account.group({
      maraMatrix: 'marasample',
      '@jule:example.org': 'Jule',
    }, bridged: false);
    repository = await account.repository();
    await account.say(room, r'$one', maraMatrix, 'Who brings the ladder?');
    room.receiptState = sdk.LatestReceiptState(
      global: sdk.LatestReceiptStateForTimeline(
        ownPrivate: null,
        ownPublic: null,
        latestOwnReceipt: sdk.LatestReceiptStateData(
          r'$one',
          DateTime(2026, 12, 20, 9).millisecondsSinceEpoch,
        ),
        otherUsers: {},
      ),
      byThread: {},
    );
    await account.say(room, r'$t1', maraMatrix, 'Which one?', thread: r'$one');
    repository.debugRebuild();
    String sender() =>
        repository.unreadThreads().single.latestReply!.senderName;
    expect(sender(), 'Marasample');

    await repository.mergeHandles(maraMatrix, maraWhatsApp);
    repository.debugRebuild();
    expect(sender(), 'Mara S.');
  });

  test('a long member list costs little more with merged contacts', () async {
    const size = 2000;
    final names = {
      for (var i = 0; i < size; i++)
        '@signal_p$i:example.org': 'Person $i (Signal)',
    };
    account
      ..direct(maraMatrixRoom, maraMatrix, null)
      ..direct(maraSignalRoom, maraSignal, 'M. (Signal)')
      ..group({...names, maraMatrix: 'marasample'});
    repository = await account.repository();
    Future<int> cost() async {
      await repository.membersOf(groupRoom);
      final watch = Stopwatch()..start();
      for (var i = 0; i < 20; i++) {
        await repository.membersOf(groupRoom);
      }
      return watch.elapsedMicroseconds ~/ 20;
    }

    final before = await cost();
    await repository.mergeHandles(maraMatrix, maraSignal);
    repository.debugRebuild();
    final after = await cost();
    printOnFailure('$size members: $before µs before, $after µs after');
    // Room for a busy machine; a lookup that walks the contacts per member
    // would be a hundred times this.
    expect(after, lessThan(before * 4 + 20000));
  });
}
