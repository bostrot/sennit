import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

import 'scoring/merge_scorer.dart';

/// What the user decided about a pair of handles.
enum MergeVerdict { merged, rejected }

/// Who decided.
enum MergeDecisionSource {
  user,

  /// Nobody was asked; see [IdentityGraph.applyAutoMerges].
  auto,

  /// The bridge itself put one account in the place of the other.
  bridge;

  /// The source stored as [name]. One this version does not know counts as
  /// the user's, which nothing undoes.
  static MergeDecisionSource fromName(String? name) =>
      values.firstWhereOrNull((source) => source.name == name) ?? user;
}

/// A recorded, sticky decision about one handle pair.
///
/// Decisions always beat heuristics. Once a user says "these two are not the
/// same person", no amount of matching avatars re-suggests it.
@immutable
class MergeDecision {
  const MergeDecision({
    required this.pair,
    required this.verdict,
    required this.source,
    required this.decidedAt,
  });

  /// Order-independent key from [pairKey].
  final String pair;
  final MergeVerdict verdict;
  final MergeDecisionSource source;
  final DateTime decidedAt;

  /// The user said that these are two people. Two that were only taken apart
  /// again without asking may still be suggested.
  bool get isRejectedByUser =>
      verdict == MergeVerdict.rejected && source != MergeDecisionSource.auto;
}

/// The cross-network identity graph: which handles are the same person.
///
/// Handles are partitioned into contacts. A handle always belongs to exactly
/// one contact, so an unmerged handle is simply a contact of size one and the
/// rest of the app never branches on "merged or not".
///
/// This class is deliberately in-memory and synchronous. `weft_store` persists
/// and rehydrates it; keeping the logic pure makes every merge and unmerge path
/// unit-testable without a database.
class IdentityGraph {
  IdentityGraph({
    required List<NetworkHandle> handles,
    List<MergeDecision> decisions = const [],
    MergeScorer scorer = const MergeScorer(),
    String Function()? idFactory,
  }) : _scorer = scorer,
       _nextId = idFactory ?? _defaultIdFactory() {
    for (final h in handles) {
      _handles[h.id] = h;
      _byMatrixUserId[h.matrixUserId] = h.id;
      _contactOf[h.id] = h.unifiedContactId ?? _freshId();
    }
    for (final d in decisions) {
      _decisions[d.pair] = d;
      if (d.verdict == MergeVerdict.merged) {
        final ids = d.pair.split('|');
        if (_handles.containsKey(ids[0]) && _handles.containsKey(ids[1])) {
          _union(ids[0], ids[1]);
        } else {
          _awaited.putIfAbsent(ids[0], () => {}).add(ids[1]);
          _awaited.putIfAbsent(ids[1], () => {}).add(ids[0]);
        }
      }
    }
    _repairCollisions();
  }

  /// Splits apart contacts that were never merged.
  ///
  /// A broken id factory once handed out contact ids that collided with ones
  /// already persisted, silently dropping strangers into each other's
  /// contacts — no merge, no decision, just two handles wearing the same id.
  /// A *real* merge always records a decision, so within every multi-handle
  /// contact the members must be connected through merged-pair decisions;
  /// any component that is not connected to the rest is split back out. This
  /// also heals the databases the broken factory already wrote.
  void _repairCollisions() {
    final byContact = <String, List<String>>{};
    _contactOf.forEach(
      (handle, contact) => byContact.putIfAbsent(contact, () => []).add(handle),
    );
    byContact.values.forEach(_splitUnmerged);
  }

  /// Splits [members] of one contact where no merge connects them. The first
  /// of them, and whoever is merged with it, keep the contact id.
  void _splitUnmerged(List<String> members) {
    // The first component keeps the stored contact id.
    for (final component in _components(members).skip(1)) {
      final fresh = _freshId();
      for (final handle in component) {
        _contactOf[handle] = fresh;
      }
    }
  }

  /// The groups [members] are in over the merged decisions among them, in
  /// their order. Those about [without] do not count.
  List<Set<String>> _components(
    List<String> members, {
    Set<String> without = const {},
  }) {
    final components = <Set<String>>[];
    final unassigned = {...members};
    while (unassigned.isNotEmpty) {
      final seed = unassigned.first;
      final component = <String>{seed};
      final queue = [seed];
      unassigned.remove(seed);
      while (queue.isNotEmpty) {
        final current = queue.removeLast();
        for (final other in [...unassigned]) {
          final pair = pairKey(current, other);
          if (_decisions[pair]?.verdict == MergeVerdict.merged &&
              !without.contains(pair)) {
            component.add(other);
            unassigned.remove(other);
            queue.add(other);
          }
        }
      }
      components.add(component);
    }
    return components;
  }

