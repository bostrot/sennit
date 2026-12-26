import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../sync/todo_plan.dart';
import '../todo_item.dart';
import '../todo_marks.dart';

/// What the user allowed for Reminders. There is no write-only tier: Apple
/// gives an app all of Reminders or nothing.
enum RemindersAccess {
  /// No answer yet; the system prompt can still be shown.
  notAsked,
  full,

  /// Refused or withdrawn. Only the system settings undo it.
  denied,

  /// No Reminders on this platform.
  unsupported,
}

/// One list in the Reminders app: its name and account, never what is in it.
@immutable
class RemindersList {
  const RemindersList({required this.id, required this.title, this.account});

  final String id;
  final String title;

  /// The account it syncs with ("iCloud"), when the system says.
  final String? account;
}

/// The link a reminder carries: the to-do's id and nothing else, so neither a
/// name nor a room reaches iCloud. Tapped, it opens the to-do's message.
String todoReminderLink(String todoId) =>
    'weft://todo/${Uri.encodeComponent(todoId)}';

/// The id in [url] when it is a [todoReminderLink].
String? todoIdFromReminderLink(String? url) {
  const prefix = 'weft://todo/';
  if (url == null || !url.startsWith(prefix)) return null;
  try {
    final id = Uri.decodeComponent(url.substring(prefix.length));
    return id.isEmpty ? null : id;
  } on ArgumentError {
    return null;
  }
}

/// Apple's priority, 0 to 9, as a level: 1 to 4 is high, 5 medium, 6 to 9 low,
/// and 0 none, which is Sennit's "automatic".
TodoImportance? levelFromReminder(Object? priority) => switch (priority) {
  final int p when p >= 1 && p <= 4 => TodoImportance.high,
  5 => TodoImportance.normal,
  final int p when p >= 6 && p <= 9 => TodoImportance.low,
  _ => null,
};

/// The other way round, with the numbers the Reminders app writes itself.
int reminderPriority(TodoImportance? level) => switch (level) {
  TodoImportance.high => 1,
  TodoImportance.normal => 5,
  TodoImportance.low => 9,
  null => 0,
};

/// An [EntryWrite] as `RemindersChannel.swift` takes it.
extension ReminderWrite on EntryWrite {
  Map<String, Object?> toMap() => switch (this) {
    CreateEntry(:final todoId, :final title, :final due, :final level) => {
      'op': 'create',
      'title': title,
      if (due != null) 'due': formatTodoDate(due),
      if (level != null) 'priority': reminderPriority(level),
      'link': todoReminderLink(todoId),
    },
    final UpdateEntry update => {
      'op': 'update',
      'id': update.id,
      'title': ?update.title,
      if (update.setDue)
        'due': update.due == null ? '' : formatTodoDate(update.due!),
      'done': ?update.done,
      'doneAt': ?update.doneAt?.millisecondsSinceEpoch,
      if (update.setLevel) 'priority': reminderPriority(update.level),
      if (update.linkTo case final todoId?) 'link': todoReminderLink(todoId),
    },
    DeleteEntry(:final id) => {'op': 'delete', 'id': id},
  };
}

/// Apple's Reminders, as far as Sennit uses them: one list. A fake stands in
/// for it in tests.
abstract interface class AppleReminders {
  /// Whether this platform has Reminders at all.
  bool get supported;

  Future<RemindersAccess> access();

  /// Shows the system prompt. Only after the user turned the switch on.
  Future<RemindersAccess> requestAccess();

  /// Opens the system settings where a refusal is undone.
  Future<void> openSettings();

  /// The lists that can be written to, for the user to choose from.
  Future<List<RemindersList>> lists();

  /// Makes a list in the account new reminders go to.
  Future<RemindersList> createList(String title);

  /// Everything in list [listId], or null when there is no such list.
  Future<List<ListEntry>?> reminders(String listId);

  /// Applies [writes] to list [listId], all or none. A reminder that is no
  /// longer in that list is skipped, never followed elsewhere.
  Future<void> write(String listId, List<EntryWrite> writes);

  /// Removes list [listId] if nothing is left in it.
  Future<void> deleteListIfEmpty(String listId);

