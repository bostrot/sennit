import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:weft/app/ai_settings/setting_catalogue.dart';
import 'package:weft/app/ai_settings/setting_control.dart';
import 'package:weft/app/ai_settings/setting_request.dart';
import 'package:weft/app/ai_settings/setting_text.dart';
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

  group('what the user does not want', () {
    for (final message in [
      "Don't turn on dark mode",
      'Don’t turn on dark mode',
      'Do not change the theme',
      'Never turn off read receipts',
      'Please do not mute Ben',
      'Mach bloß nicht den Dunkelmodus an',
      'Lesebestätigung auf keinen Fall ausschalten',
      'Keinen Dunkelmodus bitte',
      'No actives el modo oscuro',
      'No quiero el modo oscuro',
      'Nunca silencies a Ben',
      "N'active pas le mode sombre",
      'Ne change jamais le thème',
      'Não ative o modo escuro',
      'Nunca silencie Ben',
      'डार्क मोड चालू मत करो',
      'डार्क मोड नहीं चाहिए',
      '不要打开深色模式',
      '别打开深色模式',
      'لا تشغل الوضع الداكن',
      'لن أريد الوضع الداكن',
      // Doing without it.
      'Stop using dark mode',
      'Please avoid dark mode',
      'Everything without dark mode please',
      'Leave dark mode out',
      'Bitte ohne Dunkelmodus',
      'Dunkelmodus bitte weglassen',
      'Lass den Dunkelmodus bitte weg',
      'Hör auf, den Dunkelmodus zu nutzen',
      'Ponlo sin modo oscuro',
      'Deja de usar el modo oscuro',
      'Evita el modo oscuro',
      'Mets tout sans mode sombre',
      "Arrête d'utiliser le mode sombre",
      'Évite le mode sombre',
      'Deixe sem modo escuro',
      'Pare de usar o modo escuro',
      'बिना डार्क मोड के दिखाओ',
      'डार्क मोड का इस्तेमाल बंद करो',
      '避免使用深色模式',
      '停止使用深色模式',
      'بدون الوضع الداكن من فضلك',
      'توقف عن استخدام الوضع الداكن',
    ]) {
      test(message, () {
        expect(SettingRequest.from(message).refusal, isNotNull);
      });
    }

    test('is no reading of a name or a value', () {
      // "No" is "in the" in Portuguese, and quiet hours are "do not disturb".
      for (final (message, setting) in [
        ('Turn on do not disturb', 'quiet_hours'),
        ('Nicht stören 22 bis 7 Uhr', 'quiet_hours'),
        ('Activa no molestar de 22 a 7', 'quiet_hours'),
        ('Ative não perturbe das 22 às 7', 'quiet_hours'),
        ('设置免打扰 22点到7点', 'quiet_hours'),
        ('Ative o modo escuro no aplicativo', 'theme'),
        // "Without sound" is what a setting does, and "Sem" is a name.
        ('Ben without sound please', 'chat_without_sound'),
        ('Stell Ben auf ohne Ton', 'chat_without_sound'),
        ('Pon a Ben sin sonido', 'chat_without_sound'),
        ('Mets Ben sans son', 'chat_without_sound'),
        ('Deixe Ben sem som', 'chat_without_sound'),
        ('Ben को बिना आवाज़ करो', 'chat_without_sound'),
        ('把 Ben 设为无声', 'chat_without_sound'),
        ('اجعل Ben بدون صوت', 'chat_without_sound'),
        ('Mute Sem for two hours', 'chat_muted'),
        ('Mute Ben without end', 'chat_muted'),
        ('Stop muting Ben', 'chat_muted'),
      ]) {
        expect(allows(message, setting), isTrue, reason: message);
      }
    });

    test('no setting is called by a "not" that is refused', () {
      // "Ignore" and "only" are fine, "not" is refused.
      expect([
        for (final spec in settingCatalogue)
          if (spec.changeable)
            for (final l10n in settingLanguages)
              if (saysNot(spec.name(l10n))) '${spec.id}: ${spec.name(l10n)}',
      ], isEmpty);
    });
  });

  test('what an undo is of', () {
    for (final plain in [
      'undo that',
      'Undo the last change please',
      'Mach das rückgängig',
      'deshaz eso',
      'annule ça',
      'desfaça isso',
      '撤销刚才的更改',
      'تراجع عن التغيير'.replaceAll(' عن', ''),
    ]) {
      expect(SettingRequest.from(plain).undoOf, isEmpty, reason: plain);
    }
    for (final other in [
      'Annule mon rendez-vous de demain',
      '撤回那条消息',
      'Undo the reminder for Ben',
      'Mach den Termin rückgängig',
    ]) {
      expect(SettingRequest.from(other).undoOf, isNotEmpty, reason: other);
    }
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
      for (final odd in ['-500', '1e309', '1.000.000', '100 or 200', '-300%']) {
        expect(value('text_size', odd, 100), isNull, reason: odd);
      }
      expect(value('text_size', '+20', 100), 120);
      expect(value('text_size', '1,2', 100), 120);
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
      expect(value('quiet_hours', '22h30 à 7h'), [22 * 60 + 30, 7 * 60]);
      for (final odd in ['25 to 99', '22 to 7 or 8', '2200-0700', '7 to 7']) {
        expect(value('quiet_hours', odd), isNull, reason: odd);
      }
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
      for (final odd in ['-5 days', '1e9 minutes', '213503982334601 days']) {
        expect(value('chat_muted', odd), isNull, reason: odd);
      }
      expect(value('chat_muted', '1.5 hours'), at(18, 19, 35));
      expect(value('chat_muted', '2026-12-30'), at(30, 8));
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
