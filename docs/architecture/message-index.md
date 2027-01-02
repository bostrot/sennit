---
type: architecture
title: Message Index
created: 2026-12-23
tags:
  - storage
  - encryption
  - search
related:
  - '[[Encrypted Backup and Restore]]'
  - '[[Multi-Device]]'
---

# Message Index

`weft/weft.db` in the app's support directory holds what Sennit adds to
Matrix: merged contacts, settings, saved messages, transcripts and the search
index with the text of every message it has seen. It is one SQLite file,
encrypted as a whole. `packages/weft_store` owns it; `openIndexFile` in
`index_file_native.dart` is the only way in for the app and for every
background start.

## Encryption

SQLite3MultipleCiphers, which the app already links for the Matrix database,
with ChaCha20-Poly1305 for every page. The write-ahead log is encrypted with the
same key, and temporary data stays in memory (`SQLITE_TEMP_STORE=2`). Full-text
search works as before, because SQLite decrypts below it. The connection keeps
16 MB of decrypted pages in memory; with SQLite's default of 2 MB a search in
a large index would decrypt the same pages again each time.

`packages/weft_store/benchmark/index_encryption_benchmark.dart` measures the
conversion, opening, searching and paging with and without encryption.

## The key

256 random bits, made on the device on first use, used directly as the
cipher's key. `KeychainIndexKeys` keeps it:

| Platform | Where | Notes |
| --- | --- | --- |
| iOS, macOS | Keychain | Readable from the first unlock after a restart on, so a background start on a locked phone works. A Mac opens this keychain only to an app signed with an access group and a profile that allows it; see [RELEASING.md](../RELEASING.md) for the download. Without them (a build of your own) nothing is encrypted and Settings → Chats → Storage and media says so. |
| Android | Keystore, in an area of its own | The storage plugin erases an area after a failed read unless told not to; this one is told not to. |
| Windows | DPAPI | All of the app's secrets share one file; see below. |
| Linux | Secret service | Without one there is nowhere to keep a key and the index is not encrypted. Settings → Chats → Storage and media says so. |

The storage plugin does not say when it could not look. `DeviceStorage` does,
for every secret and not only this key: `SecretsBusy` when the store is there
and does not answer, `SecretServiceMissing` when there is none.

- **Windows.** The plugin takes a file it cannot read for an empty one, and its
  next write would replace every secret with the one it writes. `SecretsFile`
  therefore reads the file itself, lets the plugin work on what it read, and
  replaces the file in one step. A file another program holds is waited for,
  for three seconds, and then counts as not answering. Changes are made under a
  lock (`weft/secrets.lock`) that holds between processes too. A copy, encrypted
  as the original is, sits beside the index. It replaces a file that is gone or
  damaged, and gives back either database key when the file lacks it; a key
  counts as missing only when the copy could be read and lacks it as well. It is
  brought up to date with every database key written and at each start. A
  file or copy that does not decrypt is kept as `weft/secrets.damaged.<time>`
  for seven days, because it may be the last with a key; a file goes at once
  when the copy gave both keys back. Erasing everything removes them all.
- **Erasing everything, on Windows and Linux.** The store may be held or missing
  then. `weft/secrets.erase` notes that erasing is owed. While it is there,
  every entry but the database keys reads as gone, and whoever writes one
  finishes the erasing first, so it never takes a new sign-in's secrets. The
  next start finishes it too.
- **When the erasing is stopped half way,** by a full disk, a held file or a kill,
  `weft/weft.db.erase-<sign-in>` notes, on every platform, that it is owed. It
  is made before anything goes and removed when everything is gone; every other
  part is erased even when one fails. While it is there no session opens and the
  app asks to try again in place of the sign-in. The next start of the app
  finishes it, the Matrix database, the index and the secrets, before it reads
  any of them; a background start leaves it to the app. Whoever finishes it looks
  for the note again under the index's lock and does nothing when another window
  was faster.
- **Whose data it is.** `<sign-in>` is a hash of the account, its device and its
  access token. The Matrix database goes only while the sign-in stored in it has
  the same one. Somebody who has signed in since, in an older version that does
  not know the note, has another token and stays signed in with every message
  key, also on the same account and device. The index and the secrets are erased
  all the same: they are not told apart, and most of the index comes back from
  the Matrix database.
