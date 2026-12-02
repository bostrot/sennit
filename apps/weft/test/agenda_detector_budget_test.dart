import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/agenda/event_detector.dart';

/// What the detector may cost per message.
///
/// `AgendaChip` runs [detectAgendaEvent] on every text bubble as it is first
/// built, on the UI thread, in the middle of a scroll. When the detector learnt
/// eight languages it also started compiling its patterns per message — more
/// of them than the VM keeps compiled — and a bubble cost about 10ms on a Mac
/// and several frames on a phone. Chat scrolling stuttered with nothing in a
/// profile but `RegExp`.
///
/// The budget is far above what the detector costs now (well under 0.1ms a
/// message in a release build, a few tenths in a debug test run) and far below
/// what that regression cost, so a slow CI runner does not trip it and the
/// next pattern built per call does.
void main() {
  // What a chat mostly is: no date at all. One line in ten names one.
  const chatter = [
    'ok',
    'haha yes',
    'Thanks!! 🙏',
    'Did you see the game last night? That was wild',
    'I will send you the photos later',
    'Can you pick up some milk on the way home please',
    'lol that is so true, I said the same thing to my brother',
    'No worries, take your time 😊',
    'I am on the train, 10 minutes',
    'Hast du die Unterlagen schon bekommen? Ich habe sie gestern verschickt.',
    'Klingt gut, bis dann',
    'Vale, nos vemos luego',
    "D'accord, merci beaucoup !",
    'Beleza, obrigado!',
    'ठीक है, धन्यवाद',
    'شكرا جزيلا يا صديقي',
    '好的，谢谢你',
  ];
  const appointments = [
    "Let's meet tomorrow at 7 for dinner",
    'Zahnarzt am Dienstag um 14:30',
    'The deadline is May 12',
    'cena el viernes a las 9',
    'rendez-vous jeudi à 19h',
    'हम शुक्रवार को शाम 7 बजे मिलेंगे',
    'موعدنا يوم الخميس الساعة 7 مساءً',
    '明天下午3点开会',
  ];
  final messages = [
    for (var i = 0; i < 900; i++)
      i % 10 == 0
          ? appointments[i ~/ 10 % appointments.length]
          : '${chatter[i % chatter.length]} ${i ~/ chatter.length}',
  ];
  final now = DateTime(2026, 12, 1, 12);

  test('detecting a chat full of messages fits the frame budget', () {
    // Warm-up: the first call compiles every pattern once.
    for (final m in messages.take(50)) {
      detectAgendaEvent(m, now: now);
    }

    final clock = Stopwatch()..start();
    var found = 0;
    for (final m in messages) {
      if (detectAgendaEvent(m, now: now) != null) found++;
    }
    clock.stop();

    final perMessage = clock.elapsedMicroseconds / messages.length;
    expect(found, 90, reason: 'every appointment found, nothing else');
    expect(
      perMessage,
      lessThan(1000),
      reason:
          '${perMessage.toStringAsFixed(0)}µs a message; each one is detected '
          'on the UI thread as its bubble scrolls into view',
    );
  });
}
