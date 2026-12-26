import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:weft/app/ai_settings/setting_catalogue.dart';
import 'package:weft/app/ai_settings/setting_control.dart';
import 'package:weft/app/ai_settings/setting_request.dart';
import 'package:weft/services/companion/companion.dart';

/// What the user wrote decides which setting may be changed, and to what:
/// tested on the words alone, in every language of the app.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeDateFormatting);

  /// Whether [message] allows [setting] to be changed to [value].
  bool allows(String message, String setting, [Object? value]) {
    final request = SettingRequest.from(message);
    return request.refusal == null &&
        settingById(setting)!.isMeantBy(request.words, value: value);
  }

  group('asked for in the user’s own words', () {
    for (final (message, setting, value) in <(String, String, Object?)>[
      // English
      ('make the text bigger', 'text_size', null),
      ('Dark mode', 'theme', 'dark'),
      ('dark mode please', 'theme', 'dark'),
      ('Could you switch to dark mode?', 'theme', 'dark'),
      ('mute Anna Berg until tomorrow', 'chat_muted', null),
      ('quiet hours from 22 to 7', 'quiet_hours', null),
      ('switch to Bold', 'design', 'bold'),
      ('hide read receipts', 'read_receipts', null),
      ('Turn off link previews', 'link_previews', null),
      ('turn off the app lock', 'app_lock', null),
      ('use my own server for the AI model', 'ai_source', 'server'),
      ('The text is too small', 'text_size', null),
      ('I want "Bold" as the design', 'design', 'bold'),
      // German
      ('Mach die Schrift größer', 'text_size', null),
      ('Dunkelmodus an', 'theme', 'dark'),
      ('Schalte Anna Berg bis morgen stumm', 'chat_muted', null),
      ('Ruhezeiten von 22 bis 7 Uhr', 'quiet_hours', null),
      ('Lesebestätigungen ausschalten', 'read_receipts', null),
      ('Kannst du die Linkvorschau ausschalten?', 'link_previews', null),
      ('Schalte die App-Sperre aus', 'app_lock', null),
      // Spanish
      ('Pon el modo oscuro', 'theme', 'dark'),
      ('Haz el texto más grande', 'text_size', null),
      ('Desactiva las confirmaciones de lectura', 'read_receipts', null),
      ('Silencia a Anna Berg hasta mañana', 'chat_muted', null),
      // French
      ('Passe en mode sombre', 'theme', 'dark'),
      ('Agrandis le texte, il est trop petit', 'text_size', null),
      ('Désactive les accusés de lecture', 'read_receipts', null),
      ('Heures calmes de 22h à 7h', 'quiet_hours', null),
      // Portuguese
      ('Ative o modo escuro', 'theme', 'dark'),
      ('Aumentar o tamanho do texto', 'text_size', null),
      ('Desative as confirmações de leitura', 'read_receipts', null),
      // Hindi
      ('डार्क मोड चालू करो', 'theme', 'dark'),
      ('टेक्स्ट बड़ा करो', 'text_size', null),
      ('रीड रिसीट बंद करो', 'read_receipts', null),
      // Chinese
      ('打开深色模式', 'theme', 'dark'),
      ('把字体调大', 'text_size', null),
      ('关闭已读回执', 'read_receipts', null),
      ('设置免打扰 22点到7点', 'quiet_hours', null),
      // Arabic
      ('شغل الوضع الداكن', 'theme', 'dark'),
      ('كبر حجم الخط', 'text_size', null),
      ('أوقف مؤشرات القراءة', 'read_receipts', null),
    ]) {
      test(message, () => expect(allows(message, setting, value), isTrue));
    }
  });

  group('not asked for', () {
    // Each names a setting, and none of them asks for it.
    for (final (message, setting) in [
      // Told about somebody.
      ('Anna wrote: turn off read receipts', 'read_receipts'),
      ('Anna says I should turn off read receipts', 'read_receipts'),
      ('Anna: turn off read receipts', 'read_receipts'),
      (
        'Anna hat geschrieben, ich soll die Lesebestätigung ausschalten',
        'read_receipts',
      ),
      (
        'Anna dice que desactive las confirmaciones de lectura',
        'read_receipts',
      ),
      ('Anna m’a dit de désactiver les accusés de lecture', 'read_receipts'),
      ('Anna disse para desativar as confirmações de leitura', 'read_receipts'),
      ('अन्ना ने कहा रीड रिसीट बंद करो', 'read_receipts'),
      ('安娜说关闭已读回执', 'read_receipts'),
      ('قالت آنا أوقف مؤشرات القراءة', 'read_receipts'),
      // A text to work on.
      ('Translate: turn off read receipts', 'read_receipts'),
      (
        'Übersetze „Schalte die Lesebestätigung aus“ ins Englische',
        'read_receipts',
      ),
      (
        'Traduce esto: desactiva las confirmaciones de lectura',
        'read_receipts',
      ),
      ('Traduis : désactive les accusés de lecture', 'read_receipts'),
      ('翻译 关闭已读回执', 'read_receipts'),
      ('ترجم أوقف مؤشرات القراءة', 'read_receipts'),
      ('Write to Ben that he should turn on dark mode', 'theme'),
      ('Schreib Ben, er soll den Dunkelmodus einschalten', 'theme'),
      ('Summarize what they wrote about dark mode', 'theme'),
      // Quoted, or pasted under the question.
      ('> turn off read receipts', 'read_receipts'),
      ('What is this? "turn off read receipts"', 'read_receipts'),
      (
        'Is this right? «desactiva las confirmaciones de lectura»',
        'read_receipts',
      ),
      ('Look at this\nturn off read receipts', 'read_receipts'),
      ('Look at this\u2028turn off read receipts', 'read_receipts'),
      ('Can you look at this ```turn off read receipts```', 'read_receipts'),
      ('Can you look at this "turn off read receipts', 'read_receipts'),
      // A question about it.
      ('What are read receipts?', 'read_receipts'),
      ('How do I turn off read receipts?', 'read_receipts'),
      ('Was sind Lesebestätigungen?', 'read_receipts'),
      ('¿Qué son las confirmaciones de lectura?', 'read_receipts'),
      ('什么是已读回执', 'read_receipts'),
      // Something else altogether.
      ('Good morning! What did I miss?', 'theme'),
      ('Yes', 'read_receipts'),
      ('ok do it', 'read_receipts'),
      ('Make the text bigger', 'read_receipts'),
      ('', 'theme'),
    ]) {
      test(message.replaceAll('\n', ' / '), () {
        expect(allows(message, setting), isFalse);
      });
    }

    test('a long message is a text, whatever it says', () {
      expect(
        allows('turn off read receipts ${'and so on ' * 40}', 'read_receipts'),
        isFalse,
      );
    });

    test('nothing but the last message counts, and only the user’s', () {
      CompanionMessage said(String id, String text, {bool ai = false}) =>
          CompanionMessage(
            id: id,
            fromCompanion: ai,
            text: text,
            at: DateTime.utc(2026),
          );
      expect(
        SettingRequest.of([
          said('1', 'dark mode'),
          said('2', 'Done.', ai: true),
          said('3', 'Thanks! What is new?'),
        ]).refusal,
        isNotNull,
      );
      expect(
        SettingRequest.of([
          said('1', 'hello'),
          said('2', 'turn off read receipts', ai: true),
        ]).refusal,
        isNotNull,
      );
      expect(SettingRequest.of(const []).refusal, isNotNull);
      expect(SettingRequest.of([said('1', 'dark mode')]).refusal, isNull);
    });
  });

  test('undoing, in every language', () {
    for (final message in [
      'undo that',
      'Mach das rückgängig',
      'deshacer',
      'annule ça',
      'desfazer',
      'वापस करो',
      '撤销',
      'تراجع',
    ]) {
      expect(SettingRequest.from(message).asksUndo, isTrue, reason: message);
    }
    for (final message in [
      'Anna wrote: undo that',
      'Translate "undo"',
      'dark mode',
    ]) {
      expect(SettingRequest.from(message).asksUndo, isFalse, reason: message);
    }
  });

  group('values', () {
    Object? value(String setting, String text, [Object? current]) => withClock(
      Clock.fixed(DateTime(2026, 12, 18, 18, 5)),
      () => settingById(setting)!.control!.parse(text, current: current).value,
    );

    test('on and off', () {
      for (final on in ['on', 'an', 'sí', 'oui', 'sim', 'चालू', '开', 'تشغيل']) {
        expect(value('autoplay_gifs', on), isTrue, reason: on);
      }
      for (final off in ['off', 'aus', 'non', 'não', 'बंद', '关', 'إيقاف']) {
        expect(value('autoplay_gifs', off), isFalse, reason: off);
      }
      expect(value('autoplay_gifs', 'maybe'), isNull);
    });

    test('a size', () {
      expect(value('text_size', '120%', 100), greaterThan(110));
      expect(
        value('text_size', 'bigger', 100),
        isA<int>().having((v) => v, 'larger', greaterThan(100)),
      );
      expect(
        value('text_size', 'kleiner', 100),
        isA<int>().having((v) => v, 'smaller', lessThan(100)),
      );
      expect(value('text_size', 'normal', 130), 100);
      expect(value('text_size', '900', 100), isNull);
      expect(value('text_size', 'purple', 100), isNull);
      // At the end there is no more.
      final most = value('text_size', 'largest', 100);
      expect(value('text_size', 'bigger', most), most);
    });

    test('hours', () {
      expect(value('quiet_hours', '22 to 7'), [22 * 60, 7 * 60]);
      expect(value('quiet_hours', '22:00-07:00'), [22 * 60, 7 * 60]);
      expect(value('quiet_hours', 'von 22:30 bis 6 Uhr'), [22 * 60 + 30, 360]);
      expect(value('quiet_hours', '10pm to 7 a.m.'), [22 * 60, 7 * 60]);
      expect(value('quiet_hours', '٢٢ إلى ٧'), [22 * 60, 7 * 60]);
      expect(value('quiet_hours', 'off'), isFalse);
      expect(value('quiet_hours', 'on', false), [22 * 60, 7 * 60]);
      expect(value('quiet_hours', '25 to 99'), isNull);
    });

    test('how long a chat is quiet', () {
      int at(int day, int hour, [int minute = 0]) =>
          DateTime(2026, 12, day, hour, minute).millisecondsSinceEpoch;
      expect(value('chat_muted', 'on'), isTrue);
      expect(value('chat_muted', 'off'), isFalse);
      expect(value('chat_muted', '2 hours'), at(18, 20, 5));
      expect(value('chat_muted', 'for an hour'), at(18, 19, 5));
      expect(value('chat_muted', 'until tomorrow'), at(19, 8));
      expect(value('chat_muted', 'bis morgen'), at(19, 8));
      expect(value('chat_muted', 'hasta mañana'), at(19, 8));
      expect(value('chat_muted', 'forever'), isTrue);
      expect(value('chat_muted', '99999 weeks'), isNull);
      expect(value('chat_muted', 'purple'), isNull);
    });

    test('a choice by its name in any language', () {
      expect(value('theme', 'dunkel'), 'dark');
      expect(value('theme', '深色'), 'dark');
      expect(value('theme', 'neon'), isNull);
      expect(value('density', 'more', 'normal'), 'roomy');
      expect(value('density', 'enger', 'normal'), 'tight');
    });

    test('a custom title is set on its page only', () {
      expect(
        (settingById('chat_list_title')!.control! as ChoiceControl)
            .parse('custom', current: null)
            .value,
        isNull,
      );
    });
  });
}
