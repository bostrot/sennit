import 'package:clock/clock.dart';
import 'package:collection/collection.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/weft_mcp.dart';

import '../schedule/scheduled_actions.dart';
import '../schedule/when.dart';
import 'companion_outbox.dart';
import 'companion_tools.dart';

/// A broadcast list as the tools see it: who on it can be written to now, and
/// how many cannot.
typedef OutgoingList = ({
  String id,
  String name,
  List<OutgoingPerson> people,
  int leftOut,
});

/// How much one asker did without a yes, and how many cards it put up: over
/// one answer of the companion, or for another program, which has no answers,
/// over [kOutgoingWindow].
class OutgoingAllowance {
  int sent = 0;
  int cards = 0;
  DateTime? _since;

  /// Starts over once [window] has passed.
  void renew(Duration window) {
    final now = clock.now();
    if (_since case final since? when now.difference(since) < window) return;
    _since = now;
    sent = 0;
    cards = 0;
  }
}

/// What counts as "one answer" for a program that is not in the chat.
const Duration kOutgoingWindow = Duration(minutes: 5);

/// How long the same message to the same people counts as the same call made
/// twice, and not as something to say again.
const Duration kOutgoingRepeat = Duration(minutes: 2);

/// The most cards that wait for the user at once.
const int kOutgoingMaxWaiting = 20;

/// Writing to people for an AI or a program: the one implementation behind
/// the tools `send_message`, `schedule_message`, `change_scheduled_message`,
/// `cancel_scheduled_message`, `list_scheduled_messages` and
/// `list_broadcast_lists`, in the companion's chat and in the MCP server.
///
/// It finds out who and when, refuses what is unclear, and asks
/// [companionToolAsks] whether the user has to say yes. Then it hands a card
/// to the [CompanionOutbox]. The yes itself comes from a tap on that card
/// and from nowhere else: no argument stands for it.
class OutgoingTools implements WeftMcpOutgoing {
  OutgoingTools({
    required CompanionOutbox outbox,
    required CompanionToolSettings Function() settings,
    required List<Chat> Function() chats,
    required List<OutgoingList> Function() lists,
    required ScheduledOutbox Function() scheduled,
    required OutgoingAllowance Function(McpApiKey caller) allowance,
    Duration? window,
    WallClock wallClock = WallClock.device,
    bool Function(McpApiKey caller)? sendsUnasked,
    bool programs = false,
  }) : _outbox = outbox,
       _settings = settings,
       _chats = chats,
       _lists = lists,
       _scheduled = scheduled,
       _allowance = allowance,
       _window = window,
       _wallClock = wallClock,
       _sendsUnasked = sendsUnasked,
       _programs = programs;

  final CompanionOutbox _outbox;
  final CompanionToolSettings Function() _settings;

  /// The chats that may be written to.
  final List<Chat> Function() _chats;
  final List<OutgoingList> Function() _lists;
  final ScheduledOutbox Function() _scheduled;
  final OutgoingAllowance Function(McpApiKey caller) _allowance;
  final Duration? _window;
  final WallClock _wallClock;

  /// Keys that may use `send_message` for one chat as they always have.
  final bool Function(McpApiKey caller)? _sendsUnasked;

  /// Whether the callers are other programs, named by their keys on the card.
  final bool _programs;

  String? _client(McpApiKey caller) =>
      _programs ? companionVisibleText(caller.label) : null;
  String? _clientId(McpApiKey caller) => _programs ? caller.id : null;

  static const _refused = McpOutgoingResult.refused;

  @override
  Future<McpOutgoingResult> send(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final (body, wrong) = _body(args);
    if (wrong != null) return wrong;
    // Small models mix the two up, and "tomorrow" must not become "now".
    if (['day', 'time', 'in_minutes'].any((k) => _text(args, k).isNotEmpty)) {
      return _refused(
        'send_message sends right now. Nothing was sent. For another time '
        'call schedule_message.',
      );
    }
    final to = _to(caller, args);
    if (to.problem case final problem?) return problem;
    return _ask(
      caller,
      _card(caller, to, action: CompanionCardAction.send),
      body!,
      unasked: to.list == null && (_sendsUnasked?.call(caller) ?? false),
    );
  }

