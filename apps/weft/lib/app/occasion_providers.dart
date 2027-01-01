import 'dart:async';

import 'package:clock/clock.dart';
import 'package:collection/collection.dart' show IterableExtension;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import '../data/device_contact_finder.dart';
import '../data/timely_sender.dart';
import '../services/ai/event_title.dart' show recentConversationTranscript;
import '../services/ai/image_reading.dart' show kImageReadWait;
import '../services/ai/quick_messages.dart';
import '../services/ai/reply_prompt.dart' show replyLanguage;
import '../services/ai/voice_transcripts.dart';
import '../services/billing/entitlements.dart';
import '../services/contacts/contact_book.dart';
import '../services/contacts/device_contacts.dart';
import '../services/contacts/separated_chats.dart';
import '../services/occasions/birthday_people.dart';
import '../services/occasions/occasion_notices.dart';
import '../services/occasions/occasion_service.dart';
import '../services/occasions/occasions.dart';
import 'ai_features.dart';
import 'auto_reply_providers.dart' show autoReplyEndpointProvider;
import 'billing_providers.dart';
import 'draft_providers.dart';
import 'image_reader_providers.dart';
import 'l10n_labels.dart';
import 'localisation.dart';
import 'notification_providers.dart';
import 'person_memory_providers.dart';
import 'providers.dart';
import 'session_providers.dart' show kRemoteClient;
import 'shortcuts.dart' show composerPrefillProvider;
import 'stores.dart';
import 'transcription_service.dart';

export '../services/occasions/birthday_people.dart';

/// The settings key of [OccasionSettings]. Under `notify.`, so it syncs.
const String kOccasionSettingsKey = 'notify.occasions';

/// What the user chose about occasions and greetings.
///
/// Birthday reminders and template drafts are free in every edition: they
/// involve no model. Writing the greeting with AI goes through the AI
/// endpoint, which Sennit Pro unlocks, and sending it by itself is Pro too —
/// see [occasionAutoSendUnlocked].
class OccasionSettingsNotifier extends Notifier<OccasionSettings> {
  @override
  OccasionSettings build() {
    ref.watch(settingsRevisionProvider);
    return OccasionSettings.fromJson(
      storesOrNull(ref)?.settings.getJson(kOccasionSettingsKey),
    );
  }

  /// Applies [change] to the settings as they are now, stores them and plans
  /// again — a time moved to earlier today must take effect now.
  void edit(OccasionSettings Function(OccasionSettings) change) {
    final next = change(state);
    storesOrNull(ref)?.settings.setJson(kOccasionSettingsKey, next.toJson());
    state = next;
    ref.read(settingsRevisionProvider.notifier).bump();
    unawaited(ref.read(occasionServiceProvider).replan());
  }
}

final occasionSettingsProvider =
    NotifierProvider<OccasionSettingsNotifier, OccasionSettings>(
      OccasionSettingsNotifier.new,
    );

/// Whether greetings may be sent by themselves here: Sennit Pro, under the
/// same gate as auto-replies — both send in the user's name while they are
/// not looking.
bool occasionAutoSendUnlocked(Ref ref) =>
    proUnlockedNow(ref, ProFeature.aiReplies);

/// [occasionAutoSendUnlocked] for the screens.
final occasionAutoSendUnlockedProvider = Provider<bool>(
  (ref) => proUnlocked(ref, ProFeature.aiReplies),
);

/// Birthdays the user entered or took over from the address book, by room.
///
/// Kept per room under `inbox.`, as nicknames are (see `ChatNicknames`): a
/// merged chat's id differs between devices, its rooms do not, and device
/// sync carries the prefix. Never sent anywhere else.
///
/// A birthday the user removed is kept as [removed], so that the address
/// book's does not take its place.
class ChatBirthdays {
  const ChatBirthdays({
    this.byRoom = const {},
    this.takenOver = const {},
    this.removedRooms = const {},
  });

  static const String prefix = 'inbox.birthday.';

