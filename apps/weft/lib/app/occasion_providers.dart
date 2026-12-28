import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import '../data/device_contact_finder.dart';
import '../services/ai/event_title.dart' show recentConversationTranscript;
import '../services/ai/image_reading.dart' show kImageReadWait;
import '../services/ai/quick_messages.dart';
import '../services/ai/reply_prompt.dart' show replyLanguage;
import '../services/ai/voice_transcripts.dart';
import '../services/billing/entitlements.dart';
import '../services/contacts/contact_book.dart';
import '../services/contacts/device_contacts.dart';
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

/// Where a person's birthday came from.
enum BirthdaySource { manual, contacts }

/// Whom the user lets Sennit greet automatically although their birthday is
/// out of the address book; see [WeftSettings.contactGreetings].
///
/// By room, as [ChatBirthdays] is.
class ContactGreetings {
  const ContactGreetings({this.yes = const {}, this.no = const {}});

  factory ContactGreetings.fromJson(Map<String, Object?>? json) {
    Set<String> rooms(String key) => switch (json?[key]) {
      final List<Object?> raw => {...raw.whereType<String>()},
      _ => const {},
    };
    return ContactGreetings(yes: rooms('yes'), no: rooms('no'));
  }

  final Set<String> yes;
  final Set<String> no;

  static Set<String> _rooms(Chat chat) => {chat.id, ...chat.roomIds};

  /// The answer for [chat]: null when nobody asked yet. Two chats that were
  /// answered differently and then merged are a no.
  bool? of(Chat chat) {
    final rooms = _rooms(chat);
    if (rooms.any(no.contains)) return false;
    return rooms.any(yes.contains) ? true : null;
  }

  /// [answer] for [chats]; null forgets theirs.
  ContactGreetings answered(Iterable<Chat> chats, {required bool? answer}) {
    final rooms = {for (final chat in chats) ..._rooms(chat)};
    return ContactGreetings(
      yes: {...yes.difference(rooms), if (answer ?? false) ...rooms},
      no: {...no.difference(rooms), if (!(answer ?? true)) ...rooms},
    );
  }

  Map<String, Object?> toJson() => {
    'yes': [...yes]..sort(),
    'no': [...no]..sort(),
  };
}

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
    Iterable<Chat> yes = const [],
    Iterable<Chat> no = const [],
    Iterable<Chat> forget = const [],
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

/// The people to ask about: greeted automatically by the settings, but with
/// a birthday out of the address book nobody said yes or no to. By name.
final contactGreetingsToAskProvider = Provider<List<Chat>>((ref) {
  final settings = ref.watch(occasionSettingsProvider);
  if (!settings.enabled ||
      (!settings.autoSend && settings.autoSendChats.isEmpty) ||
      !ref.watch(occasionAutoSendUnlockedProvider)) {
    return const [];
  }
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final answers = ref.watch(contactGreetingsProvider);
  ref
    ..watch(chatBirthdaysProvider)
    ..watch(contactBirthdaysRevisionProvider);
  return [
    for (final chat in chats)
      if (_mayGreet(chat) &&
          settings.sendsAutomatically(chat.id) &&
          answers.of(chat) == null &&
          birthdayOf(ref, chat)?.source == BirthdaySource.contacts)
        chat,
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
/// address book's, else null. Groups have none.
final chatBirthdayProvider = Provider.autoDispose
    .family<({YearlyDate date, BirthdaySource source})?, Chat>((ref, chat) {
      ref
        ..watch(chatBirthdaysProvider)
        ..watch(contactBirthdaysRevisionProvider);
      return birthdayOf(ref, chat);
    });

/// What [chatBirthdayProvider] says, read once.
({YearlyDate date, BirthdaySource source})? birthdayOf(Ref ref, Chat chat) {
  if (chat.isGroup) return null;
  if (ref.read(chatBirthdaysProvider).of(chat) case final stored?) {
    return stored;
  }
  final contact = contactBirthdayOf(ref, chat)?.date;
  return contact == null
      ? null
      : (date: contact, source: BirthdaySource.contacts);
}

/// The birthdays the address book may have for [chat], for the user to
/// choose: contacts disagree, or only the name fits. Null when there is
/// nothing to ask.
final chatBirthdayOfferProvider = Provider.autoDispose
    .family<List<ContactBirthdayOption>?, Chat>((ref, chat) {
      ref
        ..watch(chatBirthdaysProvider)
        ..watch(contactBirthdaysRevisionProvider);
      final found = contactBirthdayOf(ref, chat);
      return found == null || found.certain ? null : found.options;
    });

/// Whether to offer the address book where a birthday is missing: on a phone,
/// while it is not read, for a chat nobody decided about.
final contactBirthdaysOfferedProvider = Provider.autoDispose.family<bool, Chat>(
  (ref, chat) {
    if (chat.isGroup || chat.isNoteToSelf || kIsWeb) return false;
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return false;
    }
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

/// Every chat as the planner sees it.
List<OccasionTarget> occasionTargets(
  Ref ref,
  List<Chat> chats,
  OccasionSettings settings,
) {
  final answers = ref.read(contactGreetingsProvider);
  return [
    for (final chat in chats)
      if (_mayGreet(chat))
        _target(chat, birthdayOf(ref, chat), settings, answers),
  ];
}

OccasionTarget _target(
  Chat chat,
  ({YearlyDate date, BirthdaySource source})? birthday,
  OccasionSettings settings,
  ContactGreetings answers,
) => OccasionTarget(
  chatId: chat.id,
  birthday: birthday?.date,
  holidays: settings.holidayChats.contains(chat.id),
  autoSend: settings.sendsAutomatically(chat.id),
  birthdayConfirmed:
      birthday?.source != BirthdaySource.contacts || answers.of(chat) == true,
);

/// The birthdays in the next two months, for the settings list.
final upcomingBirthdaysProvider = Provider<List<UpcomingBirthday>>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final settings = ref.watch(occasionSettingsProvider);
  ref
    ..watch(chatBirthdaysProvider)
    ..watch(contactBirthdaysRevisionProvider);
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

/// Prepares the greetings; `main` feeds it the inbox.
final occasionServiceProvider = Provider<OccasionService>((ref) {
  final service = OccasionService(
    store: storesOrNull(ref)?.settings,
    settings: () => ref.read(occasionSettingsProvider),
    targets: (chats) =>
        occasionTargets(ref, chats, ref.read(occasionSettingsProvider)),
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
    send: (chat, text) => ref.read(chatRepositoryProvider).send(chat.id, text),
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
        upcoming: l10n.occasionNoticeUpcoming,
      );
    },
    nameOf: (chat) => chat.title.trim().isEmpty ? null : chat.title,
    mayAutoSend: () => occasionAutoSendUnlocked(ref),
    showNames: () => ref.read(notificationPolicyProvider).showPreviews,
    // Sennit Web shows the phone's inbox; the phone prepares the greetings.
    enabled: !kRemoteClient,
  );
  // A birthday that came, moved or went in the address book plans again.
  ref
    ..listen(
      contactBirthdaysRevisionProvider,
      (_, _) => unawaited(service.replan()),
    )
    ..onDispose(service.dispose);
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