  @override
  Future<McpOutgoingResult> schedule(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final (body, wrong) = _body(args);
    if (wrong != null) return wrong;
    final to = _to(caller, args);
    if (to.problem case final problem?) return problem;
    final when = _when(args);
    final due = when.moment;
    if (due == null) return _refused('Nothing was scheduled. ${when.problem}');
    return _ask(
      caller,
      _card(caller, to, action: CompanionCardAction.schedule, dueAt: due),
      body!,
    );
  }

  @override
  Future<McpOutgoingResult> changeScheduled(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final (:message, :problem) = _which(caller, args);
    if (message == null) return problem!;
    if (message.done.isNotEmpty) {
      return _refused(
        'It already went to some of the people. Nothing was changed. The user '
        'can see it in Sennit under "Scheduled".',
      );
    }
    final newText = args.containsKey('body');
    final newPeople = [
      'chat_id',
      'recipient',
      'broadcast_list',
      'network',
    ].any((key) => _text(args, key).isNotEmpty);
    final newTime = ['day', 'time', 'in_minutes'].any(args.containsKey);
    if (!newText && !newPeople && !newTime) {
      return _refused('Nothing to change was given. Ask the user what.');
    }

    var body = message.body;
    if (newText) {
      final (text, wrong) = _body(args);
      if (wrong != null) return wrong;
      body = text!;
    }

    var due = message.dueAt.toUtc();
    if (newTime) {
      final when = _when(args, fallback: due);
      if (when.moment == null) {
        return _refused('Nothing was changed. ${when.problem}');
      }
      due = when.moment!;
    } else if (!due.isAfter(clock.now())) {
      return _refused(
        'Its time has passed. Nothing was changed. Ask the user for a new '
        'time.',
      );
    }

    final _Recipients to;
    if (newPeople) {
      final onlyNetwork = !args.keys.any(
        const {'chat_id', 'recipient', 'broadcast_list'}.contains,
      );
      to = _to(caller, {
        ...args,
        if (onlyNetwork && !message.isBroadcast) 'chat_id': message.chatId,
      });
      if (to.problem case final problem?) return problem;
    } else {
      final chats = _chats();
      final people = [
        for (final person in message.everyone)
          if (person.resolve(chats) case (:final chat, :final via))
            ?OutgoingPerson.of(chat, network: via),
      ];
      if (people.length != message.everyone.length) {
        return _refused(
          'Somebody it goes to cannot be written to any more. Nothing was '
          'changed. The user can see it in Sennit under "Scheduled".',
        );
      }
      to = message.isBroadcast
          ? (
              person: null,
              list: (
                id: '',
                name: message.chatTitle,
                people: people,
                leftOut: 0,
              ),
              problem: null,
            )
          : (person: people.single, list: null, problem: null);
    }
    return _ask(
      caller,
      _card(
        caller,
        to,
        action: CompanionCardAction.change,
        dueAt: due,
        scheduledId: message.id,
        before: CompanionCardBefore(
          title: companionVisibleText(message.chatTitle),
          text: message.body,
          dueAt: message.dueAt.toUtc(),
        ),
      ),
      body,
    );
  }

  @override
  Future<McpOutgoingResult> cancelScheduled(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final (:message, :problem) = _which(caller, args);
    if (message == null) return problem!;
    final Iterable<OutgoingPerson> everyone = message.everyone;
    return _ask(
      caller,
      message.isBroadcast
          ? CompanionSendCard.toMany(
              message.people,
              title: companionVisibleText(message.chatTitle),
              action: CompanionCardAction.cancel,
              dueAt: message.dueAt.toUtc(),
              scheduledId: message.id,
              client: _client(caller),
              clientId: _clientId(caller),
            )
          : CompanionSendCard.to(
              everyone.single,
              action: CompanionCardAction.cancel,
              dueAt: message.dueAt.toUtc(),
              scheduledId: message.id,
              client: _client(caller),
              clientId: _clientId(caller),
            ),
      message.body,
    );
  }

