import 'dart:async';

import 'hlc.dart';
import 'sync_cipher.dart';
import 'sync_document.dart';
import 'sync_reconciler.dart';

/// Where the sealed document lives — Matrix account data in the app, a map in
/// tests.
abstract interface class SyncChannel {
  /// The account's key-backup secret, or null while this device cannot read
  /// the backup.
  Future<String?> backupSecret();

  /// The contents of account-data [type] as this device last received it,
  /// or null.
  Map<String, Object?>? read(String type);

  /// The contents of account-data [type] as the homeserver holds it now, or
  /// null when it holds none. Asked only when what [read] gives does not fit
  /// together, in case this device's copy is behind.
  Future<Map<String, Object?>?> fetch(String type);

  Future<void> write(String type, Map<String, Object?> content);
}

/// This device's side: what it holds now, what it remembers sharing, and how
/// to take in what another device wrote.
abstract interface class SyncLocal {
  /// Every value device sync may share, keyed by sync key.
  Map<String, String> collect();

  /// Keys whose value here was lost rather than removed. A round leaves them
  /// out as edits and gives this device the shared value back.
  Set<String> get lost;

  /// How [key] is put together when two devices edited it at once, or null
  /// where the later edit wins.
  SyncMerge? mergeFor(String key);

  /// See [SyncHold].
  bool holds(String key, String value);

  /// See [SyncExpiry].
  bool expired(String key, String? value, Hlc? hlc);

  Map<String, SyncRecord> loadState();
  void saveState(Map<String, SyncRecord> state);

  /// Writes what the shared document asks for. A null value removes.
  Future<void> apply(Map<String, String?> changes);
}

/// How the last round went.
enum SyncOutcome {
  /// Nothing to do, or done.
  synced,

  /// This device cannot read the key backup, so it has no key.
  noKey,

  /// The shared document is sealed with a key this device does not have —
  /// another backup. Overwriting it would cut the other devices off.
  otherKey,

  /// The shared document is damaged or forged. Not applied.
  corrupt,

  /// Some parts of the document have not arrived yet. Rounds keep checking,
  /// and a document that stays broken is rewritten from this device's view.
  waiting,

  /// The homeserver refused or could not be reached.
  failed,
}

/// Runs sync rounds one at a time.
class DeviceSync {
  DeviceSync({
    required this.channel,
    required this.local,
    required String deviceId,
    int Function()? now,
    this.repairAfter = const Duration(minutes: 2),
  }) : _now = now ?? _wallClock,
       _clock = HlcClock(deviceId, now: now);

  final SyncChannel channel;
  final SyncLocal local;

  /// How long the homeserver may hold a document whose parts do not fit
  /// together before this device rewrites it. Long enough for a device in the
  /// middle of writing its parts to finish.
  final Duration repairAfter;

  final int Function() _now;
  final HlcClock _clock;
  Future<SyncOutcome> _tail = Future.value(SyncOutcome.synced);
  bool _clockSeeded = false;

  /// The revision of the broken document last seen, and since when.
  String? _brokenRev;
  int _brokenSince = 0;

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;

  /// Runs a round after the one in flight. [replace] seals this device's view
  /// over a document it cannot open — the user's explicit way out of
  /// [SyncOutcome.otherKey] and [SyncOutcome.corrupt]. [repair] rewrites a
  /// document whose parts do not fit together without waiting [repairAfter]:
  /// what "Sync now" asks for.
  Future<SyncOutcome> run({bool replace = false, bool repair = false}) =>
      _tail = _tail.then((_) => _round(replace: replace, repair: repair));

  Future<SyncOutcome> _round({
    required bool replace,
    required bool repair,
  }) async {
    try {
      final secret = await channel.backupSecret();
      if (secret == null) return SyncOutcome.noKey;
      final cipher = await SyncCipher.fromBackupSecret(secret);

      final state = local.loadState();
      if (!_clockSeeded) {
        // A restart must not issue stamps older than ones already shared.
        for (final record in state.values) {
          _clock.receive(record.hlc);
        }
        _clockSeeded = true;
      }

      SyncDocument? remote;
      var manifest = channel.read(kSyncEventType);
      var rewrite = false;
      if (manifest != null && manifest.isNotEmpty) {
        try {
          try {
            remote = await cipher.open(
              manifest,
              (i) => channel.read('$kSyncEventType.$i'),
            );
          } on SyncOpenException catch (e) {
            if (e.failure != SyncOpenFailure.incomplete) rethrow;
            // This device's copy may be behind the server's: ask for it.
            final fetched = await _fetchSealed();
            manifest = fetched.manifest;
            remote = manifest == null || manifest.isEmpty
                ? null
                : await cipher.open(
                    manifest,
                    (i) => i < fetched.parts.length ? fetched.parts[i] : null,
                  );
          }
          _brokenRev = null;
        } on SyncOpenException catch (e) {
          switch (e.failure) {
            case SyncOpenFailure.incomplete:
              // The server itself holds parts that do not fit together: a
              // device stopped halfway through writing them, or two devices
              // wrote at once. Give a writer in progress time to finish, then
              // rewrite the document from this device's view — the other
              // devices merge their own edits back in on their next round.
              final rev = manifest?['rev']?.toString();
              final now = _now();
              if (rev != _brokenRev) {
                _brokenRev = rev;
                _brokenSince = now;
              }
              final waited = now - _brokenSince >= repairAfter.inMilliseconds;
              if (!repair && !waited) return SyncOutcome.waiting;
              rewrite = true;
              remote = null;
            case SyncOpenFailure.otherKey when !replace:
              return SyncOutcome.otherKey;
            case SyncOpenFailure.corrupt when !replace:
              return SyncOutcome.corrupt;
            case SyncOpenFailure.otherKey || SyncOpenFailure.corrupt:
              remote = null;
          }
        }
      }

      final result = reconcile(
        state: state,
        local: local.collect(),
        remote: remote,
        clock: _clock,
        lost: local.lost,
        mergeFor: local.mergeFor,
        holds: local.holds,
        expired: local.expired,
      );
      if (result.apply.isNotEmpty) await local.apply(result.apply);
      if (!_sameState(state, result.state)) local.saveState(result.state);
      if (result.upload || rewrite || (replace && manifest != null)) {
        final sealed = await cipher.seal(result.document);
        // Parts first: a device that sees the new manifest must find them.
        for (var i = 0; i < sealed.parts.length; i++) {
          await channel.write('$kSyncEventType.$i', sealed.parts[i]);
        }
        await channel.write(kSyncEventType, sealed.manifest);
        _brokenRev = null;
      }
      return SyncOutcome.synced;
    } on Object {
      return SyncOutcome.failed;
    }
  }

  /// The manifest and every part it names, straight from the homeserver —
  /// which may hold a newer manifest than this device has received.
  Future<({Map<String, Object?>? manifest, List<Map<String, Object?>?> parts})>
  _fetchSealed() async {
    final manifest = await channel.fetch(kSyncEventType);
    final count = manifest?['parts'];
    final parts = <Map<String, Object?>?>[];
    if (manifest != null && manifest['data'] is! String && count is int) {
      for (var i = 0; i < count; i++) {
        parts.add(await channel.fetch('$kSyncEventType.$i'));
      }
    }
    return (manifest: manifest, parts: parts);
  }

  static bool _sameState(Map<String, SyncRecord> a, Map<String, SyncRecord> b) {
    if (a.length != b.length) return false;
    for (final MapEntry(:key, :value) in a.entries) {
      if (b[key] != value) return false;
    }
    return true;
  }
}
