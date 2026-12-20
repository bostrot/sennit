import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:weft_domain/weft_domain.dart';

import '../data/device_contact_finder.dart';
import '../services/ai/ai_prompts.dart';
import '../services/ai/event_title.dart' show recentConversationTranscript;
import '../services/ai/image_reading.dart' show kImageReadWait;
import '../services/ai/llm_budget.dart' show AiFeature;
import '../services/ai/quick_messages.dart';
import '../services/ai/reply_prompt.dart' show replyLanguage;
import '../services/ai/voice_transcripts.dart';
import '../services/billing/entitlements.dart';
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

/// Birthdays the user entered, by room.
///
/// Kept per room under `inbox.`, as nicknames are (see `ChatNicknames`): a
/// merged chat's id differs between devices, its rooms do not, and device
/// sync carries the prefix. Never sent anywhere else.
class ChatBirthdays {
  const ChatBirthdays([this.byRoom = const {}]);

  static const String prefix = 'inbox.birthday.';

  factory ChatBirthdays.fromSettings(Map<String, String> settings) =>
      ChatBirthdays({
        for (final MapEntry(:key, :value) in settings.entries)
          if (key.startsWith(prefix))
            key.substring(prefix.length): ?YearlyDate.parse(value),
      });

  final Map<String, YearlyDate> byRoom;

  /// What the user entered for [chat], from the first of its rooms that has
  /// one.
  YearlyDate? of(Chat chat) {
    for (final room in [chat.id, ...chat.roomIds]) {
      final date = byRoom[room];
      if (date != null) return date;
    }
    return null;
  }
}

final chatBirthdaysProvider = Provider<ChatBirthdays>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const ChatBirthdays();
  return ChatBirthdays.fromSettings(settings.all());
});

/// Where a person's birthday came from.
enum BirthdaySource { manual, contacts }

/// [chat]'s birthday and where it came from: what the user entered, else the
/// address book's, else null. Groups have none.
final chatBirthdayProvider = Provider.autoDispose
    .family<({YearlyDate date, BirthdaySource source})?, Chat>((ref, chat) {
      if (chat.isGroup) return null;
      final manual = ref.watch(chatBirthdaysProvider).of(chat);
      if (manual != null) return (date: manual, source: BirthdaySource.manual);
      final contact = contactBirthdayOf(ref, chat);
      return contact == null
          ? null
          : (date: contact, source: BirthdaySource.contacts);
    });

/// The birthday the address book holds for [chat], or null.
///
/// No network Sennit bridges hands birthdays over, so the address book is the
/// one source besides the user: it is matched by phone number, which covers
/// SMS, WhatsApp and Signal chats.
YearlyDate? contactBirthdayOf(Ref ref, Chat chat) {
  if (chat.isGroup) return null;
  final repository = ref.read(chatRepositoryProvider);
  if (repository is! DeviceContactFinder) return null;
  return YearlyDate.parse(
    (repository as DeviceContactFinder).deviceContactFor(chat)?.birthday,
  );
}

/// Sets [chat]'s birthday to [date], or removes it when null. Written under
/// every room the chat has.
void setChatBirthday(WidgetRef ref, Chat chat, YearlyDate? date) {
  final settings = ref.read(storesProvider).settings;
  for (final room in {chat.id, ...chat.roomIds}) {
    if (date == null) {
      settings.remove('${ChatBirthdays.prefix}$room');
    } else {
      settings.setString('${ChatBirthdays.prefix}$room', date.encode());
    }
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
  final manual = ref.read(chatBirthdaysProvider);
  return [
    for (final chat in chats)
      if (!chat.isPendingRequest)
        OccasionTarget(
          chatId: chat.id,
          birthday: chat.isGroup
              ? null
              : manual.of(chat) ?? contactBirthdayOf(ref, chat),
          holidays: settings.holidayChats.contains(chat.id),
          autoSend: settings.sendsAutomatically(chat.id),
        ),
  ];
}

/// The birthdays in the next two months, for the settings list.
final upcomingBirthdaysProvider = Provider<List<UpcomingBirthday>>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final settings = ref.watch(occasionSettingsProvider);
  ref.watch(chatBirthdaysProvider);
  return upcomingBirthdays(
    today: CalendarDay.of(clock.now()),
    targets: occasionTargets(ref, chats, settings),
  );
});

/// The HTTP client greetings are written through; null for a fresh one per
/// request. A seam for tests, which answer for the model.
final occasionAiClientProvider = Provider<http.Client?>((ref) => null);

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
  ref.onDispose(service.dispose);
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
