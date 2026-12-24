import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/weft_mcp.dart';
import 'package:weft_store/weft_store.dart';

import '../schedule/scheduled_actions.dart';
import 'companion_tools.dart';

/// Networks where a sent message can only be deleted for oneself, or not at
/// all: the card offers no delete there.
const Set<ChatNetwork> kCompanionNoUnsend = {
  ChatNetwork.sms,
  ChatNetwork.gmessages,
  ChatNetwork.email,
  ChatNetwork.twitter,
  ChatNetwork.kleinanzeigen,
  ChatNetwork.unknown,
};

/// Deletes the message [text] sent to [roomId] of [chatId] around [at], for
/// everyone. False when it was not found.
typedef CompanionUnsend =
    Future<bool> Function({
      required String chatId,
      required String roomId,
      required String text,
      required DateTime at,
    });

/// Sends [text] to each of [people] in their own chat and returns the keys of
/// those it did not go to.
typedef CompanionBroadcast =
    Future<Set<String>> Function({
      required String id,
      required String listName,
      required List<OutgoingPerson> people,
      required String text,
    });

/// Everything an AI or another program writes to somebody passes through
/// here, as a card: messages to send now, and what is put on, changed on or
/// taken off the list of scheduled ones.
///
/// Two ways out: [confirm], which only the card's button calls, and
/// [doNow], which the tools call when the user's mode lets it go without
/// asking. One message now goes through the MCP registry's `send_message`,
/// so the scope check, the rate limit and the log are the server's; one to a
/// broadcast list and one for later go the way they go when made by hand.
class CompanionOutbox {
  CompanionOutbox({
    required CompanionCardShelf Function() shelf,
    required WeftToolRegistry registry,
    required bool Function() enabled,
    required List<Chat> Function() writableChats,
    required ScheduledOutbox Function() scheduled,
    required CompanionBroadcast broadcast,
    required CompanionUnsend unsend,
    SettingsStore? store,
  }) : _shelf = shelf,
       _registry = registry,
       _enabled = enabled,
       _writableChats = writableChats,
       _scheduled = scheduled,
       _broadcast = broadcast,
       _unsend = unsend,
       _store = store;

  /// Asked for when it is needed: the service's own answers end up here.
  final CompanionCardShelf Function() _shelf;
  final WeftToolRegistry _registry;

  /// Whether whoever made the cards may still write to people.
  final bool Function() _enabled;
  final List<Chat> Function() _writableChats;
  final ScheduledOutbox Function() _scheduled;
  final CompanionBroadcast _broadcast;
  final CompanionUnsend _unsend;
  final SettingsStore? _store;

  static final McpApiKey _key = McpApiKey.inProcess(
    id: 'companion',
    scopes: const {McpScope.send},
  );

  /// Every card there is, oldest first.
  List<({String id, String text, DateTime at, CompanionSendCard card})>
  get cards => _shelf().cards;

  /// How many people got something without asking in the last hour, from the
  /// companion and from other programs together.
  int get sentLastHour => _recentSends().length;

  List<int> _recentSends() {
    final since = clock.now().subtract(const Duration(hours: 1));
    final sent = _store?.getJson(kCompanionToolSendsKey)?['at'];
    return [
      if (sent is List)
        for (final at in sent)
          if (at is int && at > since.millisecondsSinceEpoch) at,
    ];
  }

  /// Puts a card in front of the user and returns its id; nothing else
  /// happens.
  String propose(CompanionSendCard card, String text) =>
      _shelf().addCard(card, text);

  /// Does what [card] says without asking, and shows it. Everybody it goes
  /// to is counted before, so one that hangs cannot be repeated past the
  /// limit; with [counted] false it is outside the limits. Returns the card as
  /// it is afterwards.
  Future<CompanionSendCard> doNow(
    CompanionSendCard card,
    String text, {
    bool counted = true,
  }) async {
    if (counted && card.action != CompanionCardAction.cancel) {
      final now = clock.now().millisecondsSinceEpoch;
      _store?.setJson(kCompanionToolSendsKey, {
        'at': [
          ..._recentSends(),
          for (var i = 0; i < card.everyone.length; i++) now,
        ],
      });
    }
    final id = _shelf().addCard(card.copyWith(auto: true), text);
    await _act(id);
    return _find(id)?.card ?? card;
  }

  /// The user tapped the button on the card with [id].
  Future<bool> confirm(String id) => _act(id);

  /// The user tapped Cancel.
  void cancel(String id) => _pending(id, (card) {
    _shelf().updateCard(
      id,
      card.copyWith(status: CompanionCardStatus.cancelled),
    );
  });

  /// The user changed the words. Nothing is sent.
  void edit(String id, String text) => _pending(id, (card) {
    final next = text.trim();
    if (next.isNotEmpty && card.action != CompanionCardAction.cancel) {
      _shelf().updateCard(id, card, text: next);
    }
  });

