import 'package:meta/meta.dart';

import 'hlc.dart';
import 'sync_document.dart';
import 'sync_policy.dart';

/// What this device remembers about one document entry.
///
/// [value] and [hlc] are the entry as last shared. [observed] is the value
/// this device last saw locally for it — what makes a local edit detectable by
/// comparison, with no hook in every place that writes a setting. [tracked] is
/// false for an entry that arrived while it was out of this device's scope:
/// the first time it comes into scope, the shared value wins over whatever is
/// here, because nothing here was ever edited *against* it.
@immutable
class SyncRecord {
  const SyncRecord({
    required this.value,
    required this.hlc,
    required this.observed,
    required this.tracked,
  });

  final String? value;
  final Hlc hlc;
  final String? observed;
  final bool tracked;

  SyncEntry get entry => SyncEntry(value, hlc);

  @override
  bool operator ==(Object other) =>
      other is SyncRecord &&
      other.value == value &&
      other.hlc == hlc &&
      other.observed == observed &&
      other.tracked == tracked;

  @override
  int get hashCode => Object.hash(value, hlc, observed, tracked);
}

/// Puts two edits of one value together. [base] is what both started from, or
/// null on the first contact between them. Null for nothing left.
typedef SyncMerge =
    String? Function({String? base, String? mine, String? theirs});

/// Whether an entry has nothing left to say, on any device: its [value], or
/// with a null one its removal at [hlc], is over for good.
///
/// Every device must come to the same answer from the entry and the time
/// alone, and one that was offline for long must not bring back anything that
/// matters by still having it.
typedef SyncExpiry = bool Function(String key, String? value, Hlc? hlc);

/// Whether this device's own [value] of [key] stands against any other,
/// however much later that one was written: a newer one is then merged like
/// two edits instead of replacing it. The key needs a [SyncMerge].
typedef SyncHold = bool Function(String key, String value);

SyncMerge? _noMerge(String key) => null;
bool _noHold(String key, String value) => false;
bool _keepAll(String key, String? value, Hlc? hlc) => false;

/// One round's outcome.
class Reconciled {
  const Reconciled({
    required this.state,
    required this.apply,
    required this.document,
    required this.upload,
  });

  /// The records to persist, replacing the old ones. Keys absent here are
  /// deleted.
  final Map<String, SyncRecord> state;

  /// Local writes the shared document asks for; a null value removes.
  final Map<String, String?> apply;

  /// What the shared document should say after this round.
  final SyncDocument document;

  /// Whether [document] differs from what the server holds.
  final bool upload;
}