  /// What is stored for a removed birthday. Versions up to 1.0.53 read it as
  /// none.
  static const String removed = 'none';

  /// After the date of a birthday that was taken over from the address book
  /// rather than entered. Versions up to 1.0.53 read such a one as none.
  static const String _takenOver = ' contacts';

  /// What is stored for [date].
  static String encode(YearlyDate? date, {bool fromContacts = false}) =>
      date == null
      ? removed
      : '${date.encode()}${fromContacts ? _takenOver : ''}';

  factory ChatBirthdays.fromSettings(Map<String, String> settings) =>
      ChatBirthdays(
        byRoom: {
          for (final MapEntry(:key, :value) in settings.entries)
            if (key.startsWith(prefix))
              key.substring(prefix.length): ?YearlyDate.parse(value),
        },
        takenOver: {
          for (final MapEntry(:key, :value) in settings.entries)
            if (key.startsWith(prefix) && value.endsWith(_takenOver))
              key.substring(prefix.length): ?YearlyDate.parse(
                value.substring(0, value.length - _takenOver.length),
              ),
        },
        removedRooms: {
          for (final MapEntry(:key, :value) in settings.entries)
            if (value == removed && key.startsWith(prefix))
              key.substring(prefix.length),
        },
      );

  final Map<String, YearlyDate> byRoom;
  final Map<String, YearlyDate> takenOver;
  final Set<String> removedRooms;

  /// [chat]'s birthday from the first of its rooms that has one; one the user
  /// entered goes before one taken over.
  ({YearlyDate date, BirthdaySource source})? of(Chat chat) {
    for (final (dates, source) in [
      (byRoom, BirthdaySource.manual),
      (takenOver, BirthdaySource.contacts),
    ]) {
      for (final room in [chat.id, ...chat.roomIds]) {
        if (dates[room] case final date?) return (date: date, source: source);
      }
    }
    return null;
  }

  /// Whether the user said what [chat]'s birthday is, or that there is none:
  /// then the address book is not asked.
  bool decided(Chat chat) =>
      of(chat) != null || [chat.id, ...chat.roomIds].any(removedRooms.contains);
}

final chatBirthdaysProvider = Provider<ChatBirthdays>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const ChatBirthdays();
  return ChatBirthdays.fromSettings(settings.all());
});

class ContactGreetingsNotifier extends Notifier<ContactGreetings> {
  @override
  ContactGreetings build() {
    ref.watch(settingsRevisionProvider);
    return ContactGreetings.fromJson(
      storesOrNull(ref)?.settings.getJson(WeftSettings.contactGreetings),
    );
  }

  /// Stores the user's answer for the people in [yes] and in [no], and plans
  /// again.
  void answer({
    Iterable<BirthdayPerson> yes = const [],
    Iterable<BirthdayPerson> no = const [],
    Iterable<BirthdayPerson> forget = const [],
  }) {
    final next = state
        .answered(yes, answer: true)
        .answered(no, answer: false)
        .answered(forget, answer: null);
    storesOrNull(
      ref,
    )?.settings.setJson(WeftSettings.contactGreetings, next.toJson());
    state = next;
    ref.read(settingsRevisionProvider.notifier).bump();
    unawaited(ref.read(occasionServiceProvider).replan());
  }
}

final contactGreetingsProvider =
    NotifierProvider<ContactGreetingsNotifier, ContactGreetings>(
      ContactGreetingsNotifier.new,
    );

bool get _onPhone =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Whether the address book is still to be read on this start. Until then
/// nobody knows which chats are with one person, or whether it may be read at
/// all.
bool _contactsAwaited(Ref ref) =>
    _onPhone &&
    ref.read(chatRepositoryProvider) is DeviceContactFinder &&
    (storesOrNull(ref)?.settings.getBool(WeftSettings.useDeviceContactNames) ??
        false) &&
    ref.read(deviceContactsAccessProvider) == null;

