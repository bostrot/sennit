import 'package:weft/services/todo/todo_priority.dart';

/// One invented to-do and the level a person would give it.
class TrialTodo {
  const TrialTodo(
    this.want,
    this.language,
    this.title, {
    this.said = const [],
    this.due,
    this.age = 1,
    this.close = false,
  });

  final TodoImportance want;
  final String language;
  final String title;

  /// The messages it came from, as (days ago, whether the user's own, text).
  final List<(int, bool, String)> said;

  /// In how many days it is due.
  final int? due;

  /// How many days it has been on the list.
  final int age;

  /// Whether it is from a chat the user has pinned.
  final bool close;
}

const _high = TodoImportance.high;
const _normal = TodoImportance.normal;
const _low = TodoImportance.low;

/// Sixty plain to-dos. The wanted levels were written down before the rules
/// were, and have not been changed since.
const List<TrialTodo> kTodoPriorityTrial = [
  // English
  TrialTodo(_high, 'en', 'Return the library books', due: 0),
  TrialTodo(_high, 'en', 'Renew the parking permit', due: -2, age: 20),
  TrialTodo(_normal, 'en', 'Buy light bulbs'),
  TrialTodo(_normal, 'en', 'Book the campsite', due: 12),
  TrialTodo(_low, 'en', 'Sort the old holiday photos some day', age: 12),
  TrialTodo(
    _high,
    'en',
    'Send Nora the photos',
    said: [
      (3, false, 'Can you send me the photos from Saturday?'),
      (1, false, 'Did you find time for the photos yet?'),
    ],
  ),
  TrialTodo(
    _high,
    'en',
    'Fix the broken lock',
    said: [(0, false, 'The lock is broken, can you come over ASAP please?')],
  ),
  TrialTodo(
    _low,
    'en',
    'Lend Theo the drill',
    said: [
      (1, false, 'Could I borrow your drill? No rush, whenever suits you'),
    ],
  ),
  TrialTodo(_high, 'en', 'Pay the electricity bill', due: 2),
  TrialTodo(_high, 'en', 'Hand in the tax return by Monday', age: 1),
  TrialTodo(
    _normal,
    'en',
    'Bring a salad to the picnic',
    said: [(0, true, "I'll bring a salad")],
    due: 6,
  ),
  TrialTodo(_low, 'en', 'Learn to juggle', age: 70),

  // German
  TrialTodo(_high, 'de', 'Paket zur Post bringen', due: 0),
  TrialTodo(_high, 'de', 'Dringend: Heizung entlüften'),
  TrialTodo(_normal, 'de', 'Blumenerde kaufen'),
  TrialTodo(_high, 'de', 'Unterlagen bis morgen abgeben', age: 0),
  TrialTodo(_low, 'de', 'Irgendwann den Keller aufräumen', age: 5),
  TrialTodo(
    _low,
    'de',
    'Ole das Buch zurückgeben',
    said: [
      (1, false, 'Bringst du mir das Buch mal wieder mit? Eilt aber nicht'),
    ],
  ),
  TrialTodo(
    _high,
    'de',
    'Mila den Schlüssel geben',
    said: [
      (4, false, 'Kannst du mir den Schlüssel geben?'),
      (0, false, 'Denkst du noch an den Schlüssel?'),
    ],
  ),
  TrialTodo(_high, 'de', 'Rechnung vom Zahnarzt überweisen', due: 3),
  TrialTodo(
    _normal,
    'de',
    'Kuchen für das Sommerfest backen',
    said: [(0, false, 'Backst du bitte wieder einen Kuchen?')],
    due: 9,
  ),
  TrialTodo(
    _high,
    'de',
    'Oma beim Umzug helfen',
    said: [(5, false, 'Kannst du mir beim Umzug helfen?')],
    close: true,
  ),

  // French
  TrialTodo(_high, 'fr', 'Rappeler le plombier', due: 0),
  TrialTodo(_normal, 'fr', 'Acheter du pain'),
  TrialTodo(_high, 'fr', 'Envoyer le dossier avant lundi', age: 1),
  TrialTodo(
    _high,
    'fr',
    'Donner les clés à Lou',
    said: [(0, false, "C'est urgent, tu peux me donner les clés ?")],
  ),
  TrialTodo(
    _low,
    'fr',
    'Prêter la tente à Hugo',
    said: [(2, false, 'Tu peux me prêter ta tente ? Rien ne presse')],
  ),
  TrialTodo(_high, 'fr', 'Payer la facture d’eau', due: 1),
  TrialTodo(_normal, 'fr', 'Choisir un film pour samedi', due: 5),

  // Spanish
  TrialTodo(_high, 'es', 'Llevar el coche al taller', due: -1),
  TrialTodo(_normal, 'es', 'Comprar pilas'),
  TrialTodo(
    _high,
    'es',
    'Mandar el contrato a Inés',
    said: [(0, false, 'Necesito el contrato cuanto antes, por favor')],
  ),
  TrialTodo(
    _low,
    'es',
    'Devolver la guitarra a Leo',
    said: [(1, false, 'Me devuelves la guitarra? Sin prisa')],
  ),
  TrialTodo(_high, 'es', 'Entregar la solicitud antes del viernes', age: 1),
  TrialTodo(_high, 'es', 'Pagar el alquiler', due: 2),
  TrialTodo(_low, 'es', 'Aprender a hacer pan algún día', age: 8),

  // Portuguese
  TrialTodo(_high, 'pt', 'Buscar o bolo', due: 0),
  TrialTodo(_normal, 'pt', 'Comprar café'),
  TrialTodo(_high, 'pt', 'Responder à escola até amanhã', age: 0),
  TrialTodo(
    _high,
    'pt',
    'Ligar para a Rita',
    said: [
      (3, false, 'Podes ligar-me?'),
      (1, false, 'Ainda estou à espera da tua chamada'),
    ],
  ),
  TrialTodo(
    _low,
    'pt',
    'Emprestar o livro ao Tiago',
    said: [(1, false, 'Podes emprestar-me o livro? Sem pressa')],
  ),
  TrialTodo(_high, 'pt', 'Pagar a conta da luz', due: 3),

  // Chinese
  TrialTodo(_high, 'zh', '给小林回电话', due: 0),
  TrialTodo(_normal, 'zh', '买牛奶'),
  TrialTodo(_high, 'zh', '周一前交报告', age: 1),
  TrialTodo(_high, 'zh', '把钥匙给小美', said: [(0, false, '你能尽快把钥匙给我吗？')]),
  TrialTodo(_low, 'zh', '把书还给小杰', said: [(1, false, '书可以还给我吗？不着急')]),
  TrialTodo(_high, 'zh', '交房租', due: 2),

  // Hindi
  TrialTodo(_high, 'hi', 'बैंक जाना', due: 0),
  TrialTodo(_normal, 'hi', 'दूध खरीदना'),
  TrialTodo(_high, 'hi', 'सोमवार तक फॉर्म जमा करना', age: 1),
  TrialTodo(
    _high,
    'hi',
    'मीरा को दवा देना',
    said: [(0, false, 'क्या तुम तुरंत दवा ला सकते हो?')],
  ),
  TrialTodo(
    _low,
    'hi',
    'रवि को किताब लौटाना',
    said: [(1, false, 'किताब लौटा देना, कोई जल्दी नहीं है')],
  ),
  TrialTodo(_high, 'hi', 'बिजली का बिल भरना', due: 2),

  // Arabic
  TrialTodo(_high, 'ar', 'الاتصال بالطبيب', due: 0),
  TrialTodo(_normal, 'ar', 'شراء الحليب'),
  TrialTodo(_high, 'ar', 'تسليم التقرير قبل يوم الاثنين', age: 1),
  TrialTodo(
    _high,
    'ar',
    'إرسال الصور إلى ليلى',
    said: [(0, false, 'أحتاج الصور بشكل عاجل من فضلك')],
  ),
  TrialTodo(
    _low,
    'ar',
    'إعادة الكتاب إلى سامي',
    said: [(1, false, 'هل يمكنك إعادة الكتاب؟ لا داعي للعجلة')],
  ),
  TrialTodo(_high, 'ar', 'دفع فاتورة الماء', due: 2),
];

