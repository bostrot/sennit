import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/weft_mcp.dart';
import 'package:weft_store/weft_store.dart';

import 'companion.dart';
import 'companion_service.dart';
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

/// Every message the companion writes to somebody passes through here, as a
/// card in the conversation.
///
/// Two ways out: [confirm], which only the card's Send button calls, and
/// [sendNow], which the tool loop calls when the user's mode lets a message
/// go without asking. Both send through the MCP registry's `send_message`,
/// so the scope check, the rate limit and the log are the server's.
class CompanionOutbox {
  CompanionOutbox({
    required CompanionService Function() service,
    required WeftToolRegistry registry,
    required CompanionToolSettings Function() settings,
    required Chat? Function(String chatId) writableChat,
    required CompanionUnsend unsend,
    SettingsStore? store,
  }) : _service = service,
       _registry = registry,
       _settings = settings,
       _writableChat = writableChat,
       _unsend = unsend,
       _store = store;

  /// Asked for when it is needed: the service's own answers end up here.
  final CompanionService Function() _service;
  final WeftToolRegistry _registry;
  final CompanionToolSettings Function() _settings;
  final Chat? Function(String chatId) _writableChat;
  final CompanionUnsend _unsend;
  final SettingsStore? _store;

  static final McpApiKey _key = McpApiKey.inProcess(
    id: 'companion',
    scopes: const {McpScope.send},
  );

  /// How many messages went out without asking in the last hour.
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

  /// Puts a message in front of the user; nothing is sent.
  void propose(CompanionSendCard card, String text) =>
      _service().addCard(card, text);

  /// Sends a message without asking and shows it. Counted before it goes
  /// out, so a send that hangs cannot be repeated past the limit.
  Future<bool> sendNow(CompanionSendCard card, String text) {
    _store?.setJson(kCompanionToolSendsKey, {
      'at': [..._recentSends(), clock.now().millisecondsSinceEpoch],
    });
    final id = _service().addCard(card.copyWith(auto: true), text);
    return _send(id);
  }

  /// The user tapped Send on the card with [id].
  Future<bool> confirm(String id) => _send(id);

  /// The user tapped Cancel.
  void cancel(String id) => _pending(id, (message, card) {
    _service().updateCard(
      id,
      card.copyWith(status: CompanionCardStatus.cancelled),
    );
  });

  /// The user changed the words. Nothing is sent.
  void edit(String id, String text) => _pending(id, (message, card) {
    final next = text.trim();
    if (next.isNotEmpty) _service().updateCard(id, card, text: next);
  });

  void _pending(
    String id,
    void Function(CompanionMessage message, CompanionSendCard card) act,
  ) {
    final message = _service().cardOf(id);
    final card = message?.card;
    if (message == null || card?.status != CompanionCardStatus.pending) return;
    act(message, card!);
  }

  Future<bool> _send(String id) async {
    final message = _service().cardOf(id);
    final card = message?.card;
    // A second tap finds the card already on its way.
    if (message == null || card?.status != CompanionCardStatus.pending) {
      return false;
    }
    if (!_settings().write) return false;
    // The chat may have been left out, merged or left since the card was
    // made: what goes out goes where the card says, or not at all.
    final chat = _writableChat(card!.chatId);
    final network = ChatNetwork.fromId(card.network);
    if (chat?.sourceFor(network)?.roomId != card.roomId) {
      _service().updateCard(
        id,
        card.copyWith(status: CompanionCardStatus.failed),
      );
      return false;
    }
    _service().updateCard(
      id,
      card.copyWith(status: CompanionCardStatus.sending),
    );
    var ok = false;
    try {
      final outcome = await _registry.call('send_message', {
        'chat_id': card.chatId,
        'body': message.text,
        'network': card.network,
      }, key: _key);
      ok = outcome.ok;
    } on Object catch (error) {
      debugPrint('weft: companion: sending failed (${error.runtimeType})');
    }
    _service().updateCard(
      id,
      card.copyWith(
        status: ok ? CompanionCardStatus.sent : CompanionCardStatus.failed,
        doneAt: clock.now(),
      ),
    );
    return ok;
  }

  /// Whether the message on [card] can be taken back for everyone.
  bool canDelete(CompanionSendCard card) =>
      card.status == CompanionCardStatus.sent &&
      !kCompanionNoUnsend.contains(ChatNetwork.fromId(card.network));

  /// Deletes the message sent from the card with [id] for everyone.
  Future<bool> delete(String id) async {
    final message = _service().cardOf(id);
    final card = message?.card;
    final at = card?.doneAt;
    if (message == null || card == null || at == null || !canDelete(card)) {
      return false;
    }
    try {
      final gone = await _unsend(
        chatId: card.chatId,
        roomId: card.roomId,
        text: message.text,
        at: at,
      );
      if (!gone) return false;
    } on Object catch (error) {
      debugPrint('weft: companion: deleting failed (${error.runtimeType})');
      return false;
    }
    _service().updateCard(
      id,
      card.copyWith(status: CompanionCardStatus.deleted),
    );
    return true;
  }
}