/// Whether the address book is being read here, now. Not on a computer, which
/// has none: what was taken over from it on the phone is only prepared there.
bool _contactsReadable(Ref ref) =>
    _onPhone &&
    (storesOrNull(ref)?.settings.getBool(WeftSettings.useDeviceContactNames) ??
        false) &&
    ref.read(deviceContactsAccessProvider) == ContactsAccess.granted;

DeviceContactFinder? _finder(Ref ref) =>
    switch (ref.read(chatRepositoryProvider)) {
      final DeviceContactFinder finder => finder,
      _ => null,
    };

/// Everybody in [chats] whose birthday is known, each once, and the chats a
/// contact's birthday is only offered in; [peopleWithBirthdays] has the rule.
({List<BirthdayPerson> people, Set<String> offered}) birthdayPeople(
  Ref ref,
  Iterable<Chat> chats,
) {
  final stored = ref.read(chatBirthdaysProvider);
  final finder = _finder(ref);
  final found = <BirthdayChat>[];
  for (final chat in chats) {
    if (chat.isNoteToSelf || chat.isGroup) continue;
    final greets = _mayGreet(chat);
    final own = greets ? stored.of(chat) : null;
    final contact = own == null ? finder?.contactBirthdayFor(chat) : null;
    final date = own?.date ?? contact?.options.first.date;
    if (date == null) continue;
    final undecided =
        contact != null &&
        (!contact.certain || !greets || stored.decided(chat));
    final who = finder?.whoIs(chat, birthday: undecided ? null : date);
    found.add(
      BirthdayChat(
        chat: chat,
        date: date,
        origin: switch (own?.source) {
          BirthdaySource.manual => BirthdayOrigin.typed,
          BirthdaySource.contacts => BirthdayOrigin.takenOver,
          null when undecided => BirthdayOrigin.undecided,
          null => BirthdayOrigin.contact,
        },
        contacts: who?.contacts ?? const {},
        candidates: who?.candidates ?? const {},
        names: who?.names ?? {?ContactBook.nameKey(chat.title)},
        numbers: who?.numbers ?? const {},
      ),
    );
  }
  return peopleWithBirthdays(found, contactsReadable: _contactsReadable(ref));
}

/// Everybody whose birthday is known, for the screens.
final birthdayPeopleProvider =
    Provider<({List<BirthdayPerson> people, Set<String> offered})>((ref) {
      ref
        ..watch(chatBirthdaysProvider)
        ..watch(contactBirthdaysRevisionProvider)
        ..watch(deviceContactsAccessProvider)
        ..watch(settingsRevisionProvider);
      return birthdayPeople(
        ref,
        ref.watch(chatsProvider).value ?? const <Chat>[],
      );
    });

/// Who [chat] is with, when their birthday is known.
final birthdayPersonProvider = Provider.autoDispose
    .family<BirthdayPerson?, Chat>(
      (ref, chat) => ref
          .watch(birthdayPeopleProvider)
          .people
          .firstWhereOrNull((p) => p.chats.any((c) => c.id == chat.id)),
    );