  @override
  Future<McpOutgoingResult> listScheduled(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final client = _clientId(caller);
    final since = clock.now().subtract(const Duration(days: 1));
    return McpOutgoingResult(
      McpOutgoingStatus.listed,
      'These go out only while Sennit is open; one whose time comes while it '
      'is closed goes out when it is next opened.',
      {
        'scheduled': [
          for (final message
              in _visible()..sort((a, b) => a.dueAtMs - b.dueAtMs))
            {
              'scheduled_id': message.id,
              if (message.isBroadcast) ...{
                'broadcast_list': message.chatTitle,
                'people': [for (final p in message.people) p.name],
              } else
                'recipient': message.chatTitle,
              'body': message.body,
              'time': _said(message.dueAt),
              if (message.stuck)
                'problem': message.unsure
                    ? 'It may not have gone out. The user has to look.'
                    : 'It could not be sent. The user has to look.',
            },
        ],
        'asked_for': [
          for (final entry in _outbox.cards)
            if (entry.card.clientId == client && entry.at.isAfter(since))
              if (_answer(entry.card.status) case final answer?)
                {
                  'request_id': entry.id,
                  'action': entry.card.action.name,
                  'to': entry.card.title,
                  'body': entry.text,
                  if (entry.card.dueAt case final due?) 'time': _said(due),
                  'status': answer,
                },
        ],
      },
    );
  }

  static String? _answer(CompanionCardStatus status) => switch (status) {
    CompanionCardStatus.pending => 'waiting_for_user',
    CompanionCardStatus.cancelled => 'refused_by_user',
    CompanionCardStatus.failed => 'failed',
    CompanionCardStatus.sent => 'sent',
    CompanionCardStatus.scheduled => 'scheduled',
    CompanionCardStatus.unscheduled => 'cancelled',
    CompanionCardStatus.sending => 'being_sent',
    CompanionCardStatus.deleted => null,
  };

  @override
  Future<McpOutgoingResult> listBroadcastLists(
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    final query = _text(args, 'query').toLowerCase();
    return McpOutgoingResult(
      McpOutgoingStatus.listed,
      'Each person on a list gets their own private message.',
      {
        'broadcast_lists': [
          for (final list in _lists())
            if (list.name.toLowerCase().contains(query))
              {
                'id': list.id,
                'name': list.name,
                'count': list.people.length,
                'people': [for (final p in list.people) p.name],
                if (list.leftOut > 0) 'cannot_be_reached': list.leftOut,
              },
        ],
      },
    );
  }

  // ---- asking ---------------------------------------------------------------

  Future<McpOutgoingResult> _ask(
    McpApiKey caller,
    CompanionSendCard card,
    String body, {
    bool unasked = false,
  }) async {
    final allowance = _allowance(caller);
    if (_window case final window?) allowance.renew(window);
    if (_repeated(card, body) case final repeated?) return repeated;
    final settings = _settings();
    final cancels = card.action == CompanionCardAction.cancel;
    final count = cancels ? 0 : card.everyone.length;
    final overLimit =
        count > 0 &&
        (allowance.sent + count > kCompanionSendsPerAnswer ||
            _outbox.sentLastHour + count > kCompanionSendsPerHour);
    bool asks({bool limit = false}) => companionToolAsks(
      mode: settings.mode,
      use: CompanionToolUse.send,
      trustedChat: card.everyone.every(
        (p) => settings.trusts(p.chatId, p.roomId),
      ),
      limitReached: limit,
    );

    if (unasked || !asks(limit: overLimit)) {
      if (!unasked) allowance.sent += count;
      final done = await _outbox.doNow(card, body, counted: !unasked);
      return _done(done);
    }
    final waiting = _outbox.cards
        .where((c) => c.card.status == CompanionCardStatus.pending)
        .length;
    if (allowance.cards >= kCompanionCardsPerAnswer ||
        waiting >= kOutgoingMaxWaiting) {
      return _refused(
        'Too many requests at once. This one was not shown to the user and '
        'nothing was done. Tell the user.',
      );
    }
    allowance.cards++;
    // Only the limit is why it asks when it would not have otherwise.
    final id = _outbox.propose(
      card.copyWith(overLimit: overLimit && !asks()),
      body,
    );
    final what = switch (card.action) {
      CompanionCardAction.send => 'NOT sent',
      CompanionCardAction.schedule => 'NOT scheduled',
      CompanionCardAction.change => 'NOT changed',
      CompanionCardAction.cancel => 'NOT cancelled, it still goes out',
    };
    return McpOutgoingResult(
      McpOutgoingStatus.waitingForUser,
      'The message was $what. The user now sees it in Sennit with a button, '
      'and only they can say yes there. Do not ask for it again.'
      '${_timeNote(card)}',
      {
        'request_id': id,
        if (card.dueAt case final due? when !cancels) 'time': _said(due),
      },
    );
  }

