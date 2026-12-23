import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../todo_item.dart';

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

/// One reminder in the list the user chose.
@immutable
class AppleReminder {
  const AppleReminder({
    required this.id,
    required this.externalId,
    required this.title,
    required this.createdAt,
    required this.modifiedAt,
    this.due,
    this.done = false,
    this.doneAt,
    this.todoId,
    this.linkable = true,
    this.repeating = false,
  });

  /// Names it on this device, for writes.
  final String id;

  /// The same on every device of the iCloud account.
  final String externalId;

  final String title;
  final DateTime createdAt;
  final DateTime modifiedAt;

  /// The day it is due, date only. A time set in Reminders stays there.
  final DateTime? due;
  final bool done;
  final DateTime? doneAt;

  /// The to-do in its [todoReminderLink], when it has one.
  final String? todoId;

  /// Whether the link has a place to go: false when the reminder carries
  /// another app's URL, which is left alone.
  final bool linkable;

  /// A repeating reminder. Sennit's to-dos do not repeat, so these stay with
  /// Reminders.
  final bool repeating;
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

/// One change to the list.
@immutable
sealed class ReminderWrite {
  const ReminderWrite();

  Map<String, Object?> toMap();
}

class CreateReminder extends ReminderWrite {
  const CreateReminder({required this.todoId, required this.title, this.due});

  final String todoId;
  final String title;
  final DateTime? due;

  @override
  Map<String, Object?> toMap() => {
    'op': 'create',
    'title': title,
    if (due != null) 'due': formatTodoDate(due!),
    'link': todoReminderLink(todoId),
  };
}

/// Changes only what is set: a reminder's notes, time, priority and alarms
/// are the user's.
class UpdateReminder extends ReminderWrite {
  const UpdateReminder({
    required this.id,
    this.title,
    this.due,
    this.setDue = false,
    this.done,
    this.doneAt,
    this.linkTo,
  });

  final String id;
  final String? title;

  /// The new day, or null to clear it; only with [setDue].
  final DateTime? due;
  final bool setDue;
  final bool? done;
  final DateTime? doneAt;

  /// The to-do to link it to.
  final String? linkTo;

  @override
  Map<String, Object?> toMap() => {
    'op': 'update',
    'id': id,
    'title': ?title,
    if (setDue) 'due': due == null ? '' : formatTodoDate(due!),
    'done': ?done,
    'doneAt': ?doneAt?.millisecondsSinceEpoch,
    if (linkTo case final todoId?) 'link': todoReminderLink(todoId),
  };
}

class DeleteReminder extends ReminderWrite {
  const DeleteReminder(this.id);

  final String id;

  @override
  Map<String, Object?> toMap() => {'op': 'delete', 'id': id};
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
  Future<List<AppleReminder>?> reminders(String listId);

  /// Applies [writes] to list [listId], all or none. A reminder that is no
  /// longer in that list is skipped, never followed elsewhere.
  Future<void> write(String listId, List<ReminderWrite> writes);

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
  Future<List<AppleReminder>?> reminders(String listId) async {
    final rows = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'reminders',
      {'list': listId},
    );
    if (rows == null) return null;
    return [for (final row in rows) reminderFromMap(row)];
  }

  @visibleForTesting
  static AppleReminder reminderFromMap(Map<Object?, Object?> map) {
    DateTime? time(String key) => switch (map[key]) {
      final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
      _ => null,
    };
    final id = map['id']! as String;
    final created = time('created') ?? DateTime.fromMillisecondsSinceEpoch(0);
    return AppleReminder(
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
    );
  }

  @override
  Future<void> write(String listId, List<ReminderWrite> writes) =>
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
  Future<List<AppleReminder>?> reminders(String listId) async => null;

  @override
  Future<void> write(String listId, List<ReminderWrite> writes) async {}

  @override
  Future<void> deleteListIfEmpty(String listId) async {}
}

/// Whether this build runs where Reminders exist: iPhone, iPad and Mac.
bool get appleRemindersPlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);
