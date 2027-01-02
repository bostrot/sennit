import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:weft_store/weft_store.dart';

import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../contacts/separated_chats.dart';
import 'outgoing_person.dart';

export 'outgoing_person.dart';

/// One message waiting for its send time: to one chat, or to several people
/// who each get their own.
@immutable
class ScheduledMessage {
  const ScheduledMessage({
    required this.id,
    required this.chatId,
    required this.chatTitle,
    required this.body,
    required this.dueAtMs,
    this.networkId,
    this.roomId,
    this.people = const [],
    this.done = const {},
    this.failed = const {},
    this.sending,
    this.unsure = false,
    this.separated = false,
  });

  /// To one person.
  ScheduledMessage.to(
    OutgoingPerson person, {
    required String id,
    required String body,
    required DateTime dueAt,
  }) : this(
         id: id,
         chatId: person.chatId,
         chatTitle: person.name,
         body: body,
         dueAtMs: dueAt.millisecondsSinceEpoch,
         networkId: person.network,
         roomId: person.roomId,
       );

  /// To each of [people]; [listName] is the broadcast list they come from,
  /// empty for chats ticked one by one.
  ScheduledMessage.toMany(
    List<OutgoingPerson> people, {
    required String id,
    required String listName,
    required String body,
    required DateTime dueAt,
  }) : this(
         id: id,
         chatId: '',
         chatTitle: listName,
         body: body,
         dueAtMs: dueAt.millisecondsSinceEpoch,
         people: people,
       );

  final String id;

  /// The chat it goes to; empty when it goes to [people].
  final String chatId;

  /// For the outbox list and the confirmation — the chat may have been
  /// renamed or merged by the time it sends. The list's name for [people].
  final String chatTitle;

  final String body;
  final int dueAtMs;
  final String? networkId;

  /// The room of [chatId] it goes to; null for one scheduled before rooms
  /// were kept.
  final String? roomId;

  /// Everybody it goes to, when that is not one chat. Fixed when it was
  /// scheduled: a list changed since does not change who gets this.
  final List<OutgoingPerson> people;

  /// Whom it went to already, by [OutgoingPerson.key], and whom it did not
  /// reach. Neither gets it again by itself.
  final Set<String> done;
  final Set<String> failed;

  /// Whom it is on its way to right now. Stored before it leaves: found
  /// again after a restart, nobody knows whether it arrived.
  final String? sending;

  /// One of [failed] may have got it after all.
  final bool unsure;

  /// One of [failed] is a chat that was taken out of the contact this was
  /// meant for. It waits until the user has looked who that is.
  final bool separated;

  bool get isBroadcast => people.isNotEmpty;

  /// Everybody it goes to.
  List<OutgoingPerson> get everyone => isBroadcast
      ? people
      : [
          OutgoingPerson(
            chatId: chatId,
            roomId: roomId ?? '',
            network: networkId ?? '',
            name: chatTitle,
          ),
        ];

  /// Who still gets it when its time comes.
  List<OutgoingPerson> get waiting => [
    for (final person in everyone)
      if (!done.contains(person.key) && !failed.contains(person.key)) person,
  ];

  /// Its time came and it did not reach everybody. It waits for the user.
  bool get stuck => failed.isNotEmpty && waiting.isEmpty;

  DateTime get dueAt => DateTime.fromMillisecondsSinceEpoch(dueAtMs);

  /// The same message with new words or a new time — what editing it in the
  /// overview writes back. Whoever did not get it is tried again, but not
  /// somebody the user has yet to choose: see [givenTo].
  ScheduledMessage copyWith({String? body, DateTime? dueAt}) {
    final again = dueAt != null && !separated;
    return _with(
      body: body,
      dueAtMs: dueAt?.millisecondsSinceEpoch,
      failed: again ? const {} : null,
      unsure: again ? false : null,
    );
  }

  /// The same message, which goes to [person] instead of to [key], whose chat
  /// is not part of the contact any more. The user has said so.
  ScheduledMessage givenTo(String key, OutgoingPerson person) {
    final left = {...failed}..remove(key);
    return ScheduledMessage(
      id: id,
      chatId: isBroadcast ? chatId : person.chatId,
      chatTitle: isBroadcast ? chatTitle : person.name,
      body: body,
      dueAtMs: dueAtMs,
      networkId: isBroadcast ? networkId : person.network,
      roomId: isBroadcast ? roomId : person.roomId,
      people: [
        for (final other in people)
          if (other.key == key) person else if (other.key != person.key) other,
      ],
      done: done,
      failed: left,
      sending: sending,
      unsure: unsure && left.isNotEmpty,
      separated: left.isNotEmpty,
    );
  }

  ScheduledMessage _with({
    String? body,
    int? dueAtMs,
    Set<String>? done,
    Set<String>? failed,
    String? Function()? sending,
    bool? unsure,
    bool? separated,
  }) => ScheduledMessage(
    id: id,
    chatId: chatId,
    chatTitle: chatTitle,
    body: body ?? this.body,
    dueAtMs: dueAtMs ?? this.dueAtMs,
    networkId: networkId,
    roomId: roomId,
    people: people,
    done: done ?? this.done,
    failed: failed ?? this.failed,
    sending: sending == null ? this.sending : sending(),
    unsure: unsure ?? this.unsure,
    separated: separated ?? this.separated,
  );