  /// A new contact id that provably belongs to nobody, whatever the factory
  /// returns — the guard that makes an id collision structurally impossible.
  String _freshId() {
    var id = _nextId();
    while (_contactOf.containsValue(id)) {
      id = _nextId();
    }
    return id;
  }

  final MergeScorer _scorer;
  final String Function() _nextId;

  final Map<String, NetworkHandle> _handles = {};
  final Map<String, String> _contactOf = {};
  final Map<String, MergeDecision> _decisions = {};

  /// The contact a handle was alone in before a merge put it in another, this
  /// run.
  final Map<String, String> _formerContact = {};

  /// The contacts that had more than one handle in them, this run.
  final Set<String> _shared = {};

  /// Who a handle is merged with, for the verdicts that came before one of
  /// their two handles. Another device's verdicts arrive with the settings,
  /// which on a fresh sign-in can be well before the rooms.
  final Map<String, Set<String>> _awaited = {};

  /// Handle id by [NetworkHandle.matrixUserId], maintained alongside the
  /// handles themselves. See [handleFor] for who asks.
  final Map<String, String> _byMatrixUserId = {};

  static String Function() _defaultIdFactory() {
    var counter = 0;
    return () =>
        'contact_${DateTime.now().microsecondsSinceEpoch}_${counter++}';
  }

  Iterable<NetworkHandle> get handles => _handles.values;

  List<MergeDecision> get decisions =>
      _decisions.values.toList(growable: false);

  /// Contact id a handle currently belongs to.
  String? contactIdOf(String handleId) => _contactOf[handleId];

  /// The handle a Matrix user id belongs to, or null when no handle claims it.
  ///
  /// The reverse of [NetworkHandle.matrixUserId], and the lookup reaction
  /// dedupe is built on: an annotation arrives from a bridge ghost
  /// (`@whatsapp_49…:example.org`), and the only honest way to ask whether that
  /// ghost is a person already merged with another is to find its handle and
  /// then its contact. Null for every ghost the graph has never seen — a group
  /// member who has no DM, a bridgebot — and the caller's correct response is
  /// to treat that sender as their own person rather than to guess from the
  /// shape of the id.
  NetworkHandle? handleFor(String matrixUserId) {
    final id = _byMatrixUserId[matrixUserId];
    return id == null ? null : _handles[id];
  }

  /// The contact behind a Matrix user id: [handleFor] then [contactIdOf].
  ///
  /// This is the whole of what a `MergedIdentityResolver` needs, which is why
  /// it is one call — every caller that assembled it out of the two parts got
  /// to choose a different answer for "unknown sender", and the wrong choice
  /// there does not show a bad suggestion, it silently merges two people's
  /// reactions into one.
  String? contactIdForUser(String matrixUserId) {
    final handle = handleFor(matrixUserId);
    return handle == null ? null : contactIdOf(handle.id);
  }

  /// All handles sharing a contact.
  List<NetworkHandle> handlesInContact(String contactId) => _contactOf.entries
      .where((e) => e.value == contactId)
      .map((e) => _handles[e.key]!)
      .sorted((a, b) => a.network.index.compareTo(b.network.index));

  /// Materialises the current partition as contacts.
  List<UnifiedContact> contacts() {
    final grouped = <String, List<NetworkHandle>>{};
    for (final entry in _contactOf.entries) {
      grouped.putIfAbsent(entry.value, () => []).add(_handles[entry.key]!);
    }
    return grouped.entries
        .map((e) => _contactFrom(e.key, e.value))
        .sorted((a, b) => a.displayName.compareTo(b.displayName));
  }

  static UnifiedContact _contactFrom(String id, List<NetworkHandle> handles) {
    final members = handles.sorted(
      (a, b) => a.network.index.compareTo(b.network.index),
    );
    return UnifiedContact(
      id: id,
      displayName: _bestName(members),
      avatarUrl: members
          .firstWhereOrNull((h) => h.avatarUrl != null)
          ?.avatarUrl,
      handles: members
          .map((h) => h.copyWith(unifiedContactId: id))
          .toList(growable: false),
    );
  }

