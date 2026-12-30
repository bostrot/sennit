/// Prefixes that say what kind of thing a sync key names.
abstract final class SyncKeys {
  /// A row of the `settings` table, by its key.
  static const String setting = 's:';

  /// A merge verdict, by its order-independent pair key.
  static const String merge = 'm:';

  /// The network a chat sends on, by chat id.
  static const String chatNetwork = 'c:';

  /// A keychain value — an API key, the person notes — by its keychain name.
  /// Only ever present while [SyncPolicy.secretsGate] is on.
  static const String secret = 'x:';

  /// What was typed into a chat and not sent yet, by chat id.
  static const String draft = 'd:';
}

/// What travels between devices and what stays on the one it was set on.
///
/// An allowlist by prefix plus the exceptions inside those prefixes, rather
/// than "everything but": a setting added next year that describes this
/// device — a permission asked, a token registered, a model downloaded — must
/// not start syncing because nobody remembered to list it. A synced setting
/// someone forgot to list only fails to sync, which is the cheaper mistake.
abstract final class SyncPolicy {
  /// Whether keychain values sync. A synced setting itself, so turning it off
  /// on one device takes the secrets out of the shared document for all of
  /// them instead of the next device with it on putting them back.
  static const String secretsGate = 'sync.secrets';

  static const List<String> _syncedPrefixes = [
    'appearance.',
    'rail.',
    'composer.',
    'merge.',
    'transcribe.',
    'search.',
    'privacy.',
    'agenda.',
    'inbox.',
    'status.',
    'integrations.',
    'ai.',
    'notify.',
    // Messages hidden on this account only, one row each.
    'hidden.',
    // Saved messages, one row each.
    'saved.',
    // Broadcast lists and what was sent to them, one row each.
    'broadcast.',
    // The to-do list, one row per entry, and its switches.
    'todo.',
    // Labels on chats.
    'labels.',
    // Snoozed chats, one row each.
    'snooze.',
    // The reactions sent lately and the skin tone the picker uses.
    'reactions.',
    // Message requests the user accepted on a bridged network.
    'requests.',
    // Who was put off or put away on the Now start tab, one row per question:
    // ids and times, no names and no words.
    'now.mark.',
    // Which tips were shown and answered, and whether there are any. What
    // speaks for one (`tip_signs.`) and the queue (`attention.`) are the
    // device's own.
    'tips.',
  ];

  static const Set<String> _localPrefixes = {
    // Widgets and watch faces are surfaces of one device.
    'privacy.snapshot_',
    // Where the AI runs: Sennit AI and downloaded models are this device's.
    'ai.source',
    // Where the inbox was left — its rail entry, quick filter and label: each
    // device opens on what was last looked at on it.
    'inbox.last_',
  };

  static const Set<String> _localKeys = {
    // A downloaded model is a file on this device.
    'transcribe.local_model',
    'search.local_model',
    'ai.on_device_model',
    'ai.on_device_mobile_data',
    // Sennit AI is paid for by this device's store account.
    'ai.sennit_ai',
    // The OS gives each install one permission prompt, and each device
    // registers its own pusher.
    'notify.permission_asked',
    'notify.task_asked',
    'notify.push_gateway',
    'notify.push_key',
    // Which gateway wakes this device, and what this one knows of its own
    // connection. Shared, a phone took over "my own gateway" from another
    // without its address, and no push reached it.
    'notify.push_mode',
    'notify.connection_migrated',
    'notify.connection_relies_on_push',
    // Bookkeeping for reminders this device scheduled with its OS.
    'notify.reply_reminder_ledger',
    'notify.reply_reminders_queued',
    // What the model said about messages this device was waiting on — words
    // drawn from the chats, kept where they were asked.
    'notify.reply_reminder_ai',
    // Occasion reminders this device queued with its OS. Which greetings were
    // prepared is synced, so a second device does not prepare them again.
    'notify.occasions_queued',
    // Greetings this device is just sending.
    'notify.occasions_sending',
    // What this device saw of the user's own reactions; the reactions
    // themselves sync through Matrix.
    'notify.own_reactions',
    // The to-do list as one blob, from before it was one row per entry. Each
    // device splits its own into rows; shared whole, two devices' lists would
    // overwrite each other.
    'todo.items',
  };

  /// Whether the `settings` row [key] is shared between devices.
  static bool syncsSetting(String key) {
    if (key == secretsGate) return true;
    if (_localKeys.contains(key)) return false;
    if (_localPrefixes.any(key.startsWith)) return false;
    return _syncedPrefixes.any(key.startsWith);
  }

  /// Whether this device reads and writes the document entry [docKey].
  static bool inScope(String docKey, {required bool secrets}) {
    if (docKey.startsWith(SyncKeys.setting)) {
      return syncsSetting(docKey.substring(SyncKeys.setting.length));
    }
    if (docKey.startsWith(SyncKeys.secret)) return secrets;
    return docKey.startsWith(SyncKeys.merge) ||
        docKey.startsWith(SyncKeys.chatNetwork) ||
        docKey.startsWith(SyncKeys.draft);
  }
}