/// Thirty more, written to trip the rules up: words that mean something else
/// here, a day that is not a deadline, asking without a word from the lists.
/// The levels were fixed before the first run as well.
const List<TrialTodo> kTodoPriorityHardTrial = [
  TrialTodo(_normal, 'en', 'Pay Theo a compliment', age: 2),
  TrialTodo(_normal, 'en', 'Buy a fine-tip pen'),
  TrialTodo(_normal, 'en', 'Read the book about important inventions'),
  TrialTodo(_normal, 'en', 'Print the photos from Monday'),
  TrialTodo(_low, 'en', 'Repaint the shed, can wait until spring'),
  TrialTodo(
    _high,
    'en',
    'Drop off the spare key',
    said: [(0, false, 'I am locked out, please come quickly with the key!')],
  ),
  TrialTodo(_high, 'en', 'Submit the visa form', due: 4),
  TrialTodo(
    _normal,
    'en',
    'Send Ada the recipe',
    said: [
      (0, false, 'That cake was great'),
      (0, false, 'Could you send me the recipe?'),
    ],
  ),
  TrialTodo(
    _low,
    'en',
    'Show Ben the slides',
    said: [(6, false, 'Would love to see the slides at some point')],
  ),
  TrialTodo(_normal, 'de', 'Guten-Morgen-Karte für Mila basteln', age: 0),
  TrialTodo(_normal, 'de', 'Wichtigtuer-Kostüm für die Party nähen'),
  TrialTodo(_high, 'de', 'Steuererklärung', due: 6),
  TrialTodo(_high, 'de', 'Brot kaufen, der Laden macht gleich zu', age: 0),
  TrialTodo(
    _high,
    'de',
    'Finn abholen',
    said: [(0, false, 'Kannst du Finn abholen? Ich stehe im Stau, schnell!')],
  ),
  TrialTodo(
    _low,
    'de',
    'Jana das Rezept schicken',
    said: [(3, false, 'Schick mir mal das Rezept, hat keine Eile')],
  ),
  TrialTodo(_normal, 'de', 'Ersten Entwurf nicht vor Montag schicken'),
  TrialTodo(_high, 'fr', 'Rendre le formulaire au plus tard vendredi'),
  TrialTodo(_normal, 'fr', 'Demander la recette à Lou'),
  TrialTodo(
    _high,
    'fr',
    'Réserver la salle',
    said: [
      (4, false, 'Tu t’occupes de la salle ?'),
      (1, false, 'Alors, la salle ?'),
    ],
  ),
  TrialTodo(_normal, 'es', 'Pagar una ronda a los amigos'),
  TrialTodo(_high, 'es', 'Renovar el DNI, caduca esta semana'),
  TrialTodo(_low, 'es', 'Ordenar el trastero cuando haya tiempo'),
  TrialTodo(_normal, 'pt', 'Ver o jogo de domingo'),
  TrialTodo(_high, 'pt', 'Entregar o trabalho na segunda', age: 1),
  TrialTodo(_normal, 'zh', '看周一的照片'),
  TrialTodo(_high, 'zh', '接小杰', said: [(0, false, '快点来接小杰，他发烧了')]),
  TrialTodo(_low, 'hi', 'अलमारी साफ करना, जब मन करे'),
  TrialTodo(_high, 'hi', 'स्कूल की फीस भरना', due: 3),
  TrialTodo(_normal, 'ar', 'قراءة كتاب عن مهمة الفضاء'),
  TrialTodo(_high, 'ar', 'تجديد جواز السفر', due: 3),
];