  /// Longest available name wins — "Anna Maven" is more useful than "Anna",
  /// and bridges often supply only a phone number for one of the two.
  ///
  /// An account name is not a name: a Matrix account nobody gave one goes by
  /// its localpart, and `annamaven` must not beat "Anna" for being longer.
  static String _bestName(List<NetworkHandle> members) {
    final named = [
      for (final handle in members)
        if (handle.displayName case final name? when name.trim().isNotEmpty)
          (name: name, account: _isAccountName(handle, name)),
    ];
    if (named.isEmpty) return members.first.remoteId;
    named.sort((a, b) {
      if (a.account != b.account) return a.account ? 1 : -1;
      return b.name.length.compareTo(a.name.length);
    });
    return named.first.name;
  }

  static bool _isAccountName(NetworkHandle handle, String name) {
    final id = handle.matrixUserId.toLowerCase();
    return id.startsWith('@${name.trim().toLowerCase()}:');
  }

  /// Merge suggestions the user hasn't already ruled on.
  ///
  /// Ruled on at the *contact* level, not the handle level. A contact spans
  /// several handles, and a rejection recorded against one of them used to
  /// leave the scorer free to re-propose the same two people through
  /// another: dismiss "C + A", get "C + B" — the identical card, back
  /// again, however many times the user said no. A verdict between any two
  /// handles now silences every pair that bridges the same two contacts.
  List<MergeCandidate> suggestions({
    Map<String, Set<String>> sharedGroupsByPair = const {},
  }) {
    final rejected = _decisions.entries
        .where((e) => e.value.isRejectedByUser)
        .map((e) => e.key)
        .toSet();

    final rejectedContactPairs = <String>{};
    for (final key in rejected) {
      final parts = key.split('|');
      if (parts.length != 2) continue;
      final ca = _contactOf[parts[0]];
      final cb = _contactOf[parts[1]];
      if (ca != null && cb != null && ca != cb) {
        rejectedContactPairs.add(pairKey(ca, cb));
      }
    }

    final withContacts = _handles.values
        .map((h) => h.copyWith(unifiedContactId: _contactOf[h.id]))
        .toList(growable: false);

    final scored = _scorer.scoreAll(
      withContacts,
      rejectedPairs: rejected,
      sharedGroupsByPair: sharedGroupsByPair,
    );
    if (rejectedContactPairs.isEmpty) return scored;
    return [
      for (final candidate in scored)
        if (!rejectedContactPairs.contains(
          pairKey(
            _contactOf[candidate.a.id] ?? candidate.a.id,
            _contactOf[candidate.b.id] ?? candidate.b.id,
          ),
        ))
          candidate,
    ];
  }

  /// Auto-merges the pairs [MergeCandidate.qualifiesForAutoMerge] accepts —
  /// the same first and last name, different networks, one-to-one — when the
  /// user has opted in. Returns the pairs actually merged.
  ///
  /// Two contacts that each already have a conversation on the same network
  /// are left apart even then: a bridge gives one person one handle per
  /// network, so two WhatsApp chats under one name are two people, and folding
  /// a third network's "Anna Maven" into one of them would be a coin toss.
  /// Checked against the contacts as they stand after each merge, so a chain
  /// of merges cannot sneak a second handle on one network in.
  ///
  /// Pairs the user has unmerged or dismissed never come back here:
  /// [suggestions] already leaves them out. Nor do pairs [may] refuses, which
  /// knows what a handle does not say about itself.
  List<MergeCandidate> applyAutoMerges({
    bool Function(MergeCandidate pair)? may,
    DateTime? now,
  }) {
    if (!_scorer.config.autoMergeOnIdentitySignal) return const [];
    final applied = <MergeCandidate>[];
    for (final c in suggestions()) {
      if (!c.qualifiesForAutoMerge || !(may?.call(c) ?? true)) continue;
      final ca = _contactOf[c.a.id];
      final cb = _contactOf[c.b.id];
      if (ca == null || cb == null || ca == cb) continue;
      if (_networksOf(ca).intersection(_networksOf(cb)).isNotEmpty) continue;
      merge(c.a.id, c.b.id, source: MergeDecisionSource.auto, now: now);
      applied.add(c);
    }
    return applied;
  }

