import 'dart:async';

import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/name_merges.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

/// Contacts merged by name alone, and what was answered about them.
class NameMergeRepository extends DemoChatRepository
    implements NameMergeSource {
  NameMergeRepository(this._merges);

  /// One with only [people] in it, none of them merged.
  NameMergeRepository.of(super.people, {super.others})
    : _merges = const [],
      super.of();

  final List<NameMerge> _merges;
  final List<NameMerge> kept = [];
  final List<NameMerge> separated = [];
  bool complete = true;

  @override
  NameMerges get nameMerges => (
    merges: [
      for (final merge in _merges)
        if (!kept.contains(merge) && !separated.contains(merge)) merge,
    ],
    complete: complete,
  );

  @override
  WeftMessage? lastMessageIn(NetworkHandle chat) => lastMessages[chat.id];

  /// Both by handle id.
  final Map<String, WeftMessage> lastMessages = {};
  final Map<String, String> usernames = {};

  @override
  Future<String?> usernameOf(NetworkHandle chat) async => usernames[chat.id];

  @override
  NameMergeUndo keepNameMerge(NameMerge merge) {
    _then(() => kept.add(merge));
    return NameMergeUndo(merge.decisions);
  }

  /// Who was picked the last time; empty for not sure.
  Set<NetworkHandle>? picked;

  @override
  NameMergeUndo separateNameMerge(
    NameMerge merge, {
    Set<NetworkHandle> leaving = const {},
  }) {
    picked = leaving;
    _then(() => separated.add(merge));
    return NameMergeUndo(merge.decisions);
  }

  @override
  void restoreNameMerge(NameMergeUndo answer) => _then(() {
    bool same(NameMerge merge) => identical(merge.decisions, answer.decisions);
    kept.removeWhere(same);
    separated.removeWhere(same);
    identityGraph.restore(answer.decisions);
  });

  /// The accounts in one entry of the address book, by handle id.
  final List<Set<String>> addressBook = [];

  @override
  bool isMoreThanName(NetworkHandle a, NetworkHandle b) =>
      identityGraph.resemblances(a, b).contains(MergeSignal.phoneExact) ||
      addressBook.any((entry) => entry.contains(a.id) && entry.contains(b.id));

  /// By handle id.
  final Map<String, NameDoubts> doubts = {};

  @override
  NameDoubts doubtsAbout(NetworkHandle chat) =>
      doubts[chat.id] ?? (renamedFrom: null, unanswered: false);

  /// The chat list is told, as the app's own repository does.
  void _then(void Function() change) {
    change();
    unawaited(setArchived('!konrad_wa_room:example.org', archived: false));
  }
}

List<NameMerge> sampleNameMerges() {
  NetworkHandle chat(
    ChatNetwork network,
    String remoteId,
    String name, {
    String? phone,
  }) => NetworkHandle(
    id: '@${network.id}_$remoteId:example.org',
    network: network,
    remoteId: remoteId,
    roomId: '!${network.id}_$remoteId:example.org',
    matrixUserId: '@${network.id}_$remoteId:example.org',
    displayName: name,
    phoneE164: phone,
  );
  NameMerge merge(
    String name,
    List<NetworkHandle> chats, {
    Map<String, String> renamed = const {},
    Set<String> unanswered = const {},
  }) => NameMerge(
    contactId: 'contact_$name',
    name: name,
    parts: [
      for (final chat in chats) [chat],
    ],
    renamed: renamed,
    unanswered: unanswered,
    decisions: [
      MergeDecision(
        pair: pairKey(chats[0].id, chats[1].id),
        verdict: MergeVerdict.merged,
        source: MergeDecisionSource.auto,
        decidedAt: DateTime.utc(2026, 12),
      ),
    ],
  );
  final silent = chat(
    ChatNetwork.signal,
    '0a1b2c3d-0000-4000-8000-000000000001',
    'Mia Sample',
    phone: '+4915100012345',
  );
  final renamed = chat(ChatNetwork.telegram, '424242', 'Mia Sample');
  return [
    merge('Ben Sample', [
      chat(
        ChatNetwork.whatsapp,
        '4915100067890',
        'Ben Sample',
        phone: '+4915100067890',
      ),
      chat(ChatNetwork.discord, '700800900100200300', 'Ben Sample'),
    ]),
    merge(
      'Mia Sample',
      [silent, renamed],
      renamed: {renamed.id: 'Somebody Else'},
      unanswered: {silent.id},
    ),
    merge('Noor van der Sample-Beispiel', [
      chat(
        ChatNetwork.signal,
        '0a1b2c3d-0000-4000-8000-000000000002',
        'Noor van der Sample-Beispiel',
      ),
      chat(
        ChatNetwork.whatsapp,
        '4915100054321',
        'Noor Sample-Beispiel',
        phone: '+4915100054321',
      ),
    ]),
  ];
}
