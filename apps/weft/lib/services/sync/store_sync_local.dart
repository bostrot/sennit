import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import '../../app/stores.dart';
import '../agenda/ics_calendar.dart' show mergeIcsLines;
import '../ai/person_memory.dart' show MemoryBook;
import '../now/now_marks.dart';
import '../todo/todo_marks.dart' show TodoSignals;
import '../todo/todo_store.dart';
import 'accepted_requests.dart';

/// Device sync's view of this device: the settings table (the to-do list
/// among it, one row per entry), the merge verdicts,
/// the per-chat send network, unsent drafts and — while their switch is on —
/// the keychain.
///
/// Reads everything and lets `reconcile` find what changed by comparison, so
/// no screen that writes a setting has to know sync exists.
class StoreSyncLocal implements SyncLocal {
  StoreSyncLocal(
    this._stores, {
    required this.onSettingsChanged,
    required this.onMergesChanged,
    this.onDraftsChanged,
    this.chats = _noChats,
    this.now = DateTime.now,
  });

  static Iterable<Chat> _noChats() => const [];

  final WeftStores _stores;

  /// Tells settings-derived providers to re-read.
  final void Function() onSettingsChanged;

  /// Tells the repository to rebuild its identity graph from the store.
  final void Function() onMergesChanged;

  /// Tells the inbox to re-read the drafts.
  final void Function()? onDraftsChanged;

  /// The chats as this device has them, to name an answer from the start tab
  /// the way the others do.
  final Iterable<Chat> Function() chats;

  final DateTime Function() now;

  /// Where a draft sits in the settings table — see `DraftsNotifier`.
  static const String draftPrefix = 'draft.';

  /// The keychain values that travel with [WeftSettings.syncSecrets] on. The
  /// MCP tunnel token is missing on purpose: it opens this one device.
  static const List<String> secretNames = [
    SecretStore.llmApiKey,
    SecretStore.embeddingApiKey,
    SecretStore.transcriptionApiKey,
    SecretStore.homeAssistantToken,
    SecretStore.paperlessToken,
    SecretStore.calendarIcsUrl,
    SecretStore.personMemory,
  ];

  String? _secret(String name) => switch (name) {
    SecretStore.llmApiKey => _stores.llmApiKey,
    SecretStore.embeddingApiKey => _stores.embeddingApiKey,
    SecretStore.transcriptionApiKey => _stores.transcriptionApiKey,
    SecretStore.homeAssistantToken => _stores.homeAssistantToken,
    SecretStore.paperlessToken => _stores.paperlessToken,
    SecretStore.calendarIcsUrl => _stores.calendarIcsUrl,
    SecretStore.personMemory => _stores.personMemory,
    _ => null,
  };

  Future<void> _writeSecret(String name, String? value) => switch (name) {
    SecretStore.llmApiKey => _stores.setLlmApiKey(value),
    SecretStore.embeddingApiKey => _stores.setEmbeddingApiKey(value),
    SecretStore.transcriptionApiKey => _stores.setTranscriptionApiKey(value),
    SecretStore.homeAssistantToken => _stores.setHomeAssistantToken(value),
    SecretStore.paperlessToken => _stores.setPaperlessToken(value),
    SecretStore.calendarIcsUrl => _stores.setCalendarIcsUrl(value),
    SecretStore.personMemory => _stores.setPersonMemory(_withRooms(value)),
    _ => Future<void>.value(),
  };

  /// The memory as it arrived, with the rooms this device knows and an older
  /// app dropped; see [MemoryBook.withRoomsOf]. The very same text when there
  /// are none, so that two devices do not keep answering each other.
  String? _withRooms(String? blob) {
    final book = MemoryBook.decode(blob);
    final next = book.withRoomsOf(MemoryBook.decode(_stores.personMemory));
    return identical(next, book) ? blob : next.encode();
  }

  @override
  Set<String> get lost => {
    for (final name in _stores.lostSecrets)
      if (secretNames.contains(name)) SyncKeys.secret + name,
  };

  /// The calendar links are a list in one value: a link added on the phone
  /// and one added on the desktop are both kept. So are the accepted requests,
  /// and what was learned about people.
  /// Two answers to one question of the start tab go by a rule of their own.
  @override
  SyncMerge? mergeFor(String key) => switch (key) {
    '${SyncKeys.secret}${SecretStore.calendarIcsUrl}' => mergeIcsLines,
    '${SyncKeys.setting}${WeftSettings.acceptedRequests}' =>
      mergeAcceptedRequests,
    _usageStats => _mergeUsageStats,
    '${SyncKeys.secret}${SecretStore.personMemory}' => MemoryBook.merge,
    _ when key.startsWith(_nowMark) => NowMarkStore.merge,
    // Each device may have seen a message the other has not.
    _ when key.startsWith(_todoSignal) => TodoSignals.mergeRows,
    _ => null,
  };

  static const String _usageStats =
      '${SyncKeys.setting}${WeftSettings.usageStats}';