  /// Why [a] and [b] could be the same person, strongest first; see
  /// [MergeScorer.resemblances].
  List<MergeSignal> resemblances(NetworkHandle a, NetworkHandle b) =>
      _scorer.resemblances(a, b);

  /// Takes apart what [applyAutoMerges] once merged and [keep] refuses, and
  /// returns those pairs. What the user or a bridge merged stays.
  ///
  /// The contact id stays with the handles [first] accepts. The pairs are kept
  /// as rejected, so that other devices take them apart as well.
  List<(NetworkHandle, NetworkHandle)> separateAutoMerges({
    required bool Function(NetworkHandle a, NetworkHandle b) keep,
    required bool Function(NetworkHandle handle) first,
    DateTime? now,
  }) {
    final separated = <(NetworkHandle, NetworkHandle)>[];
    for (final decision in decisions) {
      if (decision.verdict != MergeVerdict.merged ||
          decision.source != MergeDecisionSource.auto) {
        continue;
      }
      final [idA, idB] = decision.pair.split('|');
      final a = _handles[idA];
      final b = _handles[idB];
      if (a == null || b == null || keep(a, b)) continue;
      _decisions[decision.pair] = MergeDecision(
        pair: decision.pair,
        verdict: MergeVerdict.rejected,
        source: MergeDecisionSource.auto,
        decidedAt: now ?? DateTime.now(),
      );
      separated.add((a, b));
    }
    for (final contact in {
      for (final (a, b) in separated) ...[_contactOf[a.id]!, _contactOf[b.id]!],
    }) {
      final members = handlesInContact(contact);
      _splitUnmerged([
        for (final kept in [true, false])
          for (final handle in members)
            if (first(handle) == kept) handle.id,
      ]);
    }
    return separated;
  }

  /// The merges nobody was asked about, where both handles are known.
  List<MergeDecision> get autoMerges => [
    for (final decision in _decisions.values)
      if (decision.verdict == MergeVerdict.merged &&
          decision.source == MergeDecisionSource.auto &&
          decision.pair.split('|').every(_handles.containsKey))
        decision,
  ];

  /// What [contactId] would come apart into if [pairs] were not merged: one
  /// group where something else holds it together.
  List<Set<String>> partsWithout(String contactId, Set<String> pairs) =>
      _components([
        for (final h in handlesInContact(contactId)) h.id,
      ], without: pairs);

  /// What two handles have in common, also when they are merged already. Null
  /// when it would not be enough to suggest it.
  MergeCandidate? compare(NetworkHandle a, NetworkHandle b) =>
      _scorer.score(a, b);

  /// The user said that [pairs] are one person each: what was merged without
  /// asking is theirs from here on.
  void confirmMerges(Iterable<String> pairs, {DateTime? now}) =>
      _decide(pairs, MergeVerdict.merged, now);

  /// The user said that [pairs], merged with one another, are not one person.
  /// Each contact comes apart where nothing else holds it together.
  ///
  /// Returns the verdicts to [restore] to take that back.
  List<MergeDecision> separateMerges(Iterable<String> pairs, {DateTime? now}) {
    final contacts = {
      for (final pair in pairs) ?_contactOf[pair.split('|').first],
    };
    final before = <String, MergeDecision>{
      for (final pair in pairs) pair: _decisions[pair]!,
    };
    _decide(pairs, MergeVerdict.rejected, now);
    for (final contact in contacts) {
      final members = [for (final h in handlesInContact(contact)) h.id];
      _splitUnmerged(members);
      // Every two that are apart now, or the next pass would suggest those
      // that were only merged by way of a third.
      final apart = [
        for (final (i, a) in members.indexed)
          for (final b in members.skip(i + 1))
            if (_contactOf[a] != _contactOf[b] &&
                !before.containsKey(pairKey(a, b)))
              pairKey(a, b),
      ];
      for (final pair in apart) {
        before[pair] =
            _decisions[pair] ??
            MergeDecision(
              pair: pair,
              verdict: MergeVerdict.merged,
              source: MergeDecisionSource.auto,
              decidedAt: now ?? DateTime.now(),
            );
      }
      _decide(apart, MergeVerdict.rejected, now);
    }
    return before.values.toList();
  }

