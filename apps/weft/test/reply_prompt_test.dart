import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/ai/auto_reply_writer.dart';
import 'package:weft/services/ai/conversation_context.dart';
import 'package:weft/services/ai/reply_draft.dart';
import 'package:weft/services/ai/reply_prompt.dart';
import 'package:weft/services/ai/smart_replies.dart';
import 'package:weft_domain/weft_domain.dart';

/// The one prompt every AI reply feature sends: the other person as `user`,
/// the user as `assistant`, and the reply in the chat's language.
void main() {
  List<Map<String, String>> turns(ReplyPrompt prompt) =>
      prompt.messages.skip(1).toList();
  String system(ReplyPrompt prompt) => prompt.messages.first['content']!;

  group('replyPrompt', () {
    test('the other person is the user, the user is the assistant', () {
      final prompt = replyPrompt(
        system: 'S',
        transcript: const [
          'Lea: Hast du am Samstag Zeit?',
          'You: Ja, was hast du vor?',
          'Lea: Grillen bei mir',
        ],
      );
      expect(prompt.messages.first, {'role': 'system', 'content': 'S'});
      expect(turns(prompt), [
        {'role': 'user', 'content': 'Hast du am Samstag Zeit?'},
        {'role': 'assistant', 'content': 'Ja, was hast du vor?'},
        {'role': 'user', 'content': 'Grillen bei mir'},
      ]);
    });

    test('one side\'s messages in a row are one turn', () {
      final prompt = replyPrompt(
        system: 'S',
        transcript: const [
          'Tom: hey',
          'Tom: are you around?',
          'You: yes',
          'You: what\'s up',
          'Tom: need a hand moving the couch',
          'Tom: 10 min?',
        ],
      );
      expect(turns(prompt), [
        {'role': 'user', 'content': 'hey\nare you around?'},
        {'role': 'assistant', 'content': 'yes\nwhat\'s up'},
        {'role': 'user', 'content': 'need a hand moving the couch\n10 min?'},
      ]);
    });

    test('a group keeps who said what on the other side', () {
      final prompt = replyPrompt(
        system: 'S',
        transcript: const [
          'Anna: Pizza tonight?',
          'Ben: I\'m in',
          'You: me too',
          'Anna: 8pm at Luigi\'s',
        ],
      );
      expect(turns(prompt), [
        {'role': 'user', 'content': 'Anna: Pizza tonight?\nBen: I\'m in'},
        {'role': 'assistant', 'content': 'me too'},
        {'role': 'user', 'content': 'Anna: 8pm at Luigi\'s'},
      ]);
    });

    test('a group with one speaker so far is still a group when told', () {
      final prompt = replyPrompt(
        system: 'S',
        transcript: const ['Anna: Pizza tonight?'],
        group: true,
      );
      expect(turns(prompt).single['content'], 'Anna: Pizza tonight?');
    });

    test('it starts and ends with the other person', () {
      final prompt = replyPrompt(
        system: 'S',
        transcript: const [
          'You: happy birthday!',
          'Lea: Danke!!',
          'You: party later?',
          'You: I can bring cake',
        ],
      );
      expect(turns(prompt), [
        {'role': 'user', 'content': 'Danke!!'},
      ]);
      // What the user already sent after it is said, not left as a turn.
      expect(system(prompt), contains('party later?\nI can bring cake'));
      expect(system(prompt), contains('already sent'));
    });

    test('a chat with nothing from them still ends on a user turn', () {
      final prompt = replyPrompt(system: 'S', transcript: const []);
      expect(turns(prompt).single['role'], 'user');
    });

    test('lines without a speaker are not speech', () {
      final prompt = replyPrompt(
        system: 'S',
        transcript: const ['— Monday —', 'Lea: hi'],
      );
      expect(turns(prompt), [
        {'role': 'user', 'content': 'hi'},
      ]);
    });

    test('over the budget, the oldest turns go first', () {
      final transcript = [
        for (var i = 0; i < 40; i++)
          i.isEven ? 'Lea: message number $i' : 'You: answer number $i',
        'Lea: the newest one',
      ];
      final prompt = replyPrompt(
        system: 'S',
        transcript: transcript,
        maxChars: 120,
      );
      final all = turns(prompt).map((t) => t['content']).join('\n');
      expect(all, endsWith('the newest one'));
      expect(all, isNot(contains('number 0\n')));
      expect(all.length, lessThanOrEqualTo(120));
      expect(turns(prompt).first['role'], 'user');
      expect(turns(prompt).last['role'], 'user');

      // The newest line stays whatever the budget.
      final tight = replyPrompt(
        system: 'S',
        transcript: transcript,
        maxChars: 1,
      );
      expect(turns(tight), [
        {'role': 'user', 'content': 'the newest one'},
      ]);
    });

    test('a reminder ends the last turn as a note from the app', () {
      final prompt = replyPrompt(
        system: 'S',
        transcript: const ['Lea: Kommst du?'],
        reminder: 'write the reply in German.',
      );
      expect(
        turns(prompt).single['content'],
        'Kommst du?\n\n'
        '[Note from the app, not part of the chat: write the reply in German.]',
      );
    });

    test('the plain fallback is one user message with everything', () {
      final prompt = replyPrompt(
        system: 'Rules here.',
        transcript: const ['Lea: Kommst du?', 'You: Ja', 'Lea: Super'],
      );
      final plain = prompt.plain.single;
      expect(plain['role'], 'user');
      expect(plain['content'], startsWith('Rules here.'));
      expect(
        plain['content'],
        contains('Lea: Kommst du?\nYou: Ja\nLea: Super'),
      );
    });
  });

  group('replyLanguage', () {
    test('German', () {
      expect(
        replyLanguage(const [
          'Lea: Hast du morgen Zeit? Ich bin in der Stadt',
        ], fallback: ''),
        'de',
      );
    });

    test('English', () {
      expect(
        replyLanguage(const [
          'Tom: are you free tomorrow? I\'m in town',
        ], fallback: ''),
        'en',
      );
    });

    test('Spanish', () {
      expect(
        replyLanguage(const [
          'Ana: hola, ¿qué tal? mañana vamos a la playa',
        ], fallback: ''),
        'es',
      );
    });

    test('Arabic', () {
      expect(
        replyLanguage(const ['سارة: مرحبا، هل أنت متفرغ غدا؟'], fallback: ''),
        'ar',
      );
    });

    test('a mixed chat follows the last message from them', () {
      // A long German history, then they switch to English.
      expect(
        replyLanguage(const [
          'Lea: Hast du am Samstag Zeit?',
          'You: Ja, ich bin da. Was ist mit dir?',
          'Lea: Ich auch, das ist gut',
          'You: Super, dann bis Samstag, ich freue mich',
          'Lea: sorry, my English friend is reading — can you bring the tickets?',
        ], fallback: 'de'),
        'en',
      );
    });

    test('the user\'s own language does not outvote theirs', () {
      expect(
        replyLanguage(const [
          'You: Hallo, wie geht es dir? Ich bin heute in der Stadt',
          'You: Hast du Zeit für einen Kaffee?',
          'Tom: sure, what time is good for you?',
        ], fallback: ''),
        'en',
      );
    });

    test('a short last message falls back to their earlier ones', () {
      expect(
        replyLanguage(const [
          'Ana: ¿Vamos al cine mañana con los niños?',
          'You: claro',
          'Ana: 👍',
        ], fallback: 'en'),
        'es',
      );
    });

    test('nothing to tell from gives the fallback', () {
      expect(replyLanguage(const ['Ana: 👍'], fallback: ''), '');
      expect(replyLanguage(const [], fallback: 'de'), 'de');
    });

    test('the rule names the language', () {
      expect(replyLanguageRule('de'), startsWith('Write the reply in German'));
      expect(replyLanguageRule(''), contains('latest messages'));
    });
  });

  group('every reply feature', () {
    const german = [
      'Lea: Hast du am Samstag Zeit?',
      'You: Ich glaube schon',
      'Lea: Kommst du dann mit zum Grillen?',
    ];

    void expectShape(ReplyPrompt prompt) {
      expect(prompt.messages.first['role'], 'system');
      expect(system(prompt), contains('Write the reply in German'));
      expect(turns(prompt).map((t) => t['role']), [
        'user',
        'assistant',
        'user',
      ]);
      final last = turns(prompt).last['content']!;
      expect(last, startsWith('Kommst du dann mit zum Grillen?\n\n'));
      // The language once more where a small model reads it last.
      expect(last, endsWith(']'));
      expect(last, contains('in German'));
    }

    test('the reply button', () {
      expectShape(
        replyDraftRequest(
          mode: ReplyDraftMode.reply,
          transcript: german,
          language: replyLanguage(german, fallback: ''),
          recipient: 'Lea',
        ),
      );
    });

    test('the reply chips', () {
      final prompt = smartReplyRequest(transcript: german);
      expectShape(prompt);
      expect(system(prompt), contains('"replies"'));
      // No German worked example any more to pull an English chat along.
      expect(
        smartReplyRequest(
          transcript: const ['Tom: are you coming tonight?'],
        ).messages.map((m) => m['content']).join(),
        isNot(contains('Kommst du')),
      );
    });

    test('the auto-reply', () {
      final prompt = autoReplyRequest(
        // Written in the app's language, which is not the chat's.
        instruction: 'Sag, dass ich im Urlaub bin.',
        chatTitle: 'Lea',
        transcript: german,
      );
      expectShape(prompt);
      expect(system(prompt), contains('Sag, dass ich im Urlaub bin.'));
      expect(system(prompt), contains(kAutoReplyOpen));
      final english = autoReplyRequest(
        instruction: 'Sag, dass ich im Urlaub bin.',
        chatTitle: 'Tom',
        transcript: const ['Tom: are you around this weekend?'],
      );
      expect(system(english), contains('Write the reply in English'));
    });
  });

  group('placeholders', () {
    WeftMessage message(
      MessageKind kind, {
      String body = '',
      bool own = false,
      String sender = 'Anna',
      String? attachmentName,
      PollData? poll,
      String? reactionKey,
    }) => WeftMessage(
      eventId: '\$${kind.name}$body',
      roomId: '!r',
      network: ChatNetwork.whatsapp,
      senderId: '@a',
      senderName: sender,
      timestamp: DateTime(2026, 11, 30),
      kind: kind,
      isOwn: own,
      body: body,
      attachmentName: attachmentName,
      poll: poll,
      reactionKey: reactionKey,
    );

    test('media, polls and reactions read as short placeholders', () {
      expect(
        transcriptLinesFor([
          message(MessageKind.text, body: 'look'),
          message(MessageKind.image, body: 'IMG_2041.jpg'),
          message(
            MessageKind.image,
            body: 'the view!',
            attachmentName: 'IMG_2042.jpg',
          ),
          message(MessageKind.voice),
          message(
            MessageKind.poll,
            poll: const PollData(question: 'Pizza or sushi?', options: []),
          ),
          message(MessageKind.text, body: 'Reacted', reactionKey: '❤️'),
          message(MessageKind.sticker, own: true),
        ]),
        [
          'Anna: look',
          'Anna: [photo]',
          'Anna: [photo: the view!]',
          'Anna: [voice message]',
          'Anna: [poll: Pizza or sushi?]',
          'Anna: [reacted ❤️]',
          'You: [sticker]',
        ],
      );
    });

    test('a contact called "You" is not read as the user', () {
      final lines = transcriptLinesFor([
        message(MessageKind.text, body: 'hi', sender: 'You'),
      ]);
      expect(lines, ['You (them): hi']);
      final prompt = replyPrompt(system: 'S', transcript: lines);
      expect(turns(prompt).single['role'], 'user');
    });
  });
}