  /// A no to usage statistics wins on every device, whenever it was said.
  static String? _mergeUsageStats({
    String? base,
    String? mine,
    String? theirs,
  }) => (mine ?? base) == 'false' || theirs == 'false' ? 'false' : theirs;

  @override
  bool holds(String key, String value) =>
      key == _usageStats && value == 'false';

  static const String _nowMark = SyncKeys.setting + NowMarkStore.prefix;
  static const String _todoSignal = SyncKeys.setting + TodoStore.signalPrefix;

  @override
  bool expired(String key, String? value, Hlc? hlc) =>
      key.startsWith(_nowMark) &&
      NowMarkStore.isOver(
        value,
        now(),
        removedAt: hlc == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(hlc.wall),
      );

  @override
  Map<String, String> collect() {
    // The to-do list in rows before it is first shared, so it never leaves
    // in the old one-blob shape.
    final settings = _stores.settings;
    final moved = TodoStore.migrate(settings);
    if (NowMarkStore.tidy(settings, chats(), now()) || moved) {
      onSettingsChanged();
    }
    final out = <String, String>{};
    for (final MapEntry(:key, :value) in _stores.settings.all().entries) {
      if (SyncPolicy.syncsSetting(key) &&
          (!key.startsWith(NowMarkStore.prefix) ||
              NowMarkStore.isShared(key))) {
        out[SyncKeys.setting + key] = value;
      }
      if (key.startsWith(draftPrefix)) {
        out[SyncKeys.draft + key.substring(draftPrefix.length)] = value;
      }
    }
    for (final d in _stores.identity.loadDecisions()) {
      out[SyncKeys.merge + d.pair] = '${d.verdict}|${d.source}';
    }
    for (final MapEntry(:key, :value)
        in _stores.identity.loadSendNetworks().entries) {
      out[SyncKeys.chatNetwork + key] = value.id;
    }
    if (_stores.settings.getBool(WeftSettings.syncSecrets)) {
      for (final name in secretNames) {
        final value = _secret(name);
        if (value != null && value.isNotEmpty) {
          out[SyncKeys.secret + name] = value;
        }
      }
    }
    return out;
  }

  @override
  Map<String, SyncRecord> loadState() {
    final out = <String, SyncRecord>{};
    for (final row in _stores.syncState.load()) {
      try {
        out[row.key] = SyncRecord(
          value: row.value,
          hlc: Hlc.parse(row.hlc),
          observed: row.observed,
          tracked: row.tracked,
        );
      } on FormatException {
        // A row this build cannot read is forgotten; the next round treats
        // the key as one it has never shared and takes the shared value.
        continue;
      }
    }
    return out;
  }

  @override
  void saveState(Map<String, SyncRecord> state) {
    _stores.syncState.replaceAll([
      for (final MapEntry(:key, :value) in state.entries)
        (
          key: key,
          value: value.value,
          hlc: value.hlc.toString(),
          observed: value.observed,
          tracked: value.tracked,
        ),
    ]);
  }

  @override
  Future<void> apply(Map<String, String?> changes) async {
    var settings = false;
    var merges = false;
    var drafts = false;
    for (final MapEntry(:key, :value) in changes.entries) {
      if (key.startsWith(SyncKeys.setting)) {
        final name = key.substring(SyncKeys.setting.length);
        if (value == null) {
          _stores.settings.remove(name);
        } else {
          _stores.settings.setString(name, value);
        }
        settings = true;
        // The repository holds the accepted requests in memory.
        if (name == WeftSettings.acceptedRequests) merges = true;
        // It says which chat left, which the verdict alone does not.
        if (name.startsWith(WeftSettings.separatedPrefix)) merges = true;
      } else if (key.startsWith(SyncKeys.merge)) {
        // Verdicts are never deleted, only overruled; a null is ignored.
        final parts = value?.split('|');
        if (parts == null || parts.length != 2) continue;
        _stores.identity.saveDecision((
          pair: key.substring(SyncKeys.merge.length),
          verdict: parts[0],
          source: parts[1],
          decidedAt: DateTime.now().toUtc(),
        ));
        merges = true;
      } else if (key.startsWith(SyncKeys.chatNetwork)) {
        _stores.identity.setSendNetwork(
          key.substring(SyncKeys.chatNetwork.length),
          value == null ? null : ChatNetwork.fromId(value),
        );
        merges = true;
      } else if (key.startsWith(SyncKeys.draft)) {
        final name = draftPrefix + key.substring(SyncKeys.draft.length);
        if (value == null) {
          _stores.settings.remove(name);
        } else {
          _stores.settings.setString(name, value);
        }
        drafts = true;
      } else if (key.startsWith(SyncKeys.secret)) {
        final name = key.substring(SyncKeys.secret.length);
        if (secretNames.contains(name)) await _writeSecret(name, value);
        settings = true;
      }
    }
    if (settings) onSettingsChanged();
    if (merges) onMergesChanged();
    if (drafts) onDraftsChanged?.call();
  }
}