  /// The user said that [who] do not belong to [contactId], whose [pairs] were
  /// merged without asking. Whoever something else holds together with one of
  /// them goes along. The rest stays one contact, also where it was only held
  /// together by those who go.
  ///
  /// Returns the verdicts to [restore] to take that back, and each pair that
  /// is apart now: who left, and who stayed.
  ({List<MergeDecision> before, List<(String, String)> apart}) takeOut(
    String contactId, {
    required Set<String> who,
    required Set<String> pairs,
    DateTime? now,
  }) {
    final parts = partsWithout(contactId, pairs);
    final leaving = [
      for (final part in parts)
        if (part.any(who.contains)) part,
    ];
    final staying = [
      for (final part in parts)
        if (!part.any(who.contains)) part,
    ];
    if (leaving.isEmpty || staying.isEmpty) {
      return (before: const [], apart: const []);
    }
    final rest = [for (final part in staying) ...part];
    final apart = [
      for (final part in leaving)
        for (final a in part)
          for (final b in rest) (a, b),
    ];
    final split = {
      for (final (a, b) in apart) pairKey(a, b),
      for (final (i, part) in leaving.indexed)
        for (final other in leaving.skip(i + 1))
          for (final a in part)
            for (final b in other) pairKey(a, b),
    };
    final at = now ?? DateTime.now();
    MergeDecision auto(String pair) => MergeDecision(
      pair: pair,
      verdict: MergeVerdict.merged,
      source: MergeDecisionSource.auto,
      decidedAt: at,
    );
    final before = [for (final pair in split) _decisions[pair] ?? auto(pair)];
    _decide(split, MergeVerdict.rejected, at);
    // Nobody has said yet whether those are one person, so it is asked again.
    for (final part in _components(rest).skip(1)) {
      final pair = [
        for (final a in part)
          for (final b in rest)
            if (!part.contains(b) && _decisions[pairKey(a, b)] == null)
              pairKey(a, b),
      ].firstOrNull;
      if (pair != null) _decisions[pair] = auto(pair);
    }
    _splitUnmerged([...rest, for (final part in leaving) ...part]);
    return (before: before, apart: apart);
  }

  /// Puts back [decisions] as [separateMerges], [takeOut] or [autoMerges] gave them.
  void restore(Iterable<MergeDecision> decisions) {
    for (final decision in decisions) {
      _decisions[decision.pair] = decision;
      final [a, b] = decision.pair.split('|');
      if (decision.verdict == MergeVerdict.merged &&
          _handles.containsKey(a) &&
          _handles.containsKey(b)) {
        _union(a, b);
      }
    }
  }

  void _decide(Iterable<String> pairs, MergeVerdict verdict, DateTime? now) {
    for (final pair in pairs) {
      _decisions[pair] = MergeDecision(
        pair: pair,
        verdict: verdict,
        source: MergeDecisionSource.user,
        decidedAt: now ?? DateTime.now(),
      );
    }
  }

  /// The handles the user merged with another by hand.
  Set<String> mergedByUser() => {
    for (final decision in _decisions.values)
      if (decision.verdict == MergeVerdict.merged &&
          decision.source == MergeDecisionSource.user)
        ...decision.pair.split('|'),
  };

  /// The networks [contactId]'s handles are on.
  Set<ChatNetwork> _networksOf(String contactId) => {
    for (final e in _contactOf.entries)
      if (e.value == contactId)
        if (_handles[e.key] case final handle?) handle.network,
  };

  /// What merging [handleIdA] and [handleIdB] would make of them, without
  /// doing it.
  UnifiedContact mergedPreview(String handleIdA, String handleIdB) {
    _require(handleIdA);
    _require(handleIdB);
    final contactId = _contactOf[handleIdA]!;
    return _contactFrom(contactId, [
      ...handlesInContact(contactId),
      if (_contactOf[handleIdB] case final other? when other != contactId)
        ...handlesInContact(other),
    ]);
  }

  /// Merges two handles into one contact, along with everything already merged
  /// into either of them.
  String merge(
    String handleIdA,
    String handleIdB, {
    MergeDecisionSource source = MergeDecisionSource.user,
    DateTime? now,
  }) {
    _require(handleIdA);
    _require(handleIdB);

    _decisions[pairKey(handleIdA, handleIdB)] = MergeDecision(
      pair: pairKey(handleIdA, handleIdB),
      verdict: MergeVerdict.merged,
      source: source,
      decidedAt: now ?? DateTime.now(),
    );
    return _union(handleIdA, handleIdB);
  }