/// The people to ask about: greeted automatically by the settings, but with
/// a birthday out of the address book nobody said yes or no to. By name.
final contactGreetingsToAskProvider = Provider<List<BirthdayPerson>>((ref) {
  final settings = ref.watch(occasionSettingsProvider);
  if (!settings.enabled ||
      (!settings.autoSend && settings.autoSendChats.isEmpty) ||
      !ref.watch(occasionAutoSendUnlockedProvider)) {
    return const [];
  }
  final answers = ref.watch(contactGreetingsProvider);
  return [
    for (final person in ref.watch(birthdayPeopleProvider).people)
      if (person.source == BirthdaySource.contacts &&
          person.maySend &&
          person.sendsAutomatically(settings) &&
          answers.of(person) == null)
        person,
  ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
});

bool _mayGreet(Chat chat) => !chat.isPendingRequest && !chat.isNoteToSelf;

/// Counts up when the address book, or whom it is matched with, changed.
class ContactBirthdaysRevision extends Notifier<int> {
  @override
  int build() {
    final repository = ref.watch(chatRepositoryProvider);
    if (repository is! DeviceContactFinder) return 0;
    final changes = (repository as DeviceContactFinder).contactChanges;
    // Later: a provider that is just being built may be what changed it.
    void changed() => scheduleMicrotask(() {
      if (ref.mounted) state++;
    });

    changes.addListener(changed);
    ref.onDispose(() => changes.removeListener(changed));
    return 0;
  }
}

final contactBirthdaysRevisionProvider =
    NotifierProvider<ContactBirthdaysRevision, int>(
      ContactBirthdaysRevision.new,
    );

/// [chat]'s birthday and where it came from: what the user entered, else the
/// address book's, else null. Groups have none, nor has a chat it is only
/// offered in.
final chatBirthdayProvider = Provider.autoDispose
    .family<({YearlyDate date, BirthdaySource source})?, Chat>((ref, chat) {
      ref
        ..watch(chatBirthdaysProvider)
        ..watch(contactBirthdaysRevisionProvider);
      if (chat.isGroup) return null;
      if (ref.read(chatBirthdaysProvider).of(chat) case final stored?) {
        return stored;
      }
      final contact = contactBirthdayOf(ref, chat)?.date;
      return contact == null || _onlyOffered(ref, chat)
          ? null
          : (date: contact, source: BirthdaySource.contacts);
    });

/// Whether the contact's birthday may be somebody else's, whom the user has
/// another chat with.
bool _onlyOffered(Ref ref, Chat chat) => ref.watch(
  birthdayPeopleProvider.select((all) => all.offered.contains(chat.id)),
);

/// The birthdays the address book may have for [chat], for the user to
/// choose: contacts disagree, only the name fits, or the contact has other
/// chats and may be several people. Null when there is nothing to ask.
final chatBirthdayOfferProvider = Provider.autoDispose
    .family<List<ContactBirthdayOption>?, Chat>((ref, chat) {
      ref
        ..watch(chatBirthdaysProvider)
        ..watch(contactBirthdaysRevisionProvider);
      final found = contactBirthdayOf(ref, chat);
      return found == null || (found.certain && !_onlyOffered(ref, chat))
          ? null
          : found.options;
    });

/// Whether to offer the address book where a birthday is missing: on a phone,
/// while it is not read, for a chat nobody decided about.
final contactBirthdaysOfferedProvider = Provider.autoDispose.family<bool, Chat>(
  (ref, chat) {
    if (chat.isGroup || chat.isNoteToSelf || !_onPhone) return false;
    if (ref.watch(chatRepositoryProvider) is! DeviceContactFinder ||
        ref.watch(chatBirthdaysProvider).decided(chat)) {
      return false;
    }
    ref.watch(settingsRevisionProvider);
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return false;
    if (!settings.getBool(WeftSettings.useDeviceContactNames)) return true;
    // On, but the permission was taken back since.
    final access = ref.watch(deviceContactsAccessProvider);
    return access != null && access != ContactsAccess.granted;
  },
);

/// What the address book holds for [chat], or null; also null once the user
/// entered a birthday or removed one.
///
/// No network Sennit bridges hands birthdays over, so the address book is the
/// one source besides the user. It is read and matched on this device, by
/// phone number and account; see [ContactBook.birthdayOf].
ContactBirthday? contactBirthdayOf(Ref ref, Chat chat) {
  if (chat.isGroup || ref.read(chatBirthdaysProvider).decided(chat)) {
    return null;
  }
  final repository = ref.read(chatRepositoryProvider);
  if (repository is! DeviceContactFinder) return null;
  return (repository as DeviceContactFinder).contactBirthdayFor(chat);
}

/// Sets [chat]'s birthday to [date], or removes it for good when null.
/// Written under every room the chat has. One taken over [fromContacts] stays
/// known as such: it is not greeted automatically before the user agreed.
void setChatBirthday(
  WidgetRef ref,
  Chat chat,
  YearlyDate? date, {
  bool fromContacts = false,
}) {
  final settings = ref.read(storesProvider).settings;
  for (final room in {chat.id, ...chat.roomIds}) {
    settings.setString(
      '${ChatBirthdays.prefix}$room',
      ChatBirthdays.encode(date, fromContacts: fromContacts),
    );
  }
  ref.read(settingsRevisionProvider.notifier).bump();
  unawaited(ref.read(occasionServiceProvider).replan());
}

/// Every chat as the planner sees it. [waitsForNumbers], if any, is told whether
/// numbers are still being looked up, and says whether to wait for them.
List<OccasionTarget> occasionTargets(
  Ref ref,
  List<Chat> chats,
  OccasionSettings settings, {
  bool Function({required bool awaited})? waitsForNumbers,
}) {
  final answers = ref.read(contactGreetingsProvider);
  final people = {
    for (final person in birthdayPeople(ref, chats).people)
      person.chat.id: person,
  };
  // Asked for by now, all that could be.
  final awaited = _finder(ref)?.numbersAwaited ?? false;
  final apart = {
    if (storesOrNull(ref)?.settings case final settings?)
      for (final rooms in SeparatedChats(settings).open.values) ...rooms,
  };
  final wait = waitsForNumbers?.call(awaited: awaited) ?? false;
  return [
    for (final chat in chats)
      if (_mayGreet(chat))
        _target(
          chat,
          people[chat.id],
          settings,
          answers,
          apart: apart,
          wait: wait,
          numbersMissing: awaited && !wait,
        ),
  ];
}

/// [chat], and [person] when that is where they are greeted.
OccasionTarget _target(
  Chat chat,
  BirthdayPerson? person,
  OccasionSettings settings,
  ContactGreetings answers, {
  required Set<String> apart,
  required bool wait,
  required bool numbersMissing,
}) {
  final chats = [chat, ...?person?.everyChat];
  // Nobody has said yet who of two that came apart is the contact: the user
  // sends it, or nobody does.
  final byItself = !chats.any((chat) => chat.roomIds.any(apart.contains));
  return OccasionTarget(
    chatId: chat.id,
    birthday: person?.date,
    holidays: settings.holidayChats.contains(chat.id),
    autoSend: byItself && settings.sendsAutomatically(chat.id),
    sendBirthday:
        byItself &&
        person != null &&
        person.sendsAutomatically(settings) &&
        person.maySend &&
        (person.source == BirthdaySource.manual ||
            (!numbersMissing && answers.of(person) == true)),
    wait: wait && (person?.needsNumbers ?? false),
    samePerson: {
      if (person != null)
        for (final same in person.everyChat) ...{same.id, ...same.roomIds},
    },
  );
}

/// The birthdays in the next two months, for the settings list.
final upcomingBirthdaysProvider = Provider<List<UpcomingBirthday>>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final settings = ref.watch(occasionSettingsProvider);
  ref
    ..watch(chatBirthdaysProvider)
    ..watch(contactBirthdaysRevisionProvider)
    ..watch(contactGreetingsProvider);
  return upcomingBirthdays(
    today: CalendarDay.of(clock.now()),
    targets: occasionTargets(ref, chats, settings),
  );
});

