import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/agenda/event_detector.dart';

void main() {
  // A Wednesday, mid-June, mid-morning.
  final now = DateTime(2026, 6, 17, 10, 0);

  AgendaCandidate? detect(String text) => detectAgendaEvent(text, now: now);

  group('what fires', () {
    test('weekday plus time, English', () {
      final hit = detect('dinner on friday at 19:30?');
      expect(hit, isNotNull);
      expect(hit!.start, DateTime(2026, 6, 19, 19, 30));
      expect(hit.hasTime, isTrue);
      expect(hit.keywordMatched, isTrue);
    });

    test('weekday plus "um X Uhr", German', () {
      final hit = detect('Zahnarzt am Dienstag um 14 Uhr');
      // Tuesday from a Wednesday is next week's Tuesday.
      expect(hit, isNotNull);
      expect(hit!.start, DateTime(2026, 6, 23, 14, 0));
      expect(hit.keywordMatched, isTrue);
    });

    test('tomorrow with am/pm time', () {
      final hit = detect('let\'s meet tomorrow at 5 pm');
      expect(hit, isNotNull);
      expect(hit!.start, DateTime(2026, 6, 18, 17, 0));
    });

    test('German numeric date with keyword and no time', () {
      final hit = detect('Abgabe ist am 30.06.');
      expect(hit, isNotNull);
      expect(hit!.start.day, 30);
      expect(hit.start.month, 6);
      expect(hit.hasTime, isFalse);
      expect(hit.keywordMatched, isTrue);
    });

    test('month-name date rolls into next year when already past', () {
      final hit = detect('the deadline is on May 12');
      expect(hit, isNotNull);
      expect(hit!.start, DateTime(2027, 5, 12, 9, 0));
    });

    test('keyword with bare time means today, or tomorrow when past', () {
      final later = detect('meeting at 15:00');
      expect(later!.start, DateTime(2026, 6, 17, 15, 0));

      final earlier = detect('meeting at 8:00');
      expect(earlier!.start, DateTime(2026, 6, 18, 8, 0));
    });

    // The way people write a time to each other: no "Uhr", no "pm", no
    // colon. Never read before, so the chip never came for most of what the
    // owner's chats actually say.
    test('a bare hour beside a day', () {
      expect(detect('tomorrow at 3')!.start, DateTime(2026, 6, 18, 15));
      expect(detect('friday at 7?')!.start, DateTime(2026, 6, 19, 19));
      expect(detect('Morgen um 10')!.start, DateTime(2026, 6, 18, 10));
      expect(detect('Morgen um 10.')!.start, DateTime(2026, 6, 18, 10));
      expect(detect('nächsten Montag um 9')!.start, DateTime(2026, 6, 22, 9));
      expect(detect('Freitag gegen 15')!.start, DateTime(2026, 6, 19, 15));
      expect(detect('rdv vendredi à 8')!.start, DateTime(2026, 6, 19, 8));
      expect(detect('see you saturday at 2 o\'clock')!.start.hour, 14);
      expect(detect('tomorrow at 3')!.hasTime, isTrue);
    });

    test('a part of the day decides a bare hour', () {
      expect(detect('friday evening at 8')!.start.hour, 20);
      expect(detect('Freitagabend um 8')!.start.hour, 20);
      expect(detect('tomorrow morning at 7')!.start.hour, 7);
      expect(detect('Donnerstagmorgen um 6')!.start.hour, 6);
      expect(detect('übermorgen um 3')!.start.hour, 15);
    });

    test('a bare hour cuts out of the title', () {
      expect(detect('Kino morgen um 8')!.title, 'Kino');
    });

    test('a day alone goes on, for the model to judge', () {
      final hit = detect('see you tomorrow');
      expect(hit, isNotNull);
      expect(hit!.hasTime, isFalse);
      expect(hit.keywordMatched, isFalse);
    });

    test('same weekday names next week, not today', () {
      final hit = detect('besuch am mittwoch um 12:00');
      expect(hit!.start, DateTime(2026, 6, 24, 12, 0));
    });
  });

  group('what stays quiet', () {
    test('plain conversation', () {
      expect(detect('sounds good, thanks!'), isNull);
    });

    test('a number that is not a date', () {
      expect(detect('the bill was 42.50 in the end'), isNull);
    });

    test('a time with no intent and no date', () {
      expect(detect('it was 15:00 degrees somehow'), isNull);
    });

    test('a bare hour with no day', () {
      expect(detect('we lost at 3 in the end'), isNull);
      expect(detect('kommst du um 10?'), isNull);
    });

    test('a number before a unit is not an hour', () {
      for (final text in [
        'tomorrow at 5 people max',
        'morgen um 10 Minuten verschieben',
        'demain à 3 euros',
        'tomorrow at 3%',
        'morgen um 10,50',
      ]) {
        expect(detect(text)?.hasTime, isNot(isTrue), reason: text);
      }
    });

    test('a date with year, no time, no keyword is only a candidate', () {
      // The service layer refers this shape to the local model; the rules
      // alone still produce the candidate so it can be referred at all.
      final hit = detect('wir waren am 12.05.2027 dort');
      expect(hit, isNotNull);
      expect(hit!.keywordMatched, isFalse);
      expect(hit.hasTime, isFalse);
    });
  });

  group('titles', () {
    test('the date and time are cut out of the title', () {
      expect(detect('Zahnarzt am Dienstag um 14:30')!.title, 'Zahnarzt');
      expect(detect('dinner on friday at 19:30?')!.title, 'Dinner');
      expect(detect('let\'s meet tomorrow at 5 pm')!.title, 'Let\'s meet');
      expect(detect('Abgabe ist am 30.06.')!.title, 'Abgabe');
      expect(detect('the deadline is on May 12')!.title, 'The deadline');
      expect(
        detect('Kino mit Anna übermorgen um 20 Uhr, okay?')!.title,
        'Kino mit Anna, okay',
      );
    });

    test('words on both sides of the date are kept', () {
      expect(
        detect('Meeting on Monday at 10:00 with the design team')!.title,
        'Meeting with the design team',
      );
    });

    test('a message that is all date keeps its own words', () {
      expect(agendaTitleFor('Morgen um 9?'), 'Morgen um 9?');
    });
  });

  group('the day it resolves to', () {
    // Tue 24 Nov 2026, 08:17 in Berlin — the reported message.
    final tuesday = DateTime(2026, 11, 24, 8, 17);

    test('"Guten Morgen" is a greeting, not tomorrow', () {
      final hit = detectAgendaEvent(
        'Guten Morgen! Der Termin am Donnerstag ist bestätigt. '
        'Danke fürs Türe öffnen. Lg Christina',
        now: tuesday,
      );
      expect(hit, isNotNull);
      expect(hit!.start, DateTime(2026, 11, 26, 9, 0));
      expect(hit.hasTime, isFalse);
      expect(hit.title, isNot(contains('Donnerstag')));
    });

    test('the noun "Morgen" names no day', () {
      for (final text in [
        'Guten Morgen, Termin am Freitag',
        'Termin am Freitag, schönen Morgen noch',
        'am Morgen ist der Termin am Freitag',
        'jeden Morgen Termin, auch am Freitag',
      ]) {
        expect(
          detectAgendaEvent(text, now: tuesday)!.start,
          DateTime(2026, 11, 27, 9, 0),
          reason: text,
        );
      }
      expect(
        detectAgendaEvent('heute Morgen um 10 Uhr Termin', now: tuesday)!.start,
        DateTime(2026, 11, 24, 10, 0),
      );
    });

    test('morgen as tomorrow still counts', () {
      for (final text in [
        'Termin morgen um 9',
        'Morgen um 14:00 beim Arzt',
        'Guten Morgen! Treffen wir uns morgen um 15 Uhr?',
        'morgen früh Termin',
      ]) {
        expect(
          detectAgendaEvent(text, now: tuesday)!.start.day,
          25,
          reason: text,
        );
      }
    });

    test('relative words, German and English', () {
      final cases = {
        'Termin heute': DateTime(2026, 11, 24),
        'meeting today': DateTime(2026, 11, 24),
        'Termin morgen': DateTime(2026, 11, 25),
        'meeting tomorrow': DateTime(2026, 11, 25),
        'Termin übermorgen': DateTime(2026, 11, 26),
        'meeting the day after tomorrow': DateTime(2026, 11, 26),
        'Termin am Donnerstag': DateTime(2026, 11, 26),
        'Termin nächsten Donnerstag': DateTime(2026, 11, 26),
        'Termin diesen Freitag': DateTime(2026, 11, 27),
        'meeting next thursday': DateTime(2026, 11, 26),
        'meeting this friday': DateTime(2026, 11, 27),
        'Termin Donnerstagabend': DateTime(2026, 11, 26),
        'Termin in zwei Wochen': DateTime(2026, 12, 8),
        'Termin in 3 Tagen': DateTime(2026, 11, 27),
        'meeting in two weeks': DateTime(2026, 12, 8),
        'meeting in a week': DateTime(2026, 12, 1),
        'Termin am 3.12.': DateTime(2026, 12, 3),
        'Termin am 3. Dezember': DateTime(2026, 12, 3),
        'meeting on December 3rd': DateTime(2026, 12, 3),
        'meeting on 3 December': DateTime(2026, 12, 3),
        'Termin am 24.11.': DateTime(2026, 11, 24),
      };
      cases.forEach((text, day) {
        final hit = detectAgendaEvent(text, now: tuesday);
        expect(hit, isNotNull, reason: text);
        final start = hit!.start;
        expect(DateTime(start.year, start.month, start.day), day, reason: text);
      });
    });

    test('every weekday from every weekday', () {
      // 23–29 Nov 2026 is Monday to Sunday.
      for (var from = 0; from < 7; from++) {
        final sent = DateTime(2026, 11, 23 + from, 12);
        for (var to = 0; to < 7; to++) {
          // The same weekday is next week's; "this"/"diesen" makes it today.
          final ahead = to == from ? 7 : (to - from) % 7;
          final expected = DateTime(2026, 11, 23 + from + ahead, 9);
          for (final names in [_en, _de]) {
            final hit = detectAgendaEvent('Termin am ${names[to]}', now: sent);
            expect(
              hit!.start,
              expected,
              reason: '${names[to]} said on ${names[from]}',
            );
          }
          expect(
            detectAgendaEvent('meeting this ${_en[to]}', now: sent)!.start,
            DateTime(2026, 11, 23 + from + (to - from) % 7, 9),
            reason: 'this ${_en[to]} said on ${_en[from]}',
          );
        }
      }
    });

    test('days are counted on the calendar across DST changes', () {
      // EU summer time ends Sun 25 Oct 2026 and starts Sun 28 Mar 2027.
      final fallBack = DateTime(2026, 10, 24, 23, 30);
      expect(
        detectAgendaEvent('Termin morgen', now: fallBack)!.start,
        DateTime(2026, 10, 25, 9),
      );
      expect(
        detectAgendaEvent('Termin übermorgen', now: fallBack)!.start,
        DateTime(2026, 10, 26, 9),
      );
      expect(
        detectAgendaEvent('Termin am Montag', now: fallBack)!.start,
        DateTime(2026, 10, 26, 9),
      );
      final springForward = DateTime(2027, 3, 27, 23, 30);
      expect(
        detectAgendaEvent('Termin am Montag', now: springForward)!.start,
        DateTime(2027, 3, 29, 9),
      );
      expect(
        detectAgendaEvent('Termin in einer Woche', now: springForward)!.start,
        DateTime(2027, 4, 3, 9),
      );
      // A bare time already past rolls to the next calendar day, not 24h on.
      expect(
        detectAgendaEvent(
          'meeting at 8:00',
          now: DateTime(2026, 10, 25, 10),
        )!.start,
        DateTime(2026, 10, 26, 8),
      );
    });

    test('just before and after midnight', () {
      final lateMonday = DateTime(2026, 11, 23, 23, 59);
      final earlyTuesday = DateTime(2026, 11, 24, 0, 1);
      expect(
        detectAgendaEvent('Termin morgen', now: lateMonday)!.start,
        DateTime(2026, 11, 24, 9),
      );
      expect(
        detectAgendaEvent('Termin morgen', now: earlyTuesday)!.start,
        DateTime(2026, 11, 25, 9),
      );
      expect(
        detectAgendaEvent('Termin am Dienstag', now: lateMonday)!.start,
        DateTime(2026, 11, 24, 9),
      );
      expect(
        detectAgendaEvent('Termin am Dienstag', now: earlyTuesday)!.start,
        DateTime(2026, 12, 1, 9),
      );
      // Month and year ends.
      expect(
        detectAgendaEvent(
          'Termin morgen',
          now: DateTime(2026, 12, 31, 22),
        )!.start,
        DateTime(2027, 1, 1, 9),
      );
    });

    test('a UTC send time is read on the local calendar', () {
      final sent = DateTime.utc(2026, 11, 24, 7, 17);
      final local = sent.toLocal();
      final hit = detectAgendaEvent('Termin morgen', now: sent);
      expect(hit!.start, DateTime(local.year, local.month, local.day + 1, 9));
    });
  });

  group('every shipped language', () {
    // Tue 24 Nov 2026, mid-morning.
    final tuesday = DateTime(2026, 11, 24, 10);
    AgendaCandidate? at(String text) => detectAgendaEvent(text, now: tuesday);

    test('relative days, weekdays and times', () {
      final cases = <String, DateTime>{
        // ES
        'cena mañana a las 9 de la noche': DateTime(2026, 11, 25, 21),
        'reunión el viernes a las 10:30': DateTime(2026, 11, 27, 10, 30),
        'cita pasado mañana a las 17h': DateTime(2026, 11, 26, 17),
        'quedamos hoy a las 8 de la tarde': DateTime(2026, 11, 24, 20),
        'cita en dos semanas a las 9:00': DateTime(2026, 12, 8, 9),
        'cumpleaños el 15 de diciembre a las 18:00': DateTime(2026, 12, 15, 18),
        // FR
        'dîner demain à 20h': DateTime(2026, 11, 25, 20),
        'rendez-vous jeudi à 14h30': DateTime(2026, 11, 26, 14, 30),
        'réunion après-demain à 9h': DateTime(2026, 11, 26, 9),
        'rdv ce soir à 19h': DateTime(2026, 11, 24, 19),
        'entretien le 3 décembre à 11h': DateTime(2026, 12, 3, 11),
        'rdv dans 3 jours à 10h': DateTime(2026, 11, 27, 10),
        // PT
        'jantar amanhã às 20h': DateTime(2026, 11, 25, 20),
        'reunião na sexta às 15:00': DateTime(2026, 11, 27, 15),
        'consulta quinta-feira às 7 da noite': DateTime(2026, 11, 26, 19),
        'festa depois de amanhã às 21h': DateTime(2026, 11, 26, 21),
        'prazo em 2 semanas': DateTime(2026, 12, 8, 9),
        'aniversário dia 12 de dezembro': DateTime(2026, 12, 12, 9),
        // HI
        'कल शाम 7 बजे मीटिंग': DateTime(2026, 11, 25, 19),
        'शुक्रवार को डिनर 8:30 पर': DateTime(2026, 11, 27, 8, 30),
        'परसों सुबह 10 बजे डॉक्टर': DateTime(2026, 11, 26, 10),
        'आज रात साढ़े 9 बजे पार्टी': DateTime(2026, 11, 24, 21, 30),
        'दो हफ्ते में मीटिंग': DateTime(2026, 12, 8, 9),
        'मीटिंग १५ दिसंबर को': DateTime(2026, 12, 15, 9),
        // AR
        'اجتماع غداً الساعة 10': DateTime(2026, 11, 25, 10),
        'عشاء يوم الجمعة الساعة 8 مساءً': DateTime(2026, 11, 27, 20),
        'موعد بعد غد الساعة ٣:٣٠': DateTime(2026, 11, 26, 3, 30),
        'حفلة اليوم الساعة 9 مساء': DateTime(2026, 11, 24, 21),
        'موعد بعد أسبوعين': DateTime(2026, 12, 8, 9),
        'موعد الطبيب 5 ديسمبر': DateTime(2026, 12, 5, 9),
        // ZH
        '明天下午3点开会': DateTime(2026, 11, 25, 15),
        '周五晚上七点半吃晚饭': DateTime(2026, 11, 27, 19, 30),
        '下周三上午10点面试': DateTime(2026, 12, 2, 10),
        '后天9:00见面': DateTime(2026, 11, 26, 9),
        '12月5日聚会': DateTime(2026, 12, 5, 9),
        '三天后开会': DateTime(2026, 11, 27, 9),
        '今晚8点电影': DateTime(2026, 11, 24, 20),
      };
      cases.forEach((text, expected) {
        final hit = at(text);
        expect(hit, isNotNull, reason: text);
        expect(hit!.start, expected, reason: text);
      });
    });

    test('every weekday name, every language', () {
      // Said on Tuesday 24 Nov: Monday is the 30th, Sunday the 29th.
      const names = {
        'es': [
          'lunes',
          'martes',
          'miércoles',
          'jueves',
          'viernes',
          'sábado',
          'domingo',
        ],
        'fr': [
          'lundi',
          'mardi',
          'mercredi',
          'jeudi',
          'vendredi',
          'samedi',
          'dimanche',
        ],
        'pt': [
          'segunda-feira',
          'terça-feira',
          'quarta-feira',
          'quinta-feira',
          'sexta-feira',
          'sábado',
          'domingo',
        ],
        'hi': [
          'सोमवार',
          'मंगलवार',
          'बुधवार',
          'गुरुवार',
          'शुक्रवार',
          'शनिवार',
          'रविवार',
        ],
        'ar': [
          'الاثنين',
          'الثلاثاء',
          'الأربعاء',
          'الخميس',
          'الجمعة',
          'السبت',
          'الأحد',
        ],
        'zh': ['周一', '星期二', '礼拜三', '周四', '星期五', '周六', '星期天'],
      };
      names.forEach((lang, days) {
        for (var day = 0; day < 7; day++) {
          final ahead = day == 1 ? 7 : (day + 1 - 2) % 7;
          final hit = at('${days[day]} 18:00');
          expect(hit, isNotNull, reason: '$lang ${days[day]}');
          expect(
            hit!.start,
            DateTime(2026, 11, 24 + ahead, 18),
            reason: '$lang ${days[day]}',
          );
        }
      });
    });

    test('numbers in other scripts and numeric dates', () {
      expect(at('موعد ٢٥/١٢ الساعة ١٠')!.start, DateTime(2026, 12, 25, 10));
      expect(at('मीटिंग २५/१२ को १०:००')!.start, DateTime(2026, 12, 25, 10));
      expect(at('reunión el 25/12/2026')!.start, DateTime(2026, 12, 25, 9));
      expect(at('meeting on 2026-12-25')!.start, DateTime(2026, 12, 25, 9));
      expect(at('réunion le 25-12-2026')!.start, DateTime(2026, 12, 25, 9));
      expect(at('２０２６年12月25日 18:00')!.start, DateTime(2026, 12, 25, 18));
    });

    test('words that only look like dates stay quiet', () {
      for (final text in [
        // Morning, not tomorrow.
        'buenos días, qué tal la mañana',
        // Second time, not Monday.
        'é a segunda vez que digo isso',
        // Half a cup.
        'add 1/2 cup of sugar',
        // A little, not one o'clock.
        '快一点好吗',
        // Lunch, not tomorrow.
        'الغداء كان لذيذ',
      ]) {
        expect(at(text), isNull, reason: text);
      }
      // "por la mañana" is a part of the day, and Friday stays the day.
      expect(
        at('cita el viernes por la mañana')!.start,
        DateTime(2026, 11, 27, 9),
      );
    });

    test('titles drop the "when" in every language', () {
      expect(at('cena mañana a las 9 de la noche')!.title, 'Cena');
      expect(at('dîner demain à 20h')!.title, 'Dîner');
      expect(at('jantar amanhã às 20h')!.title, 'Jantar');
      expect(at('कल शाम 7 बजे मीटिंग')!.title, 'मीटिंग');
      expect(at('اجتماع غداً الساعة 10')!.title, 'اجتماع');
      expect(at('明天下午3点开会')!.title, '开会');
      expect(at('周五晚上七点半吃晚饭')!.title, '吃晚饭');
    });
  });
}

const _en = [
  'monday',
  'tuesday',
  'wednesday',
  'thursday',
  'friday',
  'saturday',
  'sunday',
];
const _de = [
  'Montag',
  'Dienstag',
  'Mittwoch',
  'Donnerstag',
  'Freitag',
  'Samstag',
  'Sonntag',
];