  /// Splits [handleId] out into a contact of its own.
  ///
  /// Also records a rejection against each former group-mate, otherwise the
  /// scorer would cheerfully re-suggest the merge on the next pass and the
  /// unmerge would appear not to have worked.
  ///
  /// The ones left behind stay one contact. Merged one after the other, two of
  /// them may only ever have been joined through [handleId]; with that gone
  /// nothing recorded would say they belong together, and the next start would
  /// pull them apart. So that is recorded here: as the user's word only where
  /// the user put both of them there.
  String unmerge(String handleId, {DateTime? now}) {
    _require(handleId);
    final oldContact = _contactOf[handleId]!;
    final formerPeers = _contactOf.entries
        .where((e) => e.value == oldContact && e.key != handleId)
        .map((e) => e.key)
        .toList();

    final at = now ?? DateTime.now();
    bool byUser(Set<String> group) => !group.any(
      (peer) => switch (_decisions[pairKey(handleId, peer)]) {
        final link? =>
          link.verdict == MergeVerdict.merged &&
              link.source == MergeDecisionSource.auto,
        null => false,
      },
    );
    final groups = _components(formerPeers);
    final asked = [for (final group in groups) byUser(group)];
    for (final peer in formerPeers) {
      final key = pairKey(handleId, peer);
      _decisions[key] = MergeDecision(
        pair: key,
        verdict: MergeVerdict.rejected,
        source: MergeDecisionSource.user,
        decidedAt: at,
      );
    }
    for (final (index, group) in groups.indexed.skip(1)) {
      final key = pairKey(groups.first.first, group.first);
      _decisions[key] = MergeDecision(
        pair: key,
        verdict: MergeVerdict.merged,
        source: asked.first && asked[index]
            ? MergeDecisionSource.user
            : MergeDecisionSource.auto,
        decidedAt: at,
      );
    }

    // Back to the contact it was before, when that is still free: what is kept
    // under a contact is then found again. Never one that had others in it: a
    // chat open under that id is the contact's, not that of whoever leaves.
    final former = _formerContact.remove(handleId);
    final fresh = former != null && !_contactOf.containsValue(former)
        ? former
        : _freshId();
    _contactOf[handleId] = fresh;
    return fresh;
  }

  /// Records that two handles are *not* the same person without changing the
  /// current partition — the "dismiss suggestion" action.
  void reject(String handleIdA, String handleIdB, {DateTime? now}) {
    _require(handleIdA);
    _require(handleIdB);
    final key = pairKey(handleIdA, handleIdB);
    _decisions[key] = MergeDecision(
      pair: key,
      verdict: MergeVerdict.rejected,
      source: MergeDecisionSource.user,
      decidedAt: now ?? DateTime.now(),
    );
  }

  /// Adds or refreshes a handle, preserving its current contact assignment.
  /// A new one joins the contacts it was already merged with.
  void upsertHandle(NetworkHandle handle) {
    _handles[handle.id] = handle;
    _byMatrixUserId[handle.matrixUserId] = handle.id;
    _contactOf.putIfAbsent(
      handle.id,
      () => handle.unifiedContactId ?? _freshId(),
    );
    for (final other in _awaited.remove(handle.id) ?? const <String>{}) {
      if (_handles.containsKey(other) &&
          _decisions[pairKey(handle.id, other)]?.verdict ==
              MergeVerdict.merged) {
        // Into the other's contact, which may have a chat open under its id.
        _union(other, handle.id);
      }
    }
  }

  String _union(String a, String b) {
    final target = _contactOf[a]!;
    final absorbed = _contactOf[b]!;
    if (target == absorbed) return target;
    final moving = [
      for (final entry in _contactOf.entries)
        if (entry.value == absorbed) entry.key,
    ];
    for (final key in moving) {
      _contactOf[key] = target;
      // Of its own only while nobody else was ever in it.
      if (moving.length == 1 && !_shared.contains(absorbed)) {
        _formerContact[key] = absorbed;
      } else {
        _formerContact.remove(key);
      }
    }
    _shared.add(target);
    return target;
  }

  void _require(String handleId) {
    if (!_handles.containsKey(handleId)) {
      throw ArgumentError.value(handleId, 'handleId', 'Unknown handle');
    }
  }
}