/// One round of sync, as a pure function.
///
/// [local] holds every in-scope value this device has now; an in-scope key
/// missing from it has no local value. [remote] is the document as the server
/// last held it, or null when it holds none.
///
/// Local edits are stamped before the remote document is merged, so an edit
/// made here since the last round beats one the server already had. Two
/// devices that each run a round against the other's upload end with the same
/// document — the property the tests exercise with shuffled interleavings.
///
/// A key in [lost] is missing from [local] because this device can no longer
/// read it, not because someone removed it: it is no edit, and the value last
/// shared is written back. A key in [merges] that changed here and in
/// [remote] since the last round — or meets [remote] for the first time — is
/// merged instead of one side replacing the other. So is one whose value here
/// [holds], changed or not.
Reconciled reconcile({
  required Map<String, SyncRecord> state,
  required Map<String, String> local,
  required SyncDocument? remote,
  required HlcClock clock,
  Set<String> lost = const {},
  SyncMerge? Function(String key) mergeFor = _noMerge,
  SyncHold holds = _noHold,
  SyncExpiry expired = _keepAll,
}) {
  final next = {
    for (final MapEntry(:key, value: record) in state.entries)
      if (!expired(key, record.value, record.hlc)) key: record,
  };
  final here = {
    for (final MapEntry(:key, :value) in local.entries)
      if (!expired(key, value, null)) key: value,
  };
  final shared = SyncDocument({
    for (final MapEntry(:key, value: entry)
        in (remote ?? SyncDocument.empty).entries.entries)
      if (!expired(key, entry.value, entry.hlc)) key: entry,
  });
  final apply = <String, String?>{};

  bool secretsOn() =>
      next[SyncKeys.setting + SyncPolicy.secretsGate]?.value == 'true';

  void stampLocal(String key, String? value) {
    next[key] = SyncRecord(
      value: value,
      hlc: clock.tick(),
      observed: value,
      tracked: true,
    );
  }

  // Local edits first: compare what is here with what was last seen here.
  final secretsBefore = secretsOn();
  final keys = {...here.keys, ...next.keys};
  for (final key in keys) {
    if (!SyncPolicy.inScope(key, secrets: secretsBefore)) continue;
    final now = here[key];
    final record = next[key];
    if (lost.contains(key)) {
      if (record?.value case final shared?) {
        apply[key] = shared;
        next[key] = SyncRecord(
          value: shared,
          hlc: record!.hlc,
          observed: shared,
          tracked: true,
        );
      }
      continue;
    }
    if (mergeFor(key) case final merge? when now != null || record != null) {
      final known = record != null && record.tracked;
      final edited = known ? now != record.observed : now != null;
      final entry = shared.entries[key];
      final theirs = entry != null && (record == null || entry.hlc > record.hlc)
          ? entry
          : known
          ? null
          : record?.entry;
      final held = now != null && theirs?.value != now && holds(key, now);
      if ((edited || held) && theirs != null) {
        clock.receive(theirs.hlc);
        final merged = merge(
          base: known ? record.value : null,
          mine: now,
          theirs: theirs.value,
        );
        // Stamped even when it is what they have: later than both edits, so
        // every device ends on it.
        stampLocal(key, merged);
        if (merged != now) apply[key] = merged;
        continue;
      }
    }
    if (record == null) {
      // A key the document already has but this device never synced: it is
      // joining, and the merge below lets the shared value win.
      if (now != null && !shared.entries.containsKey(key)) {
        stampLocal(key, now);
      }
    } else if (!record.tracked) {
      // First contact with an entry another device wrote: theirs wins.
      if (record.value != now) apply[key] = record.value;
      next[key] = SyncRecord(
        value: record.value,
        hlc: record.hlc,
        observed: record.value,
        tracked: true,
      );
    } else if (now != record.observed) {
      stampLocal(key, now);
    }
  }

  // Then the server's document, per key by clock.
  // Secrets last, so a document that switches them on in the same round has
  // its switch merged before the secrets it gates are considered.
  final incoming = shared.entries.keys.toList()
    ..sort((a, b) {
      final sa = a.startsWith(SyncKeys.secret) ? 1 : 0;
      final sb = b.startsWith(SyncKeys.secret) ? 1 : 0;
      return sa != sb ? sa - sb : a.compareTo(b);
    });
  for (final key in incoming) {
    final entry = shared.entries[key]!;
    final record = next[key];
    if (record != null && !(entry.hlc > record.hlc)) continue;
    clock.receive(entry.hlc);
    // A merged key this round only just brought into scope waits for the
    // next: [local] was collected without it, so what is here is not known
    // yet, and writing theirs would replace it unseen.
    final inScope =
        SyncPolicy.inScope(key, secrets: secretsOn()) &&
        (mergeFor(key) == null ||
            SyncPolicy.inScope(key, secrets: secretsBefore));
    if (inScope) {
      final current = apply.containsKey(key) ? apply[key] : here[key];
      if (current != entry.value) {
        apply[key] = entry.value;
      } else {
        apply.remove(key);
      }
    }
    next[key] = SyncRecord(
      value: entry.value,
      hlc: entry.hlc,
      observed: inScope ? entry.value : record?.observed,
      tracked: inScope,
    );
  }

  // Secrets switched off — here or by another device — leave the document.
  if (!secretsOn()) {
    next.removeWhere((key, _) => key.startsWith(SyncKeys.secret));
    apply.removeWhere((key, _) => key.startsWith(SyncKeys.secret));
  }

  final document = SyncDocument({
    for (final MapEntry(:key, :value) in next.entries) key: value.entry,
  });
  return Reconciled(
    state: next,
    apply: apply,
    document: document,
    upload: !document.sameAs(shared),
  );
}