  McpOutgoingResult _done(CompanionSendCard card) {
    if (card.status == CompanionCardStatus.failed ||
        card.status == CompanionCardStatus.pending) {
      return _refused(switch (card.action) {
        CompanionCardAction.send when card.isBroadcast =>
          'It could not be sent to everybody. The user sees that in Sennit. '
              'Do not send it again.',
        CompanionCardAction.send =>
          'The message could not be sent. The user sees that in Sennit. Do '
              'not send it again.',
        _ =>
          'That did not work, nothing was changed. The user sees that in '
              'Sennit.',
      });
    }
    final data = {
      'scheduled_id': ?card.scheduledId,
      if (card.dueAt case final due?) 'time': _said(due),
    };
    return switch (card.action) {
      CompanionCardAction.send => const McpOutgoingResult(
        McpOutgoingStatus.sent,
        'The message was sent, and the user sees it in Sennit.',
      ),
      CompanionCardAction.schedule => McpOutgoingResult(
        McpOutgoingStatus.scheduled,
        'The message was scheduled, and the user sees it in Sennit.'
        '${_timeNote(card)}',
        data,
      ),
      CompanionCardAction.change => McpOutgoingResult(
        McpOutgoingStatus.changed,
        'The scheduled message was changed, and the user sees it in Sennit.'
        '${_timeNote(card)}',
        data,
      ),
      CompanionCardAction.cancel => McpOutgoingResult(
        McpOutgoingStatus.cancelled,
        'The scheduled message was cancelled. It will not be sent.',
        {'scheduled_id': ?card.scheduledId},
      ),
    };
  }

  /// What the user has to know about a message for later.
  String _timeNote(CompanionSendCard card) {
    final due = card.dueAt;
    if (due == null || card.action == CompanionCardAction.cancel) return '';
    return ' Its time is ${_said(due)}; tell the user exactly this time. It '
        'goes out only while Sennit is open, otherwise when it is next '
        'opened.';
  }

  String _said(DateTime moment) => spokenMoment(_wallClock.read(moment));

  /// The answer to a call that was made already: by a model that repeats
  /// itself, or a program that tries again after a timeout.
  McpOutgoingResult? _repeated(CompanionSendCard card, String body) {
    final since = clock.now().subtract(kOutgoingRepeat);
    for (final entry in _outbox.cards.reversed) {
      if (entry.text != body || !entry.card.sameAs(card)) continue;
      switch (entry.card.status) {
        case CompanionCardStatus.pending:
          return McpOutgoingResult(
            McpOutgoingStatus.waitingForUser,
            'The user already has exactly this in Sennit, and only they can '
            'say yes there. It was not added again.',
            {'request_id': entry.id},
          );
        case CompanionCardStatus.sending || CompanionCardStatus.sent
            when (entry.card.doneAt ?? entry.at).isAfter(since):
          return const McpOutgoingResult(
            McpOutgoingStatus.sent,
            'Exactly this went out a moment ago. It was not sent again.',
          );
        case _:
      }
    }
    if (card.action != CompanionCardAction.schedule) return null;
    final keys = {for (final p in card.everyone) p.key};
    for (final message in _scheduled().messages) {
      if (message.body == body &&
          message.dueAt.isAtSameMomentAs(card.dueAt!) &&
          const SetEquality<String>().equals({
            for (final p in message.everyone) p.key,
          }, keys)) {
        return McpOutgoingResult(
          McpOutgoingStatus.scheduled,
          'Exactly this is scheduled already. It was not added again.',
          {'scheduled_id': message.id, 'time': _said(message.dueAt)},
        );
      }
    }
    return null;
  }