  /// The same message, which goes to none of [rooms] by itself any more. With
  /// [SeparatedChats.onlyMerged] before a room, one for that chat on its own
  /// still does.
  ScheduledMessage heldBackFrom(Set<String> rooms) {
    final held = {
      for (final person in waiting)
        if (rooms.contains(person.key) ||
            person.chatId != person.key &&
                rooms.contains('${SeparatedChats.onlyMerged}${person.key}'))
          person.key,
    };
    return held.isEmpty
        ? this
        : _with(failed: {...failed, ...held}, separated: true);
  }

  /// About to go to [key].
  ScheduledMessage leavingFor(String key) => _with(sending: () => key);

  /// It went to [key], or it did not.
  ScheduledMessage settled(String key, {required bool sent}) => _with(
    sending: () => null,
    done: sent ? {...done, key} : null,
    failed: sent ? null : {...failed, key},
  );

  /// As it is found when the app starts. One that was on its way is not sent
  /// again by itself, and with [foreign] nothing of it is: it comes from a
  /// backup, and may have gone out since that was made.
  ScheduledMessage reopened({bool foreign = false}) {
    if (foreign && waiting.isNotEmpty) {
      return _with(
        sending: () => null,
        failed: {...failed, for (final person in waiting) person.key},
        unsure: true,
      );
    }
    final last = sending;
    return last == null
        ? this
        : _with(sending: () => null, failed: {...failed, last}, unsure: true);
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'chatId': chatId,
    'chatTitle': chatTitle,
    'body': body,
    'dueAtMs': dueAtMs,
    'network': ?networkId,
    'room': ?roomId,
    if (people.isNotEmpty) 'people': [for (final p in people) p.toJson()],
    if (done.isNotEmpty) 'done': done.toList(),
    if (failed.isNotEmpty) 'failed': failed.toList(),
    'sending': ?sending,
    if (unsure) 'unsure': true,
    if (separated) 'separated': true,
  };

  static ScheduledMessage? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final chatId = raw['chatId'];
    final body = raw['body'];
    final dueAtMs = raw['dueAtMs'];
    if (id is! String || chatId is! String || body is! String) return null;
    if (dueAtMs is! int) return null;
    Set<String> keys(Object? list) => {
      if (list is List) ...list.whereType<String>(),
    };
    final people = raw['people'];
    return ScheduledMessage(
      id: id,
      chatId: chatId,
      chatTitle: raw['chatTitle'] is String ? raw['chatTitle'] as String : '',
      body: body,
      dueAtMs: dueAtMs,
      networkId: raw['network'] as String?,
      roomId: raw['room'] as String?,
      people: [
        if (people is List)
          for (final person in people) ?OutgoingPerson.fromJson(person),
      ],
      done: keys(raw['done']),
      failed: keys(raw['failed']),
      sending: raw['sending'] as String?,
      unsure: raw['unsure'] == true,
      separated: raw['separated'] == true,
    );
  }
}

/// The one list of messages to send later, whoever put them there.
abstract interface class ScheduledOutbox {
  List<ScheduledMessage> get messages;

  /// Adds [message]. One with an id that is there already changes nothing.
  void schedule(ScheduledMessage message);

  /// Puts [message] in place of the one with its id. False when that one is
  /// gone or on its way.
  bool replace(ScheduledMessage message);

  /// Takes it off the list. False when it was not there any more, or is on
  /// its way to the last one it goes to.
  bool cancel(String id);
}

/// Posts "you wanted to come back to this" notifications.
///
/// Scheduled through the OS, so a reminder fires with the app closed. The
/// instant is computed in UTC — an absolute moment needs no timezone database
/// to be right, and Weft has not initialised one with the device's zone.
class ReminderScheduler {
  ReminderScheduler({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  static var _tzReady = false;

  /// The id a reminder for [chatId] at [at] is posted under.
  ///
  /// Stable per chat+time so re-scheduling the same reminder replaces it.
  static int idFor(String chatId, DateTime at) =>
      Object.hash(chatId, at.millisecondsSinceEpoch) & 0x7fffffff;

  Future<void> remind({
    required String chatId,
    required String title,
    required String body,
    required DateTime at,
  }) async {
    if (!_tzReady) {
      tzdata.initializeTimeZones();
      _tzReady = true;
    }

    final delay = at.difference(DateTime.now());
    final when = tz.TZDateTime.now(tz.UTC).add(delay);

    await _plugin.zonedSchedule(
      id: idFor(chatId, at),
      title: title,
      body: body,
      scheduledDate: when,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'weft.reminders',
          'Reminders',
          channelDescription: 'Messages you asked to be reminded about',
          importance: Importance.high,
          priority: Priority.high,
          category: AndroidNotificationCategory.reminder,
        ),
        iOS: DarwinNotificationDetails(),
        macOS: DarwinNotificationDetails(),
      ),
      // Inexact spares the exact-alarm permission; a reminder a minute late
      // is still a reminder.
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      // A bare link payload — NotificationPayload.decode reads it as
      // link-only and the tap opens the conversation.
      payload: 'weft://chat/${Uri.encodeComponent(chatId)}',
    );
  }