/// The AI client greetings are written through; null for a fresh one per
/// request. A seam for tests, which answer for the model.
final occasionAiClientProvider = Provider<LlmClient?>((ref) => null);

/// The built-in template for [kind] in [l10n]'s language.
String defaultGreetingTemplate(
  AppL10n l10n,
  OccasionKind kind, {
  Holiday? holiday,
}) => switch ((kind, holiday)) {
  (OccasionKind.birthday, _) => l10n.occasionTemplateBirthday('{name}'),
  (_, Holiday.newYear) => l10n.occasionTemplateNewYear('{name}'),
  (_, _) => l10n.occasionTemplateChristmas('{name}'),
};

/// What the prompt calls [due], in English like the rest of it.
String occasionPromptPhrase(DueOccasion due) => switch (due.kind) {
  OccasionKind.birthday =>
    due.age == null
        ? 'their birthday today'
        : 'their birthday today (they turn ${due.age})',
  OccasionKind.holiday => due.holiday?.englishName ?? 'the holiday',
};

/// Writes [due]'s greeting for [chat] with the user's AI, or null when there
/// is none, the feature is off, the chat may not be sent, or the model wrote
/// nothing usable — the template then stands in.
///
/// The same writer quick messages use: the last few messages for the
/// language and the occasion, the person's memory and the user's own way of
/// writing to them.
Future<String?> writeGreeting(Ref ref, DueOccasion due, Chat chat) async {
  if (!ref.read(aiFeatureOnProvider(AiFeatureSwitch.greetings))) return null;
  // Nothing out of the address book goes to an AI, and "it is their birthday"
  // is out of it unless the user entered the birthday.
  if (due.kind == OccasionKind.birthday &&
      ref.read(chatBirthdaysProvider).of(chat)?.source !=
          BirthdaySource.manual) {
    return null;
  }
  final endpoint = ref.read(autoReplyEndpointProvider);
  if (endpoint == null) return null;
  final timeline = await ref.read(chatRepositoryProvider).timelineFor(chat.id);
  final messages = timeline.view().messages;
  // Nothing of an encrypted chat leaves the device unless the user allowed
  // learning from encrypted chats — the rule every feature that runs by
  // itself goes by.
  final memory = ref.read(personMemorySettingsProvider);
  if (messages.any((m) => m.encrypted) && !memory.encryptedChats) return null;
  final room = endpoint.budget.forFeature(AiFeature.quickMessage);
  final images = ref.read(imageReaderProvider);
  await images.readRecent(messages, wait: kImageReadWait);
  final heard = await heardMessages(
    ref.read(transcriptionServiceProvider),
    messages,
  );
  final transcript = recentConversationTranscript(
    heard,
    maxMessages: room.maxMessages,
    maxChars: room.transcriptChars,
    seen: images.textOf,
  );
  final draft = await composeQuickMessage(
    baseUrl: endpoint.baseUrl,
    model: endpoint.model,
    apiKey: endpoint.apiKey,
    budget: endpoint.budget,
    instruction: renderAiPrompt(
      endpoint.prompts[AiPrompt.greeting] ?? AiPrompt.greeting.defaultTemplate,
      {'occasion': occasionPromptPhrase(due)},
    ),
    transcript: transcript,
    language: replyLanguage(
      transcript,
      fallback: weftPlatformL10n().localeName.split('_').first,
    ),
    recipient: chat.isGroup ? null : firstNameOf(chat.title),
    groupName: chat.isGroup ? chat.title : null,
    memory: ref.read(aiMemoryForPromptProvider)(chat, messages),
    client: ref.read(occasionAiClientProvider),
  );
  return draft.text;
}