  CompanionSendCard _card(
    McpApiKey caller,
    _Recipients to, {
    required CompanionCardAction action,
    DateTime? dueAt,
    String? scheduledId,
    CompanionCardBefore? before,
  }) {
    final client = _client(caller);
    final clientId = _clientId(caller);
    final list = to.list;
    return list == null
        ? CompanionSendCard.to(
            to.person!,
            action: action,
            dueAt: dueAt,
            scheduledId: scheduledId,
            before: before,
            client: client,
            clientId: clientId,
          )
        : CompanionSendCard.toMany(
            [
              for (final p in list.people)
                OutgoingPerson(
                  chatId: p.chatId,
                  roomId: p.roomId,
                  network: p.network,
                  name: companionVisibleText(p.name),
                ),
            ],
            title: companionVisibleText(list.name),
            leftOut: list.leftOut,
            action: action,
            dueAt: dueAt,
            scheduledId: scheduledId,
            before: before,
            client: client,
            clientId: clientId,
          );
  }

  // ---- understanding --------------------------------------------------------

  static String _text(Map<String, Object?> args, String key) =>
      switch (args[key]) {
        final String text => text.trim(),
        final num number => '$number',
        _ => '',
      };

  (String?, McpOutgoingResult?) _body(Map<String, Object?> args) {
    final body = companionVisibleText(_text(args, 'body'));
    if (body.isEmpty) {
      return (null, _refused('The message is empty. Nothing was done.'));
    }
    if (body.length > kCompanionMaxSendChars) {
      return (
        null,
        _refused(
          'The message is longer than $kCompanionMaxSendChars characters. '
          'Nothing was done.',
        ),
      );
    }
    return (body, null);
  }

  ResolvedMoment _when(Map<String, Object?> args, {DateTime? fallback}) {
    final minutes = args['in_minutes'];
    return resolveMoment(
      day: _text(args, 'day'),
      time: _text(args, 'time'),
      inMinutes: switch (minutes) {
        null || '' => null,
        final num n => n.round(),
        final other => int.tryParse('$other') ?? 0,
      },
      timeZone: _text(args, 'time_zone'),
      now: clock.now(),
      clock: _wallClock,
      fallback: fallback,
    );
  }

