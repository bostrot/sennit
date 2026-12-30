import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/companion/companion_tools.dart';
import 'outgoing_notices.dart';
import 'stores.dart';

/// What other programs asked for over the MCP server, on this device only
/// and never in a backup.
const String kOutgoingRequestsKey = 'mcp.requests';

typedef OutgoingRequest = ({
  String id,
  String text,
  DateTime at,
  CompanionSendCard card,
});

/// The cards of programs connected to the MCP server: what they want to send
/// or schedule, until the user answers in Sennit, and what became of it.
///
/// They have a place of their own because the companion's chat may be off.
class OutgoingRequests extends Notifier<List<OutgoingRequest>>
    implements CompanionCardShelf {
  static const int _kept = 40;
  int _count = 0;

  @override
  List<OutgoingRequest> build() {
    final list = storesOrNull(
      ref,
    )?.settings.getJson(kOutgoingRequestsKey)?['requests'];
    return [
      if (list is List)
        for (final raw in list)
          if (raw is Map)
            if (CompanionSendCard.fromJson(raw['card']) case final card?)
              if ((raw['id'], raw['text'], raw['at']) case (
                final String id,
                final String text,
                final int at,
              ))
                (
                  id: id,
                  text: text,
                  at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
                  card: card,
                ),
    ];
  }

  @override
  List<OutgoingRequest> get cards => state;

  /// The ones that wait for the user.
  Iterable<OutgoingRequest> get _waiting =>
      state.where((r) => r.card.status == CompanionCardStatus.pending);

  @override
  String addCard(CompanionSendCard card, String text) {
    final now = clock.now();
    final id = 'r${now.microsecondsSinceEpoch.toRadixString(36)}${_count++}';
    final next = [...state, (id: id, text: text, at: now.toUtc(), card: card)];
    // Old answers go first; one that waits is never dropped.
    var spare = next.length - _kept;
    state = [
      for (final r in next)
        if (r.card.status == CompanionCardStatus.pending || spare-- <= 0) r,
    ];
    _persist();
    if (card.status == CompanionCardStatus.pending && !card.auto) {
      unawaited(ref.read(outgoingNoticesProvider).asks(card.client ?? ''));
    }
    return id;
  }

  @override
  void updateCard(String id, CompanionSendCard card, {String? text}) {
    state = [
      for (final r in state)
        if (r.id == id)
          (id: id, text: text ?? r.text, at: r.at, card: card)
        else
          r,
    ];
    _persist();
    if (_waiting.isEmpty) {
      unawaited(ref.read(outgoingNoticesProvider).answered());
    }
  }

  /// The key called [keyId] was revoked: what it still wants is off.
  void refuseAll(String keyId) {
    for (final r in [..._waiting]) {
      if (r.card.clientId != keyId) continue;
      updateCard(r.id, r.card.copyWith(status: CompanionCardStatus.cancelled));
    }
  }

  /// Stored before anything else happens to a card: one that was answered
  /// must never be found waiting again.
  void _persist() => storesOrNull(ref)?.settings.setJson(kOutgoingRequestsKey, {
    'requests': [
      for (final r in state)
        {
          'id': r.id,
          'text': r.text,
          'at': r.at.millisecondsSinceEpoch,
          'card': r.card.toJson(),
        },
    ],
  });
}

final outgoingRequestsProvider =
    NotifierProvider<OutgoingRequests, List<OutgoingRequest>>(
      OutgoingRequests.new,
    );

/// The ones that wait for the user, oldest first.
final waitingRequestsProvider = Provider<List<OutgoingRequest>>(
  (ref) => [
    for (final r in ref.watch(outgoingRequestsProvider))
      if (r.card.status == CompanionCardStatus.pending) r,
  ],
);