  /// The user picked another time. Nothing is scheduled.
  void retime(String id, DateTime dueAt) => _pending(id, (card) {
    if (card.dueAt != null && card.action != CompanionCardAction.cancel) {
      _shelf().updateCard(id, card.copyWith(dueAt: dueAt.toUtc()));
    }
  });

  ({String id, String text, DateTime at, CompanionSendCard card})? _find(
    String id,
  ) {
    for (final entry in cards) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  void _pending(String id, void Function(CompanionSendCard card) act) {
    final card = _find(id)?.card;
    if (card == null || card.status != CompanionCardStatus.pending) return;
    act(card);
  }

  /// Whether everybody on [card] is still reached in the room it names, and
  /// may still be written to. The chat may have been left out, merged or left
  /// since the card was made: what goes out goes where the card says, or not
  /// at all.
  bool _reaches(CompanionSendCard card) {
    final chats = _writableChats();
    return card.everyone.every((person) {
      final there = person.resolve(chats);
      return there != null &&
          (card.isBroadcast || there.chat.id == person.chatId);
    });
  }

  Future<bool> _act(String id) async {
    final entry = _find(id);
    final card = entry?.card;
    // A second tap finds the card already on its way.
    if (entry == null || card?.status != CompanionCardStatus.pending) {
      return false;
    }
    if (!_enabled() || card!.isLate(clock.now())) return false;
    bool end(CompanionCardStatus status, {String? scheduledId}) {
      _shelf().updateCard(
        id,
        card.copyWith(
          status: status,
          doneAt: clock.now(),
          scheduledId: scheduledId,
        ),
      );
      return status != CompanionCardStatus.failed;
    }

    final about = card.scheduledId;
    if (card.action == CompanionCardAction.cancel) {
      return end(
        about != null && _scheduled().cancel(about)
            ? CompanionCardStatus.unscheduled
            : CompanionCardStatus.failed,
      );
    }
    if (!_reaches(card)) {
      _shelf().updateCard(
        id,
        card.copyWith(status: CompanionCardStatus.failed),
      );
      return false;
    }
    final due = card.dueAt;
    switch (card.action) {
      case CompanionCardAction.schedule when due != null:
        // Named after the card, so that one card can only ever be one
        // message.
        final message = _message(card, 'card-$id', entry.text, due);
        _scheduled().schedule(message);
        return end(CompanionCardStatus.scheduled, scheduledId: message.id);
      case CompanionCardAction.change when due != null && about != null:
        final there = _scheduled().messages.any(
          (m) => m.id == about && m.done.isEmpty,
        );
        return end(
          there && _scheduled().replace(_message(card, about, entry.text, due))
              ? CompanionCardStatus.scheduled
              : CompanionCardStatus.failed,
        );
      case CompanionCardAction.send:
        _shelf().updateCard(
          id,
          card.copyWith(status: CompanionCardStatus.sending),
        );
        return end(
          await _send(id, card, entry.text)
              ? CompanionCardStatus.sent
              : CompanionCardStatus.failed,
        );
      case _:
        return end(CompanionCardStatus.failed);
    }
  }

  static ScheduledMessage _message(
    CompanionSendCard card,
    String id,
    String text,
    DateTime due,
  ) => card.isBroadcast
      ? ScheduledMessage.toMany(
          card.people,
          id: id,
          listName: card.title,
          body: text,
          dueAt: due,
        )
      : ScheduledMessage.to(
          card.everyone.single,
          id: id,
          body: text,
          dueAt: due,
        );

  Future<bool> _send(String id, CompanionSendCard card, String text) async {
    try {
      if (card.isBroadcast) {
        return (await _broadcast(
          id: 'card-$id',
          listName: card.title,
          people: card.people,
          text: text,
        )).isEmpty;
      }
      final outcome = await _registry.call('send_message', {
        'chat_id': card.chatId,
        'body': text,
        'network': card.network,
      }, key: _key);
      return outcome.ok;
    } on Object catch (error) {
      debugPrint('weft: companion: sending failed (${error.runtimeType})');
      return false;
    }
  }

  /// Whether the message on [card] can be taken back for everyone.
  bool canDelete(CompanionSendCard card) =>
      card.action == CompanionCardAction.send &&
      card.status == CompanionCardStatus.sent &&
      !card.isBroadcast &&
      !kCompanionNoUnsend.contains(ChatNetwork.fromId(card.network));

  /// Deletes the message sent from the card with [id] for everyone.
  Future<bool> delete(String id) async {
    final entry = _find(id);
    final card = entry?.card;
    final at = card?.doneAt;
    if (entry == null || card == null || at == null || !canDelete(card)) {
      return false;
    }
    try {
      final gone = await _unsend(
        chatId: card.chatId,
        roomId: card.roomId,
        text: entry.text,
        at: at,
      );
      if (!gone) return false;
    } on Object catch (error) {
      debugPrint('weft: companion: deleting failed (${error.runtimeType})');
      return false;
    }
    _shelf().updateCard(id, card.copyWith(status: CompanionCardStatus.deleted));
    return true;
  }
}