  _Recipients _to(McpApiKey caller, Map<String, Object?> args) {
    _Recipients no(String problem, [Map<String, Object?> data = const {}]) =>
        (person: null, list: null, problem: _refused(problem, data));

    final chatId = _text(args, 'chat_id');
    final recipient = _text(args, 'recipient');
    final listName = _text(args, 'broadcast_list');
    if (listName.isNotEmpty) {
      if (chatId.isNotEmpty || recipient.isNotEmpty) {
        return no(
          'Both a broadcast list and a person were given. Nothing was done. '
          'Ask the user which one they mean.',
        );
      }
      final (list, names) = _pick(
        _lists(),
        listName,
        id: (l) => l.id,
        name: (l) => l.name,
      );
      if (list == null) {
        return names.isEmpty
            ? no(
                'There is no broadcast list of that name. Nothing was done. '
                'Ask the user which one they mean.',
              )
            : no(
                '${names.length} broadcast lists match that name. Nothing was '
                'done. Ask the user which one they mean.',
                {
                  if (caller.allows(McpScope.read))
                    'broadcast_lists': [
                      for (final l in names.take(10))
                        {'id': l.id, 'name': l.name},
                    ],
                },
              );
      }
      if (list.people.isEmpty) {
        return no(
          'Nobody on that list can be written to. Nothing was done. Tell the '
          'user.',
        );
      }
      return (person: null, list: list, problem: null);
    }

    const nobody =
        'There is no such chat. Nothing was done. Ask the user who they '
        'mean.';
    final wanted = chatId.isNotEmpty ? chatId : recipient;
    if (wanted.isEmpty) return no(nobody);
    final (chat, others) = _pick(
      _chats(),
      wanted,
      id: (c) => c.id,
      name: (c) => c.title,
      // An id that is none is no reason to look for something like it.
      partly: chatId.isEmpty,
    );
    if (chat == null) {
      if (others.isEmpty) return no(nobody);
      return no(
        '${others.length} chats match that name. Nothing was done. Ask the '
        'user which one they mean.',
        {
          // Which chats there are is only for one that may read them.
          if (caller.allows(McpScope.read))
            'chats': [
              for (final c in others.take(10))
                {
                  'chat_id': c.id,
                  'title': c.title,
                  'networks': [for (final n in c.networks) n.id],
                },
            ],
        },
      );
    }
    final network = _text(args, 'network');
    final person = OutgoingPerson.of(
      chat,
      network: network.isEmpty ? null : ChatNetwork.fromId(network),
    );
    if (person == null) {
      return no(
        'This chat is not on that network. Nothing was done. Leave "network" '
        'out unless the user named one.',
      );
    }
    return (person: person, list: null, problem: null);
  }

  /// The one of [all] meant by [text]: by its id, by its name, or, [partly],
  /// by a part of its name. Nobody is guessed: with several, those are
  /// returned instead.
  static (T?, List<T>) _pick<T>(
    List<T> all,
    String text, {
    required String Function(T) id,
    required String Function(T) name,
    bool partly = true,
  }) {
    for (final one in all) {
      if (id(one) == text) return (one, const []);
    }
    // Small models write "anna_berg" for "Anna Berg".
    String plain(String s) =>
        s.toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');
    final wanted = plain(text);
    if (wanted.isEmpty) return (null, const []);
    var found = [
      for (final one in all)
        if (plain(name(one)) == wanted) one,
    ];
    if (found.isEmpty && partly) {
      found = [
        for (final one in all)
          if (plain(name(one)).contains(wanted)) one,
      ];
    }
    return found.length == 1 ? (found.single, const []) : (null, found);
  }

  /// The scheduled messages this caller may know of: every person they go to
  /// is one it may write to.
  List<ScheduledMessage> _visible() {
    final chats = _chats();
    return [
      for (final message in _scheduled().messages)
        if (message.everyone.every((p) => p.resolve(chats) != null)) message,
    ];
  }

  ({ScheduledMessage? message, McpOutgoingResult? problem}) _which(
    McpApiKey caller,
    Map<String, Object?> args,
  ) {
    final (message, several) = _pick(
      _visible(),
      _text(args, 'scheduled_id'),
      id: (m) => m.id,
      name: (m) => m.chatTitle,
    );
    if (message != null) return (message: message, problem: null);
    return (
      message: null,
      problem: several.isEmpty
          ? _refused(
              'There is no such scheduled message; it may have gone out '
              'already. Nothing was done. Look with list_scheduled_messages, '
              'or ask the user which one they mean.',
            )
          : _refused(
              '${several.length} scheduled messages match. Nothing was done. '
              'Ask the user which one they mean.',
              {
                if (caller.allows(McpScope.read))
                  'scheduled': [
                    for (final m in several.take(10))
                      {
                        'scheduled_id': m.id,
                        'to': m.chatTitle,
                        'body': m.body,
                        'time': _said(m.dueAt),
                      },
                  ],
              },
            ),
    );
  }
}

typedef _Recipients = ({
  OutgoingPerson? person,
  OutgoingList? list,
  McpOutgoingResult? problem,
});
