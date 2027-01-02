import 'dart:async';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../data/name_merges.dart';
import '../services/contacts/separated_chats.dart';
import '../services/schedule/scheduled_actions.dart';
import 'outgoing_delivery.dart';
import 'outgoing_notices.dart';
import 'providers.dart';
import 'stores.dart';

/// Where the messages to send later are stored. On this device only: it does
/// not sync and is not given to Sennit Web, or two of them would send.
const String kScheduleOutboxKey = 'schedule.outbox';

/// Which device [kScheduleOutboxKey] is of. Not in a backup, while the
/// outbox carries the same value: one from another device is recognised.
const String kScheduleDeviceKey = 'schedule.device';

/// How long a message that is due waits for its chat to turn up before it is
/// given up: right after the start the chats are not all there yet.
const Duration kScheduleChatWait = Duration(minutes: 5);

/// Sends messages at the time the user chose.
///
/// Honest about its shape: the sends happen when Weft is *running* — the
/// queue is persisted, checked every half minute in the foreground and on
/// every startup, and anything that came due while the app was dead goes out
/// the moment it opens. What this is not is an OS-level background job; a
/// message that must leave at 09:00 sharp from a phone that stays off all
/// morning will leave at open.
///
/// **Nothing goes out twice.** Before a copy leaves, that is stored; found
/// again after a crash, or failed, it waits for the user instead of being
/// tried again. (Offline is not a failure: the message is then in the chat's
/// own send queue, which carries on with it.) The list is this device's
/// alone, and one that arrives in a backup does not send.
class MessageScheduler extends Notifier<List<ScheduledMessage>>
    implements ScheduledOutbox {
  Timer? _ticker;

  /// Messages being sent right now.
  final Set<String> _running = {};

  /// Since when a due message has been waiting for its chat.
  final Map<String, DateTime> _missing = {};

  /// True under `flutter test`, where a live ticker is poison: the a11y
  /// harness holds its provider container past the widget tree's disposal, so
  /// a timer started here is still pending when the framework's end-of-test
  /// invariant runs — and every test pumping the inbox fails on it.
  ///
  /// Read off the binding's runtime type rather than a `FLUTTER_TEST` define,
  /// which this workspace's test compilation demonstrably does not carry.
  static bool get _underTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  @override
  List<ScheduledMessage> build() {
    if (!_underTest) {
      _ticker?.cancel();
      _ticker = Timer.periodic(const Duration(seconds: 30), (_) => tick());
      // Startup flush: whatever came due while the app was closed.
      final kick = Timer(const Duration(seconds: 3), tick);
      ref.onDispose(() {
        _ticker?.cancel();
        kick.cancel();
      });
    }

    ref.listen(settingsRevisionProvider, (_, _) => _holdSeparated());

    final settings = storesOrNull(ref)?.settings;
    final json = settings?.getJson(kScheduleOutboxKey);
    final list = json?['pending'];
    if (list is! List) return const [];
    final owner = json?['device'];
    // Without an owner it is from before there was one, and this device's.
    final foreign =
        owner is String && owner != settings?.getString(kScheduleDeviceKey);
    return [
      for (final entry in list)
        ?ScheduledMessage.fromJson(entry)?.reopened(foreign: foreign),
    ];
  }

  /// Each message as it was before it was held back, and since.
  final Map<String, (ScheduledMessage, ScheduledMessage)> _heldBack = {};

  /// Lets go what was held back from [rooms], unless the user has seen to it.
  void _release(Set<String> rooms) {
    final now = clock.now();
    bool goes(ScheduledMessage before) => before.waiting.any(
      (p) =>
          rooms.contains(p.key) ||
          before.dueAt.isAfter(now) &&
              rooms.contains('${SeparatedChats.notYetDue}${p.key}'),
    );
    state = [
      for (final m in state)
        switch (_heldBack[m.id]) {
          (final before, final since)
              when identical(m, since) && goes(before) =>
            before,
          _ => m,
        },
    ];
    _persist();
  }

  /// Holds back what was meant for a contact and would now go to a chat that
  /// was taken out of it, and says so once.
  void _holdSeparated() {
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return;
    final chats = SeparatedChats(settings);
    if (chats.released case final released when released.isNotEmpty) {
      _release(released);
      chats.released = const {};
    }
    final rooms = chats.held;
    if (rooms.isEmpty) return;
    final next = [for (final m in state) m.heldBackFrom(rooms)];
    final holds = !listEquals(next, state);
    if (holds) {
      for (final (i, m) in state.indexed) {
        if (!identical(m, next[i])) _heldBack[m.id] = (m, next[i]);
      }
      state = next;
      _persist();
    }
    chats.held = const {};
    if (holds) unawaited(ref.read(outgoingNoticesProvider).notSent());
  }

  @override
  List<ScheduledMessage> get messages => state;

  ScheduledMessage? _find(String id) {
    for (final message in state) {
      if (message.id == id) return message;
    }
    return null;
  }

  @override
  void schedule(ScheduledMessage message) {
    // What was held back is what was there before.
    _holdSeparated();
    if (_find(message.id) != null) return;
    state = [...state, message];
    _persist();
  }

  @override
  bool cancel(String id) {
    final message = _find(id);
    if (message == null) return false;
    // The last one of it is on its way: nothing can hold that back.
    if (_running.contains(id) &&
        message.waiting.every((p) => p.key == message.sending)) {
      return false;
    }
    _remove(id);
    return true;
  }

  void _remove(String id) {
    state = [
      for (final m in state)
        if (m.id != id) m,
    ];
    _persist();
  }

  @override
  bool replace(ScheduledMessage message) {
    if (_running.contains(message.id) || _find(message.id) == null) {
      return false;
    }
    _missing.remove(message.id);
    _put(message);
    return true;
  }

  /// The user gave the message with [id] other words or another time. Taken
  /// from the message as it is now: part of it may have gone out while they
  /// were at it. False when it is gone or on its way.
  bool edit(String id, {String? body, DateTime? dueAt}) {
    final message = _find(id);
    return message != null &&
        replace(message.copyWith(body: body, dueAt: dueAt));
  }

  /// Sends what is left of the message with [id] now: the user tapped it.
  Future<void> sendAgain(String id) async {
    if (edit(id, dueAt: clock.now())) await tick();
  }

  /// The chats the message with [id] was for when it was for [key]: those of
  /// the contact that came apart.
  List<Chat> choicesFor(String id, String key) {
    final person = _find(id)?.everyone.where((p) => p.key == key).firstOrNull;
    final settings = storesOrNull(ref)?.settings;
    if (person == null || settings == null) return const [];
    final rooms = {
      ...?SeparatedChats(settings).former[person.chatId],
      person.key,
    };
    return [
      for (final chat in ref.read(chatsProvider).value ?? const <Chat>[])
        // With two chats left the contact still has the id it was for.
        if (chat.id == person.chatId || chat.roomIds.any(rooms.contains)) chat,
    ];
  }

  /// The user said that [chat] gets what was held back from [key]: at its
  /// time, or now where that is over.
  Future<void> sendTo(String id, String key, Chat chat) async {
    final message = _find(id);
    final own = chat.sources.where((s) => s.roomId == key).firstOrNull;
    final person =
        OutgoingPerson.of(chat, network: own?.network) ??
        OutgoingPerson.of(chat);
    if (message == null || person == null) return;
    if (replace(message.givenTo(key, person))) await tick();
  }

  /// Whether nobody knows who of those in the merged chat [person] was of is
  /// the contact now.
  bool _isOpen(OutgoingPerson person) {
    if (person.chatId == person.key) return false;
    final repository = ref.read(chatRepositoryProvider);
    if (repository is! SeparationAnswerer) return false;
    final chat = repository.chatForRoom(person.chatId);
    return chat == null || !chat.roomIds.contains(person.key);
  }

  void _put(ScheduledMessage message) {
    state = [for (final m in state) m.id == message.id ? message : m];
    _persist();
  }

  /// Sends what is due. Called by the timer.
  Future<void> tick() async {
    if (!ref.mounted) return;
    _holdSeparated();
    final now = clock.now();
    final due = [
      for (final m in state)
        if (!m.dueAt.isAfter(now) &&
            m.waiting.isNotEmpty &&
            !_running.contains(m.id))
          m.id,
    ];
    if (due.isEmpty) return;
    // Held while it sends: nobody may be looking at the inbox.
    final chats = ref.listen(chatsProvider, (_, _) {});
    // All of them at once, so the next tick does not start one that waits.
    _running.addAll(due);
    try {
      for (final id in due) {
        await _send(id);
        _running.remove(id);
        if (!ref.mounted) return;
      }
    } finally {
      _running.removeAll(due);
      if (ref.mounted) chats.close();
    }
  }

  Future<void> _send(String id) async {
    final message = _find(id);
    if (message == null) return;
    final chats = ref.read(chatsProvider).value ?? const <Chat>[];
    final now = clock.now();
    if (message.waiting.any((p) => p.resolve(chats) == null) &&
        now.difference(_missing[id] ??= now) < kScheduleChatWait) {
      return;
    }
    _missing.remove(id);

    await deliverToPeople(
      ref,
      id: id,
      people: message.waiting,
      text: message.body,
      broadcast: message.isBroadcast,
      listName: message.chatTitle,
      already: {
        for (final person in message.everyone)
          if (message.done.contains(person.key)) person: true,
      },
      before: (person) {
        // Cancelled while the ones before were being sent.
        if (ref.mounted) _holdSeparated();
        final still = ref.mounted ? _find(id) : null;
        if (still == null || still.failed.contains(person.key)) return false;
        if (_isOpen(person)) {
          _put(still.heldBackFrom({person.key}));
          return false;
        }
        _put(still.leavingFor(person.key));
        return true;
      },
      after: (person, {required sent}) {
        final still = ref.mounted ? _find(id) : null;
        if (still != null) _put(still.settled(person.key, sent: sent));
      },
    );
    if (!ref.mounted) return;
    final after = _find(id);
    if (after == null) return;
    if (after.failed.isEmpty) {
      _remove(id);
    } else {
      unawaited(ref.read(outgoingNoticesProvider).notSent());
    }
  }

  void _persist() {
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return;
    var device = settings.getString(kScheduleDeviceKey);
    if (device == null) {
      final random = Random.secure();
      device = [
        for (var i = 0; i < 4; i++)
          random.nextInt(0x10000).toRadixString(16).padLeft(4, '0'),
      ].join();
      settings.setString(kScheduleDeviceKey, device);
    }
    settings.setJson(kScheduleOutboxKey, {
      'device': device,
      'pending': [for (final m in state) m.toJson()],
    });
  }
}

final messageSchedulerProvider =
    NotifierProvider<MessageScheduler, List<ScheduledMessage>>(
      MessageScheduler.new,
    );
