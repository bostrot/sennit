import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/fixtures.dart';

/// Which chats a reply reminder is for at all: a person who asked something,
/// and nobody else. The cases are the six reminders that fired at once on the
/// owner's phone, none of which needed an answer.
void main() {
  final settings = ReplyReminderSettings(enabled: true);

  Chat chat({
    String title = 'Grace',
    String senderId = '@whatsapp_grace:example.org',
    String? senderName,
    String body = 'are you coming tonight?',
    ChatNetwork network = ChatNetwork.whatsapp,
    MessageKind kind = MessageKind.text,
    String? transcript,
    bool isOwn = false,
    bool muted = false,
    bool archived = false,
    int unread = 0,
    Duration? openFor = const Duration(hours: 1),
  }) => Chat(
    id: '!$title:example.org',
    title: title,
    sources: [ChatSource(roomId: '!$title:example.org', network: network)],
    unreadCount: unread,
    openSince: openFor == null ? null : now.subtract(openFor),
    lastMessage: msg(
      roomId: '!$title:example.org',
      network: network,
      senderId: senderId,
      senderName: senderName ?? title,
      body: body,
      kind: kind,
      transcript: transcript,
      isOwn: isOwn,
      timestamp: now.subtract(const Duration(hours: 1)),
    ),
    muted: muted,
    archived: archived,
  );

  ReplyReminderSkip? skip(Chat c, {bool Function(Chat)? needsAnswer}) =>
      replyReminderSkipFor(
        c,
        settings: settings,
        now: now,
        needsAnswer: needsAnswer,
      );

  group('never for a sender nobody answers', () {
    test('a bridge bot, by its id or by its name', () {
      expect(
        skip(
          chat(
            title: 'Telegram bridge bot',
            senderId: '@telegrambot:example.org',
            body: 'Nutzer bittet um Hilfe. Kannst du helfen?',
          ),
        ),
        ReplyReminderSkip.automated,
      );
      expect(
        skip(
          chat(
            title: 'LinkedIn bridge bot',
            senderId: '@linkedinbot:example.org',
            body: 'Please log in again?',
          ),
        ),
        ReplyReminderSkip.automated,
      );
      // A bot's ghost with a person-like id is still named as one.
      expect(
        skip(chat(title: 'Weather Bot', senderId: '@telegram_42:example.org')),
        ReplyReminderSkip.automated,
      );
    });

    test('a no-reply or notification sender', () {
      for (final title in ['noreply', 'No-Reply DHL', 'Bank Notifications']) {
        expect(skip(chat(title: title)), ReplyReminderSkip.automated);
      }
    });

    test('an SMS short code and a named SMS sender', () {
      expect(
        skip(chat(title: '82000', senderId: '82000', network: ChatNetwork.sms)),
        ReplyReminderSkip.automated,
      );
      expect(
        skip(
          chat(
            title: 'Amazon',
            senderId: 'Amazon',
            network: ChatNetwork.sms,
            body: 'Wo sollen wir dein Paket abgeben?',
          ),
        ),
        ReplyReminderSkip.automated,
      );
      // A person on SMS, saved under their name, is still a person.
      expect(
        skip(
          chat(
            title: 'Grace',
            senderId: '+4915112345678',
            network: ChatNetwork.sms,
          ),
        ),
        isNull,
      );
    });

    test('a bot stays skipped even when the model says it needs an answer', () {
      expect(
        skip(
          chat(
            title: 'Telegram bridge bot',
            senderId: '@telegrambot:example.org',
          ),
          needsAnswer: (_) => true,
        ),
        ReplyReminderSkip.automated,
      );
    });
  });

  group('only when the message expects an answer', () {
    test('an appointment notice from a business asks nothing', () {
      expect(
        skip(
          chat(
            title: 'Doctolib',
            body:
                'Erinnerung: Ihr Termin bei Dr. Weber ist morgen um 9:30 Uhr.',
          ),
        ),
        ReplyReminderSkip.noAnswerExpected,
      );
      expect(
        skip(
          chat(
            title: '+4921420650',
            senderId: '@whatsapp_4921420650:example.org',
            body: 'Ihre Bestellung 4711 wurde versandt.',
          ),
        ),
        ReplyReminderSkip.noAnswerExpected,
      );
    });

    test('a code or a do-not-reply notice asks nothing, even with a "?"', () {
      expect(
        skip(chat(title: 'JSM', body: 'Your code is 482913. Not you?')),
        ReplyReminderSkip.noAnswerExpected,
      );
      expect(
        skip(
          chat(
            title: 'Shop',
            body: 'Fragen? Bitte antworten Sie nicht auf diese Nachricht.',
          ),
        ),
        ReplyReminderSkip.noAnswerExpected,
      );
    });

    test('a question or a request from a person does', () {
      for (final body in [
        'are you coming tonight?',
        'Kommst du heute Abend',
        'Sag Bescheid, wenn du da bist',
        'please call me when you can',
        '¿Vienes esta noche?',
        '你今晚来吗',
        'هل ستأتي الليلة؟',
      ]) {
        expect(skip(chat(body: body)), isNull, reason: body);
      }
    });

    test('a statement, a photo or a sticker does not', () {
      expect(
        skip(chat(body: 'see you at six')),
        ReplyReminderSkip.noAnswerExpected,
      );
      for (final kind in [MessageKind.image, MessageKind.sticker]) {
        expect(
          skip(chat(kind: kind, body: 'IMG_2041.jpg')),
          ReplyReminderSkip.noAnswerExpected,
        );
      }
    });

    test('a voice note asks unless what was said says otherwise', () {
      expect(skip(chat(kind: MessageKind.voice, body: '')), isNull);
      expect(
        skip(
          chat(
            kind: MessageKind.voice,
            body: '',
            transcript: 'just wanted to say I got home fine',
          ),
        ),
        ReplyReminderSkip.noAnswerExpected,
      );
    });

    test("the model's verdict decides where there is one", () {
      final statement = chat(body: 'I will be at the station at six');
      expect(skip(statement, needsAnswer: (_) => true), isNull);
      expect(
        skip(chat(), needsAnswer: (_) => false),
        ReplyReminderSkip.noAnswerExpected,
      );
    });
  });

  group('the rest still holds', () {
    test('answered, muted and archived chats are skipped', () {
      expect(skip(chat(isOwn: true)), ReplyReminderSkip.answered);
      expect(skip(chat(muted: true)), ReplyReminderSkip.muted);
      expect(skip(chat(archived: true)), ReplyReminderSkip.archived);
    });
  });

  group('batchReplyReminders', () {
    PlannedReplyReminder at(String chat, int minutes, {bool daily = true}) =>
        PlannedReplyReminder(
          chatId: chat,
          title: chat,
          at: now.add(Duration(minutes: minutes)),
          repeatsDaily: daily,
        );

    test('six chats due at once are one notification', () {
      final batches = batchReplyReminders([
        for (final c in ['a', 'b', 'c', 'd', 'e', 'f']) at(c, 180),
      ]);
      expect(batches, hasLength(1));
      expect(batches.single.isSummary, isTrue);
      expect(batches.single.reminders, hasLength(6));
      expect(batches.single.at, now.add(const Duration(minutes: 180)));
      expect(batches.single.repeatsDaily, isTrue);
    });

    test('reminders within the window fire together, at the latest', () {
      final batches = batchReplyReminders([
        at('a', 10),
        at('b', 40),
        at('c', 200),
      ]);
      expect(batches.map((b) => b.reminders.map((r) => r.chatId).toList()), [
        ['a', 'b'],
        ['c'],
      ]);
      expect(batches.first.at, now.add(const Duration(minutes: 40)));
      expect(batches.last.isSummary, isFalse);
    });

    test('no two notifications come closer than the window', () {
      final batches = batchReplyReminders([
        at('a', 0),
        at('b', 61),
        at('c', 62),
      ]);
      for (var i = 1; i < batches.length; i++) {
        expect(
          batches[i].at.difference(batches[i - 1].at),
          greaterThanOrEqualTo(kReplyReminderBatchWindow),
        );
      }
      // And every reminder is still in one of them.
      expect(batches.expand((b) => b.reminders).map((r) => r.chatId).toSet(), {
        'a',
        'b',
        'c',
      });
    });
  });

  group('a greeting given back', () {
    test('needs no answer, in every language of the app', () {
      for (final text in [
        'Yes, a happy new year to you too! :)',
        'You too 😊',
        'Thank you, same to you and your family!',
        'Likewise!',
        'Ja, dir auch ein frohes neues Jahr! :)',
        'Danke, gleichfalls 🎄',
        'Euch auch einen guten Rutsch',
        '谢谢，也祝你新年快乐！',
        '同乐同乐',
        '你也是',
        'धन्यवाद, आपको भी नए साल की शुभकामनाएँ!',
        'आपको भी 🙏',
        '¡Igualmente, feliz año nuevo!',
        'Gracias, para ti también',
        'شكرًا، ولك أيضًا!',
        'وأنت كذلك',
        'You too',
        '你也是！',
        'Merci, bonne année à toi aussi !',
        'À vous également, joyeuses fêtes',
        'Obrigada, para você também! Feliz ano novo',
        // The short forms around New Year.
        'Dir auch frohes Neues!',
        'Frohes neues euch auch!',
        'Euch auch ein frohes Neues 🎉',
        'Danke, euch auch alles Gute fürs neue Jahr',
        'Dir auch einen guten Rutsch und alles Gute',
        'Dir auch einen guten Rutsch ins neue Jahr!',
        'Danke dir, das wünsche ich dir auch',
        'Wünsche dir auch ein gesundes neues Jahr',
        'Danke, dir ebenso ein frohes Neues',
        'Happy New Year to you and your family too!',
        'Thank you! Same to you and yours',
        'Aw thanks, you too xx',
        'Ditto',
        'Right back at you',
        'Toi aussi !',
        'Vous aussi, bonne année',
        'Merci, toi aussi !',
        'Merci, à vous pareillement',
        '¡Igual para ti!',
        '¡Tú también, feliz año!',
        'Lo mismo para ti y tu familia',
        'Igualmente para ti y tu familia',
        'Você também!',
        'Igualmente para você',
        '新年好，你也是',
        '谢谢，也祝你过年好！',
        'आप को भी नया साल मुबारक',
        'सेम टू यू',
        'وأنت بألف خير',
        'ولك بالمثل',
      ]) {
        expect(returnsGreeting(text), isTrue, reason: text);
        expect(isUnanswered(chat(body: text)), isFalse, reason: text);
      }
    });

    test('anything beside it does', () {
      for (final text in [
        'Happy new year!',
        'Frohes neues Jahr!',
        '新年快乐！',
        'नया साल मुबारक हो!',
        '¡Feliz año nuevo!',
        'كل عام وأنت بخير',
        'Bonne année !',
        'Feliz ano novo!',
        // On its own it often stands below what it thanks for.
        'Thanks!',
        'Danke schon mal',
        'You too?',
        'And you?',
        'وأنت؟',
        '你呢',
        'Happy new year to you too, call me tomorrow',
        'Dir auch! Hast du die Schlüssel',
        'Ich auch',
        'Me too',
        'También voy yo',
        '也好',
        '👍',
        '',
        // English
        'Ditto, and you',
        'Happy new year to you and your family',
        'Good too, and you',
        'Very good, thanks! And you too ❓',
        'You too ❓',
        'You too⁉️',
        'You too⁇',
        'You too...\n\n?',
        'You too! 2000',
        'You too! 50 €',
        'You too! 20:30',
        'A happy new year 2027 to you too',
        'You too, Friday',
        'You too, Nora!',
        'You too! See you on 5 January',
        'You too! When are you coming',
        'You too! Can we talk',
        'You too 📞',
        'Same to you! Please call me',
        'You too! https://example.org',
        'Same week, you too',
        'Have you the same week',
        'Same day',
        'We have the same holiday, you too',
        // German
        'Frohes Neues!',
        'Dir auch frohes Neues! Und wann kommst du',
        'Dir auch was Neues',
        'Ja danke auch, und dir',
        'Danke auch, und dir',
        'Und dir auch alles gute? ',
        'Ja, auch. Und euch',
        'Danke, dir auch! 2000 €',
        'Dir auch! Bis Freitag',
        'Dir auch! Kannst du mich anrufen',
        'Danke, you too! Kommst du',
        'Dir auch!\nWochenende',
        'Tag! Euch auch',
        'Danke, dir auch Nora',
        // Spanish
        'Igualmente, y tú',
        'Gracias, igualmente. ¿Y tú',
        'Igualmente! Tienes hora',
        '¡Tú también! Me llamas',
        'Igual llego tarde',
        'Lo mismo',
        // French
        'Toi aussi tu viens',
        'Merci, très bien aussi, et toi',
        'Bien aussi et vous',
        'Vous aussi! On se voit quand',
        // Portuguese
        'Você também vem',
        'Obrigada, muito bom também, e você',
        'Igualmente, e vocês',
        // Arabic
        'شكرا، وانت بخير',
        'وانت بخير؟',
        'وأنت كذلك؛ متى نلتقي',
        // Hindi
        'आप भी जी',
        'आपको भी, और आप',
        'आपको भी! कब आओगे',
        // Chinese
        '你们也好',
        '你也是，周五见',
        '你也是！几点',
        '你也是 你来吗',
        '也祝你新年快乐。你愿意',
      ]) {
        expect(returnsGreeting(text), isFalse, reason: text);
        if (text.isNotEmpty) {
          expect(isUnanswered(chat(body: text)), isTrue, reason: text);
        }
      }
    });
  });

  test('a greeting back hides nothing that came before it', () {
    for (final unread in [0, 1, 2]) {
      bool waits(Duration? openFor) => isUnanswered(
        chat(body: 'You too!', unread: unread, openFor: openFor),
      );
      // Something was said before it, after the user's last answer.
      expect(waits(const Duration(hours: 2)), isTrue, reason: '$unread');
      // Nobody knows.
      expect(waits(null), isTrue, reason: '$unread');
      // It is all there is.
      expect(waits(const Duration(hours: 1)), unread > 1, reason: '$unread');
    }
  });

  test('only the sentences that ask', () {
    expect(
      askingSentences('Happy new year! Are you coming on Friday? See you.'),
      ['Are you coming on Friday?'],
    );
    expect(askingSentences('新年快乐！你周五来吗？'), ['你周五来吗？']);
    expect(askingSentences('Happy new year to you too!'), isEmpty);
  });
}