  /// Something in Reminders changed, here or on another device.
  Stream<void> get changes;
}

/// [AppleReminders] over EventKit, `RemindersChannel.swift` on iOS and macOS.
class ChannelAppleReminders implements AppleReminders {
  ChannelAppleReminders() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _changes.add(null);
    });
  }

  static const _channel = MethodChannel('com.bostrot.weft/reminders');
  final StreamController<void> _changes = StreamController.broadcast();

  @override
  bool get supported => true;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<RemindersAccess> access() async =>
      _accessFrom(await _channel.invokeMethod<String>('access'));

  @override
  Future<RemindersAccess> requestAccess() async =>
      _accessFrom(await _channel.invokeMethod<String>('requestAccess'));

  static RemindersAccess _accessFrom(String? value) => switch (value) {
    'full' => RemindersAccess.full,
    'notAsked' => RemindersAccess.notAsked,
    _ => RemindersAccess.denied,
  };

  @override
  Future<void> openSettings() => _channel.invokeMethod<void>('openSettings');

  @override
  Future<List<RemindersList>> lists() async => [
    for (final map
        in await _channel.invokeListMethod<Map<Object?, Object?>>('lists') ??
            const <Map<Object?, Object?>>[])
      _listFrom(map),
  ];

  static RemindersList _listFrom(Map<Object?, Object?> map) => RemindersList(
    id: map['id']! as String,
    title: map['title']! as String,
    account: map['account'] as String?,
  );

  @override
  Future<RemindersList> createList(String title) async => _listFrom(
    (await _channel.invokeMapMethod<Object?, Object?>('createList', {
      'title': title,
    }))!,
  );

  @override
  Future<List<ListEntry>?> reminders(String listId) async {
    final rows = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'reminders',
      {'list': listId},
    );
    if (rows == null) return null;
    return [for (final row in rows) reminderFromMap(row)];
  }

  @visibleForTesting
  static ListEntry reminderFromMap(Map<Object?, Object?> map) {
    DateTime? time(String key) => switch (map[key]) {
      final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
      _ => null,
    };
    final id = map['id']! as String;
    final created = time('created') ?? DateTime.fromMillisecondsSinceEpoch(0);
    return ListEntry(
      id: id,
      externalId: map['externalId'] as String? ?? id,
      title: map['title'] as String? ?? '',
      createdAt: created,
      modifiedAt: time('modified') ?? created,
      due: switch (map['due']) {
        final String day => parseTodoDate(day),
        _ => null,
      },
      done: map['done'] == true,
      doneAt: time('doneAt'),
      todoId: todoIdFromReminderLink(map['link'] as String?),
      linkable: map['linkable'] != false,
      repeating: map['repeating'] == true,
      level: levelFromReminder(map['priority']),
    );
  }

  @override
  Future<void> write(String listId, List<EntryWrite> writes) =>
      _channel.invokeMethod<void>('write', {
        'list': listId,
        'changes': [for (final write in writes) write.toMap()],
      });

  @override
  Future<void> deleteListIfEmpty(String listId) =>
      _channel.invokeMethod<void>('deleteListIfEmpty', {'list': listId});
}

/// [AppleReminders] where there are none: Android, Windows, Linux, the web.
class UnsupportedAppleReminders implements AppleReminders {
  const UnsupportedAppleReminders();

  @override
  bool get supported => false;

  @override
  Stream<void> get changes => const Stream.empty();

  @override
  Future<RemindersAccess> access() async => RemindersAccess.unsupported;

  @override
  Future<RemindersAccess> requestAccess() async => RemindersAccess.unsupported;

  @override
  Future<void> openSettings() async {}

  @override
  Future<List<RemindersList>> lists() async => const [];

  @override
  Future<RemindersList> createList(String title) =>
      throw UnsupportedError('No Reminders on this platform');

  @override
  Future<List<ListEntry>?> reminders(String listId) async => null;

  @override
  Future<void> write(String listId, List<EntryWrite> writes) async {}

  @override
  Future<void> deleteListIfEmpty(String listId) async {}
}

/// Whether this build runs where Reminders exist: iPhone, iPad and Mac.
bool get appleRemindersPlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);