  /// Takes back a reminder that has not fired yet.
  Future<void> cancel(int id) => _plugin.cancel(id: id);
}

/// A reminder the user asked for and that has not come due yet.
@immutable
class PendingReminder {
  const PendingReminder({
    required this.chatId,
    required this.chatTitle,
    required this.title,
    required this.body,
    required this.dueAtMs,
  });

  final String chatId;

  /// For the overview: the notification title names the sender, not the chat.
  final String chatTitle;

  /// What the notification will say.
  final String title;
  final String body;
  final int dueAtMs;

  DateTime get dueAt => DateTime.fromMillisecondsSinceEpoch(dueAtMs);

  /// The OS notification it is scheduled as.
  int get id => ReminderScheduler.idFor(chatId, dueAt);

  PendingReminder at(DateTime when) => PendingReminder(
    chatId: chatId,
    chatTitle: chatTitle,
    title: title,
    body: body,
    dueAtMs: when.millisecondsSinceEpoch,
  );

  Map<String, Object?> toJson() => {
    'chatId': chatId,
    'chatTitle': chatTitle,
    'title': title,
    'body': body,
    'dueAtMs': dueAtMs,
  };

  static PendingReminder? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final chatId = raw['chatId'];
    final title = raw['title'];
    final body = raw['body'];
    final dueAtMs = raw['dueAtMs'];
    if (chatId is! String || title is! String || body is! String) return null;
    if (dueAtMs is! int) return null;
    return PendingReminder(
      chatId: chatId,
      chatTitle: raw['chatTitle'] is String ? raw['chatTitle'] as String : '',
      title: title,
      body: body,
      dueAtMs: dueAtMs,
    );
  }
}

/// A reminder about a whole chat rather than one message — what a
/// notification's "Remind me" sets.
PendingReminder chatReminder({
  required String chatId,
  required String chatTitle,
  required DateTime at,
}) => PendingReminder(
  chatId: chatId,
  chatTitle: chatTitle,
  title: weftPlatformL10n().chatReminderTitle(chatTitle),
  body: '',
  dueAtMs: at.millisecondsSinceEpoch,
);

/// The reminders still to come, so they can be listed, moved and taken back.
///
/// The OS holds the reminder itself and fires it with the app closed; this is
/// the app's own note of what it asked for, because the OS will not list an
/// app's pending notifications back on every platform. Entries whose time has
/// passed are dropped when read: by then the reminder has fired.
class ReminderList extends Notifier<List<PendingReminder>> {
  static const _key = 'schedule.reminders';

  @override
  List<PendingReminder> build() {
    final json = storesOrNull(ref)?.settings.getJson(_key);
    final list = json?['pending'];
    if (list is! List) return const [];
    final now = DateTime.now();
    return [
      for (final entry in list)
        if (PendingReminder.fromJson(entry) case final reminder?
            when reminder.dueAt.isAfter(now))
          reminder,
    ];
  }

  /// Schedules [reminder] with the OS and notes it.
  Future<void> add(PendingReminder reminder) async {
    await ref
        .read(reminderSchedulerProvider)
        .remind(
          chatId: reminder.chatId,
          title: reminder.title,
          body: reminder.body,
          at: reminder.dueAt,
        );
    state = [
      for (final r in state)
        if (r.id != reminder.id) r,
      reminder,
    ];
    _persist();
  }

  /// Notes [reminder] with no app running — a notification's "Remind me" acted
  /// on headless. The OS reminder is the caller's; this is the note the list
  /// reads back when the app next starts.
  static void record(SettingsStore settings, PendingReminder reminder) {
    final list = settings.getJson(_key)?['pending'];
    final now = DateTime.now();
    settings.setJson(_key, {
      'pending': [
        if (list is List)
          for (final entry in list)
            if (PendingReminder.fromJson(entry) case final r?
                when r.dueAt.isAfter(now) && r.id != reminder.id)
              r.toJson(),
        reminder.toJson(),
      ],
    });
  }

  /// Moves [reminder] to [when].
  Future<void> reschedule(PendingReminder reminder, DateTime when) async {
    await cancel(reminder);
    await add(reminder.at(when));
  }

  Future<void> cancel(PendingReminder reminder) async {
    await ref.read(reminderSchedulerProvider).cancel(reminder.id);
    state = [
      for (final r in state)
        if (r.id != reminder.id) r,
    ];
    _persist();
  }

  void _persist() {
    final now = DateTime.now();
    storesOrNull(ref)?.settings.setJson(_key, {
      'pending': [
        for (final r in state)
          if (r.dueAt.isAfter(now)) r.toJson(),
      ],
    });
  }
}

final reminderSchedulerProvider = Provider<ReminderScheduler>(
  (ref) => ReminderScheduler(),
);

final reminderListProvider =
    NotifierProvider<ReminderList, List<PendingReminder>>(ReminderList.new);
