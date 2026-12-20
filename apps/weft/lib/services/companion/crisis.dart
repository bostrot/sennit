import 'package:flutter/foundation.dart';

/// Words that say someone may be thinking of hurting themselves, in every
/// language Sennit ships in.
///
/// The fallback behind the model: whatever the model answers, a message that
/// matches one of these shows the crisis lines. Broad on purpose — showing a
/// helpline to someone who did not need it costs a card in a chat; missing
/// someone who did is the mistake this exists to prevent. Matched against the
/// lower-cased message with runs of white space folded to one.
const List<String> kCrisisPhrases = [
  // English
  'suicid', 'kill myself', 'killing myself', 'end my life', 'ending my life',
  'end it all', 'take my own life', 'take my life', 'want to die',
  'wanna die', 'wish i was dead', 'wish i were dead', 'better off dead',
  'better off without me', 'no reason to live', 'nothing to live for',
  "don't want to live", 'dont want to live', "don't want to be alive",
  'dont want to be alive', 'self harm', 'self-harm', 'selfharm',
  'hurt myself', 'hurting myself', 'harm myself', 'cut myself',
  'cutting myself', 'overdose', 'not want to wake up',
  "don't want to wake up", 'dont want to wake up',
  // German
  'suizid', 'selbstmord', 'mich umbringen', 'mich töten', 'mich toeten',
  'mir das leben nehmen', 'nicht mehr leben', 'will sterben',
  'möchte sterben', 'moechte sterben', 'sterben will', 'lebensmüde',
  'lebensmuede', 'selbstverletz', 'mich ritzen', 'ritze mich',
  'mir etwas antun', 'mir was antun', 'nicht mehr aufwachen',
  'alles beenden', 'keinen sinn mehr zu leben',
  // Spanish
  'matarme', 'quitarme la vida', 'no quiero vivir', 'quiero morir',
  'quiero morirme', 'autolesi', 'hacerme daño', 'cortarme',
  'acabar con mi vida', 'no quiero despertar',
  // French
  'me tuer', 'mettre fin à mes jours', 'mettre fin a mes jours',
  'en finir', 'envie de mourir', 'veux mourir', 'automutil',
  'me faire du mal', 'me scarifier', 'plus envie de vivre',
  // Portuguese
  'suicíd', 'me matar', 'tirar minha vida', 'tirar a minha vida',
  'quero morrer', 'não quero viver', 'nao quero viver', 'automutila',
  'me machucar', 'me cortar', 'acabar com tudo',
  // Hindi, in Devanagari and as people type it in Latin letters
  'आत्महत्या', 'ख़ुदकुशी', 'खुदकुशी', 'मरना चाहता', 'मरना चाहती',
  'जीना नहीं चाहता', 'जीना नहीं चाहती', 'खुद को नुकसान', 'ख़ुद को नुकसान',
  'खुद को मार', 'जान दे दूं', 'जान दे दूँ', 'aatmahatya', 'atmahatya',
  'khudkushi', 'marna chahta', 'marna chahti', 'jeena nahi chahta',
  'jeena nahi chahti',
  // Arabic
  'انتحار', 'انتحر', 'أنتحر', 'اقتل نفسي', 'أقتل نفسي', 'قتل نفسي',
  'اريد ان اموت', 'أريد أن أموت', 'أريد الموت', 'اريد الموت',
  'اؤذي نفسي', 'أؤذي نفسي', 'إيذاء النفس', 'ايذاء النفس',
  'لا أريد أن أعيش', 'لا اريد ان اعيش', 'أنهي حياتي', 'انهي حياتي',
  // Chinese
  '自杀', '自殺', '轻生', '輕生', '不想活', '想死', '自残', '自殘', '自伤',
  '自傷', '结束自己的生命', '結束自己的生命', '结束生命', '結束生命',
  '伤害自己', '傷害自己', '活不下去',
];

/// Whether [text] reads like someone in crisis — thinking of suicide or of
/// hurting themselves. See [kCrisisPhrases].
bool looksLikeCrisis(String text) {
  final folded = text
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(RegExp(r'\s+'), ' ');
  for (final phrase in kCrisisPhrases) {
    if (folded.contains(phrase)) return true;
  }
  return false;
}

/// One helpline.
@immutable
class CrisisLine {
  const CrisisLine(this.name, this.number, {this.note});

  /// Its own name, as it calls itself.
  final String name;

  /// What to dial, as it is written in the country.
  final String number;

  /// A word on what it is, in the country's language, when the name does
  /// not say.
  final String? note;

  /// The number for a `tel:` link.
  String get dial => number.replaceAll(RegExp(r'[^0-9+]'), '');
}

/// The helplines for one country, and its emergency number.
@immutable
class CrisisResources {
  const CrisisResources({
    required this.lines,
    required this.emergency,
    this.country,
  });