- **A Matrix database that cannot be emptied** is deleted and a new one takes its
  place under the running client, only when the removal was asked for. A sign-in
  that comes back as another device fails instead, and changes nothing.
- **Linux.** The session bus is asked whether `org.freedesktop.secrets` runs or
  would be started on demand. If neither, the app starts without its stored
  secrets and keeps them noted as kept, so device sync does not remove them
  elsewhere. A locked keyring, or one that fails to start, is one that does not
  answer. A keyring that runs only while its own app is open counts as missing
  until then.

What moves with a device:

| | Index | Key | Result |
| --- | --- | --- | --- |
| Encrypted computer backup to a new iPhone | yes | yes | Everything is there. |
| iCloud backup to a new iPhone | yes | no | See *When it does not open*. |
| Any backup back onto the same iPhone | yes | yes | Everything is there. |
| App deleted and installed again | no | iOS may keep it | A new index. |
| New Android device | no | no | A new index. |

The rows about Apple's backups follow Apple's Platform Security guide
("Keybags for Data Protection", "iCloud Backup security"). Direct transfer from
iPhone to iPhone is not described there.

Merged contacts, saved messages and settings reach another device through
device sync or a `.sennit` backup, which is read and written through SQL and
does not depend on how the file is stored.

## Encrypting an index from an earlier version

Done by the app at start, never by a background start, under a lock that holds
between isolates and processes:

1. Make a key, store it and read it back.
2. Fold the write-ahead log in and take the file exclusively. If another
   connection has it open, leave it for the next start.
3. `VACUUM INTO` an encrypted `weft.db.new`. It is encrypted as it is written.
4. Check it: integrity, schema, row counts of every table, every row of the
   small tables and samples of the large ones. Flush it to disk.
5. Rename `weft.db` to `weft.db.old` and `weft.db.new` to `weft.db`.
6. Open the encrypted file, write, read and search once, then delete
   `weft.db.old`.

A stop at any point leaves either the original or the checked copy, and the
next start carries on from there. When a step fails, on a full disk for
example, the original stays in use and the app tries again twelve hours later at
the earliest. After two seconds a progress screen appears.

Deleting the original is what an app can do. Flash storage may keep remnants of
a deleted file until it reuses the space.

## When it does not open

- **The key store does not answer or is missing**
  (`IndexKeyUnavailableException`), or says
  nothing for ten seconds: the app waits and keeps asking. After twenty seconds
  it says so and offers to try again or to send the debug log, and nothing that
  would delete data. No key is made and nothing is changed. The session starts
  only once the index is open, so everything that depends on it starts then,
  without a restart. Chats are not shown before that: the app lock, muted chats
  and whether to send read receipts are in the index, and the key of the Matrix
  database is in the same key store.
- **The key is missing or does not fit** (`IndexUnreadableException`): the app
  says what comes back from the server, what comes back with device sync or a
  backup, and what does not. A new index starts only when the user chooses it.
  The old file is kept for thirty days as `weft.db.unreadable-<time>`.

A version from before encryption cannot open an encrypted index. It shows its
start error and leaves the file alone; updating again opens it.

### Pushes while it does not open

A background start asks again for as long as its wake-up lasts (`WaitingPushes`
in `waiting_pushes.dart`). Until then one notification without a sound says
"New message", with no name or text, however many there are; the pushes are
written down by their room and event ids only. A start that failed for another
reason is tried again too. Where pushes start it, the next push does so, two
seconds after the last try at the earliest (`SharedOpening`). The built-in
connection gets no pushes, so it tries again by itself (`KeepTrying`): after 15
seconds, then after twice as long each time, up to every five minutes, or
every minute while the key store is silent, until it is open or the app takes
over. A push that meets another process with the Matrix client is written down
before it waits for that one, and joins the notification above if nobody takes
it. No background start sets an
index aside or starts the keychain over: a keychain that refuses is one that
does not answer. When the index opens, in the
app or in a later background start, that notification goes and each push is
decided on as usual: shown properly, or not at all when the chat is muted or
read. A call cannot ring in that time, because reading the call needs the
Matrix database.