/// Where occasion notifications go. Overridden by a test with a fake.
final occasionNoticesProvider = Provider<OccasionNotices>(
  (ref) => LocalOccasionNotices(),
);

/// How long greetings wait for the address book after a start, should reading
/// it hang: typed birthdays and holidays do not need it.
const Duration kContactsPatience = Duration(minutes: 1);

/// How long the greetings a number could change wait for the networks to say
/// it. A first start asks for hundreds.
const Duration kNumbersPatience = Duration(minutes: 3);

/// Waits for something, but not for longer than [limit]; [onOver] is told when
/// that was up.
class _Patience {
  _Patience(this.limit, this.onOver);

  final Duration limit;
  final void Function() onOver;
  Timer? _timer;

  /// Whether to go on waiting, while it is [awaited].
  bool waits({required bool awaited}) {
    if (!awaited) {
      stop();
      return false;
    }
    return (_timer ??= Timer(limit, onOver)).isActive;
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}

/// Prepares the greetings; `main` feeds it the inbox.
final occasionServiceProvider = Provider<OccasionService>((ref) {
  late final OccasionService service;
  var planning = false;
  void planSoon() {
    if (planning) return;
    planning = true;
    scheduleMicrotask(() {
      planning = false;
      if (ref.mounted) unawaited(service.replan());
    });
  }

  final contacts = _Patience(kContactsPatience, planSoon);
  final numbers = _Patience(kNumbersPatience, planSoon);
  service = OccasionService(
    store: storesOrNull(ref)?.settings,
    settings: () => ref.read(occasionSettingsProvider),
    targets: (chats) => occasionTargets(
      ref,
      chats,
      ref.read(occasionSettingsProvider),
      waitsForNumbers: numbers.waits,
    ),
    template: (due, chat) {
      final settings = ref.read(occasionSettingsProvider);
      final template =
          settings.templateFor(due.kind, holiday: due.holiday) ??
          defaultGreetingTemplate(
            weftPlatformL10n(),
            due.kind,
            holiday: due.holiday,
          );
      return fillGreetingTemplate(
        template,
        name: chat.isGroup ? null : firstNameOf(chat.title),
      );
    },
    write: (due, chat) => writeGreeting(ref, due, chat),
    send: (chat, text, {required id, required until}) async {
      final repository = ref.read(chatRepositoryProvider);
      if (repository case final TimelySender timely) {
        return timely.sendBefore(chat.id, text, id: id, until: until);
      }
      await repository.send(chat.id, text);
      return true;
    },
    settleSend: (chat, text, {required id, required since}) async =>
        switch (ref.read(chatRepositoryProvider)) {
          final TimelySender timely => timely.settleSend(
            chat.id,
            text,
            id: id,
            since: since,
          ),
          _ => false,
        },
    saveDraft: (chat, text) {
      // Over nothing the user typed: their own draft stays, and the greeting
      // is added after it when the chat opens.
      final drafts = ref.read(draftsProvider.notifier);
      if (drafts.draftFor({chat.id}) == null) drafts.keep(chat.id, text);
      ref.read(composerPrefillProvider).offer(chat.id, text);
    },
    notices: ref.watch(occasionNoticesProvider),
    words: () {
      final l10n = weftPlatformL10n();
      return (
        title: (kind, holiday, name) =>
            occasionNoticeTitle(l10n, kind, holiday, name),
        ready: l10n.occasionNoticeReady,
        sent: l10n.occasionNoticeSent,
        notSent: l10n.occasionNoticeNotSent,
        upcoming: l10n.occasionNoticeUpcoming,
      );
    },
    nameOf: (chat) => chat.title.trim().isEmpty ? null : chat.title,
    mayAutoSend: () => occasionAutoSendUnlocked(ref),
    showNames: () => ref.read(notificationPolicyProvider).showPreviews,
    ready: () => !contacts.waits(awaited: _contactsAwaited(ref)),
    // Sennit Web shows the phone's inbox; the phone prepares the greetings.
    enabled: !kRemoteClient,
  );
  // A birthday that came, moved or went in the address book plans again, and
  // so does having read it, or not being allowed to any more.
  ref
    ..listen(contactBirthdaysRevisionProvider, (_, _) => planSoon())
    ..listen(deviceContactsAccessProvider, (_, _) => planSoon())
    ..onDispose(service.dispose)
    ..onDispose(contacts.stop)
    ..onDispose(numbers.stop);
  return service;
});

/// "Birthday: Anna", "Christmas: Anna" — or without a name, "Birthday
/// today", "Christmas".
String occasionNoticeTitle(
  AppL10n l10n,
  OccasionKind kind,
  Holiday? holiday,
  String? name,
) {
  if (kind == OccasionKind.birthday) {
    return name == null
        ? l10n.occasionNoticeBirthdayNoName
        : l10n.occasionNoticeBirthday(name);
  }
  final holidayName = l10n.holidayName(holiday ?? Holiday.christmas);
  return name == null
      ? holidayName
      : l10n.occasionNoticeHoliday(holidayName, name);
}