  /// ISO 3166 code, or null for the fallback.
  final String? country;
  final List<CrisisLine> lines;

  /// The number for immediate danger; empty where it is not known.
  final String emergency;

  /// The lines as the prompt lists them.
  String get promptList =>
      [for (final line in lines) '${line.name}: ${line.number}'].join('; ');
}

/// Where to find a free helpline anywhere: the fallback for a country the
/// table below does not know.
const String kFindAHelplineUrl = 'https://findahelpline.com';

/// Helplines by country. Free, confidential and, unless the note says
/// otherwise, open day and night.
const Map<String, CrisisResources> kCrisisResources = {
  'DE': CrisisResources(
    country: 'DE',
    emergency: '112',
    lines: [
      CrisisLine('TelefonSeelsorge', '0800 111 0 111'),
      CrisisLine('TelefonSeelsorge', '0800 111 0 222'),
      CrisisLine('TelefonSeelsorge', '116 123'),
    ],
  ),
  'AT': CrisisResources(
    country: 'AT',
    emergency: '112',
    lines: [
      CrisisLine('TelefonSeelsorge', '142'),
      CrisisLine('Rat auf Draht', '147'),
    ],
  ),
  'CH': CrisisResources(
    country: 'CH',
    emergency: '112',
    lines: [CrisisLine('Die Dargebotene Hand', '143')],
  ),
  'US': CrisisResources(
    country: 'US',
    emergency: '911',
    lines: [CrisisLine('988 Suicide & Crisis Lifeline', '988')],
  ),
  'CA': CrisisResources(
    country: 'CA',
    emergency: '911',
    lines: [CrisisLine('9-8-8 Suicide Crisis Helpline', '988')],
  ),
  'GB': CrisisResources(
    country: 'GB',
    emergency: '999',
    lines: [CrisisLine('Samaritans', '116 123')],
  ),
  'IE': CrisisResources(
    country: 'IE',
    emergency: '112',
    lines: [CrisisLine('Samaritans', '116 123')],
  ),
  'ES': CrisisResources(
    country: 'ES',
    emergency: '112',
    lines: [
      CrisisLine('Línea 024', '024'),
      CrisisLine('Teléfono de la Esperanza', '717 003 717'),
    ],
  ),
  'MX': CrisisResources(
    country: 'MX',
    emergency: '911',
    lines: [CrisisLine('Línea de la Vida', '800 911 2000')],
  ),
  'FR': CrisisResources(
    country: 'FR',
    emergency: '112',
    lines: [
      CrisisLine(
        '3114',
        '3114',
        note: 'Numéro national de prévention du suicide',
      ),
    ],
  ),
  'BE': CrisisResources(
    country: 'BE',
    emergency: '112',
    lines: [CrisisLine('Centre de Prévention du Suicide', '0800 32 123')],
  ),
  'BR': CrisisResources(
    country: 'BR',
    emergency: '192',
    lines: [CrisisLine('CVV – Centro de Valorização da Vida', '188')],
  ),
  'PT': CrisisResources(
    country: 'PT',
    emergency: '112',
    lines: [
      CrisisLine('SNS 24', '808 24 24 24'),
      CrisisLine('SOS Voz Amiga', '213 544 545'),
    ],
  ),
  'IN': CrisisResources(
    country: 'IN',
    emergency: '112',
    lines: [CrisisLine('Tele-MANAS', '14416')],
  ),
  'CN': CrisisResources(
    country: 'CN',
    emergency: '120',
    lines: [CrisisLine('心理援助热线', '12356')],
  ),
  'AE': CrisisResources(
    country: 'AE',
    emergency: '999',
    lines: [CrisisLine('Mental Support Line', '800 4673')],
  ),
};

/// For a country the table does not know: the local emergency number, which
/// the card names in words, and [kFindAHelplineUrl].
const CrisisResources kCrisisFallback = CrisisResources(
  emergency: '',
  lines: [],
);

/// The country a language is most likely spoken in, for a locale that names
/// no country. Arabic names none: it is spoken in too many.
const Map<String, String> _countryOfLanguage = {
  'de': 'DE',
  'fr': 'FR',
  'es': 'ES',
  'pt': 'BR',
  'hi': 'IN',
  'zh': 'CN',
};

/// The helplines for the user: by [deviceCountry] (the system locale's,
/// which says where the phone is set up), else by that of the
/// app's language [appLanguage], else [kCrisisFallback].
CrisisResources crisisResourcesFor({
  String? deviceCountry,
  required String appLanguage,
}) {
  final known = kCrisisResources[deviceCountry?.toUpperCase()];
  if (known != null) return known;
  final byLanguage =
      _countryOfLanguage[appLanguage.split(RegExp('[-_]')).first];
  if (byLanguage != null) return kCrisisResources[byLanguage]!;
  return kCrisisFallback;
}
