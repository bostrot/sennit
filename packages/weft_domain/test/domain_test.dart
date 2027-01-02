import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  WeftMessage msg({
    ChatNetwork network = ChatNetwork.whatsapp,
    bool isOwn = false,
    String body = 'x',
    String? transcript,
    MessageKind kind = MessageKind.text,
  }) {
    return WeftMessage(
      eventId: r'$e',
      roomId: '!r',
      network: network,
      senderId: '@p:hs',
      senderName: 'P',
      timestamp: DateTime.utc(2026, 8, 16),
      kind: kind,
      isOwn: isOwn,
      body: body,
      transcript: transcript,
    );
  }

  Chat chat({
    List<ChatNetwork> networks = const [ChatNetwork.whatsapp],
    WeftMessage? last,
    ChatNetwork? preferred,
  }) {
    return Chat(
      id: 'c',
      title: 'C',
      sources: [
        for (final n in networks) ChatSource(roomId: '!${n.id}', network: n),
      ],
      lastMessage: last,
      preferredSendNetwork: preferred,
    );
  }

  group('Chat.sendNetwork', () {
    test('an explicit user choice always wins', () {
      final c = chat(
        networks: [ChatNetwork.whatsapp, ChatNetwork.signal],
        last: msg(network: ChatNetwork.whatsapp),
        preferred: ChatNetwork.signal,
      );
      expect(c.sendNetwork, ChatNetwork.signal);
      expect(c.hasExplicitSendNetwork, isTrue);
    });

    test('defaults to the network of the last inbound message', () {
      final c = chat(
        networks: [ChatNetwork.whatsapp, ChatNetwork.signal],
        last: msg(network: ChatNetwork.signal),
      );
      expect(
        c.sendNetwork,
        ChatNetwork.signal,
        reason: 'replying where they actually wrote is the sane default',
      );
      expect(c.hasExplicitSendNetwork, isFalse);
    });

    test('an own outgoing message does not flip the default', () {
      // Sending on Signal must not re-anchor the default away from where the
      // peer last wrote — the inference is about *their* choice, not ours.
      final c = chat(
        networks: [ChatNetwork.whatsapp, ChatNetwork.signal],
        last: msg(network: ChatNetwork.signal, isOwn: true),
      );
      expect(
        c.sendNetwork,
        ChatNetwork.whatsapp,
        reason: 'falls back to the first source, not the own-message leg',
      );
    });

    test('a preference for a network the chat no longer spans is ignored', () {
      final c = chat(
        networks: [ChatNetwork.whatsapp],
        preferred: ChatNetwork.telegram,
      );
      expect(c.sendNetwork, ChatNetwork.whatsapp);
      expect(
        c.hasExplicitSendNetwork,
        isFalse,
        reason: 'a stale pin must not render as active',
      );
    });

    test('networks lists in stable enum order regardless of source order', () {
      final c = chat(networks: [ChatNetwork.telegram, ChatNetwork.whatsapp]);
      expect(c.networks, [ChatNetwork.whatsapp, ChatNetwork.telegram]);
    });
  });

  group('Chat.sameContentAs', () {
    Chat base() => Chat(
      id: 'c',
      title: 'Anna',
      sources: const [
        ChatSource(roomId: '!wa', network: ChatNetwork.whatsapp, unread: 1),
      ],
      avatarUrl: 'https://hs/a',
      lastMessage: msg(body: 'hello'),
      unreadCount: 1,
      participantCount: 1,
    );

    test('two snapshots of an untouched conversation are the same', () {
      expect(base().sameContentAs(base()), isTrue);
      // And `==` still means "the same conversation", whatever changed.
      expect(base() == base().copyWith(title: 'Anna M.'), isTrue);
    });

    test('every field a row draws or acts on is covered', () {
      final a = base();
      final changed = <String, Chat>{
        'title': a.copyWith(title: 'Anna M.'),
        'unread': a.copyWith(unreadCount: 2),
        'avatar': a.copyWith(avatarUrl: 'https://hs/b'),
        'pinned': a.copyWith(pinned: true),
        'archived': a.copyWith(archived: true),
        'muted': a.copyWith(muted: true),
        'request': a.copyWith(request: ChatRequestState.pending),
        'participants': a.copyWith(participantCount: 2),
        'unread mention': a.copyWith(unreadMention: true),
        'open since': a.copyWith(openSince: DateTime.utc(2026)),
        'can mention everyone': a.copyWith(canMentionEveryone: true),
        'send network': a.copyWith(preferredSendNetwork: ChatNetwork.whatsapp),
        'preview': a.copyWith(lastMessage: msg(body: 'hello again')),
        'leg unread': a.copyWith(
          sources: const [
            ChatSource(roomId: '!wa', network: ChatNetwork.whatsapp, unread: 2),
          ],
        ),
        'leg muted': a.copyWith(
          sources: const [
            ChatSource(
              roomId: '!wa',
              network: ChatNetwork.whatsapp,
              unread: 1,
              muted: true,
            ),
          ],
        ),
        'a second leg': a.copyWith(
          sources: const [
            ChatSource(roomId: '!wa', network: ChatNetwork.whatsapp, unread: 1),
            ChatSource(roomId: '!sg', network: ChatNetwork.signal),
          ],
        ),
      };
      for (final entry in changed.entries) {
        expect(
          a.sameContentAs(entry.value),
          isFalse,
          reason: '${entry.key} changed and went unnoticed',
        );
      }
    });

    test('a list is the same only with the same rows in the same order', () {
      final a = base();
      final b = Chat(id: 'd', title: 'Ben', sources: const []);
      expect(Chat.sameContentList([a, b], [base(), b]), isTrue);
      expect(Chat.sameContentList([a, b], [b, a]), isFalse);
      expect(Chat.sameContentList([a, b], [a]), isFalse);
      expect(
        Chat.sameContentList([a, b], [a.copyWith(unreadCount: 3), b]),
        isFalse,
      );
    });
  });

  group('ChatNetwork.fromBridgeProtocol', () {
    test('normalises the spellings bridges actually emit', () {
      for (final raw in [
        'whatsapp',
        'WhatsApp',
        'mautrix-whatsapp',
        'sh.puppet.whatsapp',
        'whatsapp_go',
      ]) {
        expect(
          ChatNetwork.fromBridgeProtocol(raw),
          ChatNetwork.whatsapp,
          reason: raw,
        );
      }
    });

    test('Kleinanzeigen by its network id and repository', () {
      for (final raw in [
        'kleinanzeigen',
        'mautrix-kleinanzeigen',
        'github.com/bostrot/mautrix-kleinanzeigen',
        'ebay-kleinanzeigen',
      ]) {
        expect(
          ChatNetwork.fromBridgeProtocol(raw),
          ChatNetwork.kleinanzeigen,
          reason: raw,
        );
      }
      expect(textLimitFor(ChatNetwork.kleinanzeigen), 4000);
    });

    test('LINE by its network id and repository', () {
      for (final raw in [
        'line',
        'LINE',
        'github.com/highesttt/matrix-line-messenger',
      ]) {
        expect(
          ChatNetwork.fromBridgeProtocol(raw),
          ChatNetwork.line,
          reason: raw,
        );
      }
    });

    test('SimpleX by its network id and bridge repository', () {
      for (final raw in [
        'simplex',
        'mautrix-simplex',
        'github.com/bostrot/sennit/bridges/simplex',
        'simplex-chat',
        'SimpleX',
      ]) {
        expect(
          ChatNetwork.fromBridgeProtocol(raw),
          ChatNetwork.simplex,
          reason: raw,
        );
      }
      expect(ChatNetwork.simplex.isExperimental, isTrue);
      expect(ChatNetwork.simplex.allowsAutoMerge, isFalse);
      expect(ChatNetwork.simplex.supportsEdits, isTrue);
      expect(ChatNetwork.whatsapp.isExperimental, isFalse);
      expect(textLimitFor(ChatNetwork.simplex), 3800);
    });

    test('Steam by its network id and bridge repository', () {
      for (final raw in [
        'steam',
        'Steam',
        'matrix-steam-bridge',
        'github.com/jasonlaguidice/matrix-steam-bridge',
        'go.shadowdrake.org/steam',
      ]) {
        expect(
          ChatNetwork.fromBridgeProtocol(raw),
          ChatNetwork.steam,
          reason: raw,
        );
      }
      expect(ChatNetwork.steam.allowsAutoMerge, isFalse);
      expect(ChatNetwork.steam.supportsEdits, isFalse);
      expect(ChatNetwork.steam.isExperimental, isFalse);
      expect(textLimitFor(ChatNetwork.steam), 4096);
      // 17 digits that are no phone number.
      expect(phoneFromRemoteId(ChatNetwork.steam, '76561190000000001'), isNull);
    });

    test('unknown protocols still surface rather than throwing', () {
      expect(
        ChatNetwork.fromBridgeProtocol('fancynewapp'),
        ChatNetwork.unknown,
      );
      expect(ChatNetwork.fromBridgeProtocol(null), ChatNetwork.unknown);
    });
  });

  group('a bridge Weft has no network for', () {
    test('is one bridge however its protocol is spelled', () {
      for (final raw in [
        'fancynewapp',
        'mautrix-fancynewapp',
        'github.com/example/mautrix-fancynewapp',
        'Fancy_New-App',
      ]) {
        expect(
          BridgeIdentity.fromProtocol(raw)?.id,
          'fancynewapp',
          reason: raw,
        );
      }
      expect(BridgeIdentity.fromProtocol(''), isNull);
    });

    test('keeps a name from outside to one short line of plain text', () {
      String name(String raw) =>
          BridgeIdentity.fromProtocol('meshcore', displayName: raw)!.name;

      expect(name(' Mesh\u202ECore\u2067 \n\tradio\u0007 '), 'MeshCore radio');
      expect(name('\u200E\u202B'), 'Meshcore');
      final long = name('a' * 80);
      expect(long.runes, hasLength(BridgeIdentity.maxNameLength));
      expect(long, endsWith('…'));
      // The joiners some scripts and emoji are written with stay.
      expect(name('a\u200Db\u200Cc'), 'a\u200Db\u200Cc');
    });

    test('goes by its own name, or its protocol when it gives none', () {
      expect(
        BridgeIdentity.fromProtocol(
          'fancynewapp',
          displayName: 'Fancy New App',
        )!.name,
        'Fancy New App',
      );
      expect(BridgeIdentity.fromProtocol('fancynewapp')!.name, 'Fancynewapp');
    });

    test('gets a rail entry of its own, apart from the known networks', () {
      const fancy = BridgeIdentity(id: 'fancynewapp', name: 'Fancy');
      const chat = Chat(
        id: 'merged',
        title: 'Anna',
        sources: [
          ChatSource(roomId: '!wa', network: ChatNetwork.whatsapp),
          ChatSource(
            roomId: '!fancy',
            network: ChatNetwork.unknown,
            bridge: fancy,
          ),
        ],
      );

      expect(chat.inboxNetworks, [
        const InboxNetwork(ChatNetwork.whatsapp),
        const InboxNetwork.bridge(fancy),
      ]);
      expect(
        const InboxNetwork.bridge(fancy),
        const InboxNetwork.bridge(
          BridgeIdentity(id: 'fancynewapp', name: 'Renamed'),
        ),
        reason: 'a selection survives the bridge renaming itself',
      );
      expect(const InboxNetwork.bridge(fancy).label, 'Fancy');
    });
  });

  group('WeftMessage.searchableText', () {
    test('joins body and transcript so both are findable', () {
      expect(
        msg(body: 'note', transcript: 'spoken words').searchableText,
        'note\nspoken words',
      );
      expect(
        msg(body: '', transcript: 'only spoken').searchableText,
        'only spoken',
      );
      expect(msg(body: 'only typed').searchableText, 'only typed');
    });

    test('canTranscribe covers voice and audio, never redacted', () {
      expect(msg(kind: MessageKind.voice).canTranscribe, isTrue);
      expect(msg(kind: MessageKind.audio).canTranscribe, isTrue);
      expect(msg(kind: MessageKind.text).canTranscribe, isFalse);
      expect(
        msg(kind: MessageKind.voice).copyWith(redacted: true).canTranscribe,
        isFalse,
      );
    });
  });

  group('WeftMessage media dimensions', () {
    WeftMessage sized(int? width, int? height) => WeftMessage(
      eventId: r'$e',
      roomId: '!r',
      network: ChatNetwork.matrix,
      senderId: '@p:hs',
      senderName: 'P',
      timestamp: DateTime.utc(2026, 8, 16),
      kind: MessageKind.image,
      isOwn: false,
      mediaWidth: width,
      mediaHeight: height,
    );

    test('an aspect ratio is only offered when both edges are known', () {
      expect(sized(1600, 900).mediaAspectRatio, closeTo(16 / 9, 1e-9));
      expect(sized(1600, null).mediaAspectRatio, isNull);
      expect(sized(null, null).mediaAspectRatio, isNull);
      // A sender that fills in `w`/`h` whether or not it knows them must not
      // become a division by zero in the middle of a layout pass.
      expect(sized(0, 0).mediaAspectRatio, isNull);
    });

    test('copyWith carries the dimensions through', () {
      // They describe the attachment, not the message's mutable state, so an
      // edit or a redaction must not silently reshape the bubble.
      final edited = sized(1400, 900).copyWith(body: 'caption');
      expect(edited.mediaWidth, 1400);
      expect(edited.mediaHeight, 900);
    });
  });

  group('WeftMessage relations', () {
    final reacted = ReactionTally(
      key: '👍',
      senderIds: const ['@anna:hs'],
      firstReactedAt: DateTime.utc(2026, 8, 16, 10),
    );

    test('copyWith carries the relation fields it is not given', () {
      // The failure this guards is silent: `copyWith` re-lists every field by
      // hand, so a field left out of the constructor call disappears on the
      // first copy — and the copies are ordinary, a finished transcription
      // being one of them.
      final message = msg().copyWith(
        reactions: [reacted],
        editHistory: [
          EditRecord(
            eventId: r'$e',
            body: 'x',
            timestamp: DateTime.utc(2026, 8, 16),
          ),
        ],
        replyPreview: const ReplyPreview.stub(r'$question'),
        formattedBody: '<b>x</b>',
      );

      final copied = message.copyWith(transcript: 'spoken');
      expect(copied.reactions, [reacted]);
      expect(copied.editHistory, hasLength(1));
      expect(copied.replyPreview?.eventId, r'$question');
      expect(copied.formattedBody, '<b>x</b>');
    });

    test('copyWith can clear a formatted body, and does not by accident', () {
      final rich = msg().copyWith(formattedBody: '<b>x</b>');

      // An edit that drops formatting has to clear the old HTML, or the bubble
      // renders the previous version's markup around the new words.
      expect(
        rich.copyWith(body: 'plain', formattedBody: null).formattedBody,
        isNull,
      );
      // Not passing it at all leaves it alone, which is the common case.
      expect(rich.copyWith(body: 'plain').formattedBody, '<b>x</b>');
    });

    test('a message that gained a reaction is not the message without it', () {
      // Identity is still (eventId, roomId) — but a list diff or a `select`
      // that saw these two as equal would leave the reaction in the model and
      // off the screen, which looks like nothing is wrong at all.
      final before = msg();
      expect(before.copyWith(reactions: [reacted]) == before, isFalse);
      expect(before.copyWith(body: 'edited') == before, isFalse);
      expect(before.copyWith(transcript: 'spoken') == before, isFalse);
      expect(before.copyWith(body: 'x') == before, isTrue);
    });

    test('two different events never compare equal on content alone', () {
      final a = msg(body: 'same');
      final b = WeftMessage(
        eventId: r'$other',
        roomId: '!r',
        network: ChatNetwork.whatsapp,
        senderId: '@p:hs',
        senderName: 'P',
        timestamp: DateTime.utc(2026, 8, 16),
        kind: MessageKind.text,
        isOwn: false,
        body: 'same',
      );
      expect(a == b, isFalse);
    });
  });

  group('UnifiedContact', () {
    test('handleFor and roomIds resolve per network', () {
      const contact = UnifiedContact(
        id: 'c1',
        displayName: 'Anna',
        handles: [
          NetworkHandle(
            id: 'a',
            network: ChatNetwork.whatsapp,
            remoteId: '1',
            matrixUserId: '@w:hs',
            roomId: '!wa',
          ),
          NetworkHandle(
            id: 'b',
            network: ChatNetwork.signal,
            remoteId: '1',
            matrixUserId: '@s:hs',
            roomId: '!sg',
          ),
        ],
      );

      expect(contact.isMerged, isTrue);
      expect(contact.handleFor(ChatNetwork.signal)?.id, 'b');
      expect(contact.handleFor(ChatNetwork.telegram), isNull);
      expect(contact.roomIds, ['!wa', '!sg']);
    });
  });
}
