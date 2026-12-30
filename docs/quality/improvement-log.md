# Improvement log

One line per shipped daily improvement, newest last, in the form
`- <yyyy-mm-dd> · <area> · <one-line change> · <PR link>`. The two sections
under it are what later runs read before choosing: what reviews have taught,
and what was noticed but not done.

## Shipped

- 2026-11-16 · User experience · A jump-to-latest button appears in a chat once you scroll up into older messages · https://github.com/bostrot/sennit/pull/3
- 2026-11-17 · Accessibility · The Mac search field's clear button is a 24pt target and speaks the reader's language · https://github.com/bostrot/sennit/pull/4
- 2026-11-18 · Localization · Reply quotes, link cards, statuses and the message sheet are read out (and the quote drawn) in the app's language; the l10n audit now sees inside `semanticsSentence` · https://github.com/bostrot/sennit/pull/5

- 2026-11-19 · User experience · ⌘↓ (Mac) / Ctrl+End (Windows, Linux) jumps back to the newest message in the open conversation, without taking the key from a half-written draft · https://github.com/bostrot/sennit/pull/8

- 2026-11-20 · Bug fix · Older history asked for from inside layout waits for the frame to finish, so reaching the top of a chat no longer rebuilds it mid-frame · https://github.com/bostrot/sennit/pull/9

- 2026-11-23 · Localization · The share sheet's title, summary line ("Reading 3 files…", "2 files", "Nothing to send", the quoted text), "via WhatsApp" and the networks a screen reader hears on each row follow the app's language · https://github.com/bostrot/sennit/pull/29

- 2026-11-24 · User experience · Escape empties the Mac toolbar's search field (and leaves it once empty), and the field's clear button shows up while you type instead of only after a focus change · https://github.com/bostrot/sennit/pull/35

- 2026-11-25 · Feature · Tapping a contact's profile picture opens it full screen, uncropped and zoomable, fetched larger from the homeserver's thumbnail API · https://github.com/bostrot/sennit/pull/48

- 2026-11-26 · Localization · File sizes use the reader's decimal mark ("2,4 MB" in German, Spanish, French and Portuguese) in file bubbles, upload progress, the attach preview, the media viewer, the share sheet, the backup screen and the "too large" error · https://github.com/bostrot/sennit/pull/82

- 2026-11-27 · User experience · The jump-to-latest button counts the messages that arrived while you were scrolled up, as a badge and in its spoken name · https://github.com/bostrot/sennit/pull/94

- 2026-11-30 · Bug fix · In Arabic, unread badges read "99+" rather than "+99", and a photo album's last tile "+9" rather than "9+" · https://github.com/bostrot/sennit/pull/116

- 2026-12-01 · Accessibility · A profile picture's spoken label ("on Signal", "merged across 2 networks: …", "online") follows the app's language on profiles, call screens, search and pickers · https://github.com/bostrot/sennit/pull/128

- 2026-12-02 · Localization · The merged-chats screen's picker titles, its four confirmation toasts and every "{name} on {network}" (rows, toasts and screen-reader labels) follow the app's language · https://github.com/bostrot/sennit/pull/147

- 2026-12-03 · Feature · Tapping a matrix.to or `matrix:` link to a message scrolls to that message (in this chat or another), instead of landing at the bottom of its room · https://github.com/bostrot/sennit/pull/163

- 2026-12-04 · Bug fix · A chat muted for an hour from a notification shows as muted in the inbox, its menu, the selection bar and the profile, their Unmute lifts it, and the mark goes when the hour is up · https://github.com/bostrot/sennit/pull/174

- 2026-12-07 · Localization · A shared file the sheet leaves out ("too large to share — the limit is 100 MB", "could not be read") is named in the app's language, with its sizes in the reader's decimal mark · https://github.com/bostrot/sennit/pull/198

- 2026-12-08 · Feature · Muting a chat from its menu, the selection bar or the profile asks how long — 1 hour, 8 hours, 1 week or until you turn it back on · https://github.com/bostrot/sennit/pull/206

- 2026-12-09 · User experience · An open chat's menu (phone bar and Mac toolbar) offers Mute… or Unmute, so a busy chat can be silenced without going back to the inbox · https://github.com/bostrot/sennit/pull/217

- 2026-12-10 · Design / polish · A muted chat shows the inbox row's bell-off glyph after its name in the open chat's bar (phone and Mac), for a mute on the server or a timed one, and loses it when the mute ends · https://github.com/bostrot/sennit/pull/228

- 2026-12-11 · Feature · Copy message link: a message in a plain Matrix room offers its matrix.to link (with via servers) in the long-press sheet and the desktop menu; bridged, unsent and deleted messages do not · PR_LINK

- 2026-12-14 · User experience · A chat muted for 1 hour, 8 hours or a week says "Muted until 15:30" (or the day and time) on its profile, and in the bar glyph's tooltip and screen-reader label; a mute with no end stays plain "muted" · PR_LINK

- 2026-12-15 · Accessibility · A chat's row in the inbox and the Mac sidebar tells a screen reader (and the mute glyph's tooltip) "Muted until 15:30" for a timed mute, instead of only "muted" · PR_LINK

- 2026-12-16 · Localization · Lists of names inside a sentence (networks, typing names, poll voters, labels, block and backup messages) use the language's own separator: "、" in Chinese, "، " in Arabic · https://github.com/bostrot/sennit/pull/267

- 2026-12-17 · User experience · A voice note that can't be transcribed because no voice model or endpoint is set up says "Transcription not set up" with a Set up button (local models, or Pro where locked) instead of "Couldn't transcribe · Retry"; the line wraps instead of overflowing at large text · https://github.com/bostrot/sennit/pull/279

- 2026-12-18 · Bug fix · Tapping play on a voice message or audio file on Windows or Linux says "Sennit can't play audio on Windows yet" instead of doing nothing, and a failed download or decode is told in the reader's language rather than as an English exception · https://github.com/bostrot/sennit/pull/287

- 2026-12-21 · Feature · The mute sheet offers "For 1 day" between 8 hours and 1 week, muting the chat on this device for 24 hours · https://github.com/bostrot/sennit/pull/306

- 2026-12-22 · User experience · Swiping a photo up or down in the full-screen viewer closes it: the photo follows the finger, the black thins to the chat behind, and the picture flies back to its bubble from where it was let go; a zoomed photo still pans, a pinch still zooms · https://github.com/bostrot/sennit/pull/323
- 2026-12-23 · Localization · Times in the inbox, chats, calendar, search and everywhere else follow the device's 12/24-hour setting ("3:30 PM" instead of always "15:30"), and change with it when you come back to the app · https://github.com/bostrot/sennit/pull/332
- 2026-12-24 · Accessibility · On a Mac at the largest text size, a chat's second line (its networks, "typing…") and the search field's text are no longer cut by a toolbar of fixed height · https://github.com/bostrot/sennit/pull/346
- 2026-12-25 · Bug fix · A message that lands in the chat you are reading is marked read, so the other side sees its ticks and the badge does not come back when you leave; it waits while the app is in the background, locked, behind another page, or you are scrolled up · https://github.com/bostrot/sennit/pull/352
- 2026-12-30 · Feature · Searching in a chat marks the searched words inside the messages found, in captions and voice transcripts too, instead of only tinting the whole bubble · https://github.com/bostrot/sennit/pull/400

## Lessons from reviews

- 2026-11-16 · First run: there were no earlier `daily-improvement` pull
  requests, open or closed, so there is nothing to learn from yet.
- 2026-11-17 · No review comments yet; #3 was merged as opened. Practical
  note: a CI job that fails on `main` fails on every PR too, so before
  blaming a change, compare against the latest `main` run. Both #3 and #4
  were held up by `main`'s own CI (missing FFmpeg headers on the Linux
  runner, one unformatted file, one unused import), not by their changes.
- 2026-11-18 · Still no review comments; #4 merged as opened, and nothing
  has been closed unmerged. Before picking a backlog item, check it against
  `main`: the "scroll offset kept on a chat switch" entry had already been
  fixed by "Keep switching chats light" (`_startAtNewest` in
  `didUpdateWidget`), so it is struck below.

- 2026-11-19 · Still no review comments; #5 merged as opened, nothing
  closed unmerged. CI moved to GitHub-hosted runners (#7), so the "offline
  self-hosted runner" drafts of earlier runs should not recur. A fresh
  worktree has no generated `AppL10n`: run `flutter gen-l10n` in
  `apps/weft` before the first `flutter test`, or every test fails to load.

- 2026-11-20 · #8 merged with only CI notes; nothing closed unmerged. A
  flaky failure that comes and goes is worth chasing for its cause: the
  "loading older history mid-layout" bug hid behind the listener's
  wall-clock cooldown, failing about one run in five. A test that sets up
  the state directly (reader past the end, cooldown elapsed) made it fail
  every time.

- 2026-11-23 · #9 merged with only CI notes; nothing closed unmerged, and
  no issues open. Strings built in a helper method (`_title`, `_summary`)
  rather than passed straight to a `Text` are as invisible to the l10n audit
  as the ones passed through a parameter: grep a screen for `'[A-Z]` and
  `' and '` before trusting the audit's silence.

- 2026-11-24 · #29 merged with no review comments; nothing closed
  unmerged, no issues open. A widget that reads a controller's text in
  `build` without listening to it works in a test that pumps it fresh and
  fails in the app, whose parent never rebuilds: test the typing path
  (`enterText`, then `pump`), not only a controller created with text.

- 2026-11-25 · #35 merged with no review comments; nothing closed
  unmerged, no issues open. `main` is checked out in the main worktree, so
  `git checkout main` fails in a run's worktree: branch from `origin/main`
  instead. The image hook `weftAvatarImageOverride` (there for Sennit Web) is
  also the cleanest way to serve avatars from memory in a widget test.

- 2026-11-26 · #48 merged with no review comments; nothing closed
  unmerged, no issues open. A widget test that sets `MaterialApp.locale`
  also needs `supportedLocales: AppL10n.supportedLocales`, or the app
  quietly falls back to English and a localisation test passes or fails
  for the wrong reason.

- 2026-11-27 · #82 merged with no review comments; nothing closed
  unmerged, no issues open. A full local `flutter test` rewrites the store
  screenshots and `docs/images` (the `test/tools/` tests write them), and
  `dart format` with the newer local Flutter reformats files CI leaves
  alone: check `git status` after a full run and restore everything that
  isn't the change. To make an open chat re-read its timeline in a test,
  emit on `watchChats` (the real sync path, works on every surface) rather
  than reacting to a bubble, which the Mac surface does not open a sheet for.

- 2026-11-30 · #94 merged with no review comments; nothing closed
  unmerged, no issues open. A bidi bug is testable without goldens: find
  the `RenderParagraph` and compare `getBoxesForSelection` lefts of the
  sign and the digits — under the test font the boxes still follow the
  bidi algorithm. `loadGoldenFonts` plus a throwaway `test/tools` file is
  a quick way to render before/after images for the PR.

- 2026-12-01 · #116 merged with no review comments; nothing closed
  unmerged, no issues open. Before adding a key, look for one with the same
  English but check its translations: `chatOnNetwork` ("on {network}") is
  "über"/"via" (a message travelled through) in German and French, which is
  wrong for "where the person is" — hence a new `avatarOnNetwork`. And
  `WeftDesignStrings` already existed for package widgets; the avatar just
  had not been moved onto it.

- 2026-12-02 · #128 merged with no review comments; nothing closed
  unmerged, no issues open. A sheet's `ListView.builder` only builds what
  fits, so a widget test looking for a row further down finds nothing:
  type into the sheet's search field first, the way a user would, rather
  than scrolling or enlarging the view.

- 2026-12-03 · #147 merged with no review comments; nothing closed
  unmerged, no issues open. `ugrep` (what `grep` is here) treats
  `packages/weft_richtext/test/parse_test.dart` as binary and skips it
  silently, so a search for the tests covering a parser says "none": use
  `grep -a`, or let the failing run name them. Two existing tests there
  pinned the old "an event permalink is just its room" behaviour on purpose
  and had to be updated with the change.

- 2026-12-04 · #163 merged with no review comments; nothing closed
  unmerged, no issues open. Inside `testWidgets`, `package:clock`'s
  `clock.now()` is the fake-async clock, so a timed state ("muted for an
  hour") is testable end to end: write it with `clock.now()` in the test
  body, then `tester.pump(const Duration(hours: 1))` and watch it lapse.
  The UI audit's UI-04c/d ("Attach" 20 × 20, "Record voice message"
  16 × 16) are stale: both are 24–28pt on `main` now.

- 2026-12-07 · #174 merged with no review comments; nothing closed
  unmerged, no issues open. `dart format` with the local Flutter (3.47)
  also rewraps untouched lines elsewhere in a file it is pointed at
  (`l10n_labels.dart`'s `NumberFormat…symbols` chains): format only the
  changed files and put back any hunk that is not part of the change.

- 2026-12-08 · #198 merged with no review comments; nothing closed
  unmerged, no issues open. The log line #198 added still read `PR_LINK`:
  fill the link in with a follow-up commit once the PR exists, not "later".
  A plain `flutter pub get` with the machine's newer Flutter now fails
  outright (analyzer constraint), not just drifts: put
  `~/.cache/flutter-sdks/<.flutter-version>/bin` first on `PATH` (what
  `tool/ci_local.sh` does) before any `flutter`/`dart` command.

- 2026-12-09 · #206 merged with no review comments; nothing closed
  unmerged, no PRs or issues open. On the Mac, `find.byIcon` for a toolbar
  icon also finds the same icon in message hover actions: scope it with
  `find.descendant(of: find.byType(MacToolbar), …)`. Before blaming a local
  golden diff on the change, run the same golden on `main`; the Mac renders
  `chat_bar_narrow_360_de.png` 1.64% off either way.

- 2026-12-10 · #217 merged with no review comments; nothing closed
  unmerged, no PRs or issues open. A local `const group = …` in a test file
  shadows `group()` from flutter_test ("The method 'call' isn't defined for
  the type 'String'"). The Homebrew Flutter is newer than CI's; put
  `~/.cache/flutter-sdks/<.flutter-version>/bin` first on PATH in every
  shell, or pub resolution fails, and restore the `Package.resolved` that a
  different Flutter deletes.

- 2026-12-11 · #228 merged with no review comments; nothing closed
  unmerged, no issues open. Check before writing a new test file that the
  name is free: `message_link_test.dart` already existed (the inbound-link
  tests) and a heredoc overwrote it silently — `git status` showing it as
  `M` rather than `??` is the tell. In `LoadChatRepository`, chat *i*'s
  network is `[whatsapp, signal, telegram, matrix][i % 4]`, so
  `!load_3:example.org` is a plain Matrix room for a chat-level test.
- 2026-12-14 · #240 merged with no review comments; nothing closed
  unmerged, no open PRs. The one open issue (#247, APNs pusher rejected)
  is server-side push work, not a one-run app change. `flutter` on this
  Mac is newer than `.flutter-version` and `pub get` fails on the
  workspace's analyzer pin; put `~/.cache/flutter-sdks/<version>/bin`
  (which `tool/ci_local.sh` keeps) first on `PATH` before analyzing.

- 2026-12-15 · #252 merged with no review comments; nothing closed
  unmerged, no open PRs. The one open issue (#255, France on the App
  Store) is store and legal work, out of scope. A fresh worktree has no
  generated `AppL10n`: run `flutter gen-l10n` in `apps/weft` before the
  first `flutter test`, or every test fails to load with "'AppL10n' isn't
  a type".

- 2026-12-16 · #257 merged with no review comments; nothing closed
  unmerged, no open PRs; the one open issue (#255) is store work. When
  sweeping for a pattern such as `join(', ')`, do not pipe the grep through
  `head` while ARB hits share the output, and grep again for the argument on
  its own line: the first sweep here missed half the call sites (chat bar,
  poll voters, search, the block dialog's second checkbox) for both reasons.
  A widget shard that fails once in a test far from the change is worth
  reading before pushing again: `embedding_backfill_test`'s "database has
  already been closed" was a real race (`drainAll` reading `pending` after
  `dispose`), and the provider's `onEmbed` hook made it fail every time.

- 2026-12-17 · #267 merged with no review comments; nothing closed
  unmerged, no open `daily-improvement` PRs. Issue #268 (from a Windows
  user) had two parts; the transcription one fit a run, the Windows audio
  one did not (backlog). A reason kept only in a `Tooltip` is invisible on
  a phone, where nobody hovers: the bubble's English failure reason had
  been "shown" that way. A width-and-text-scale test (240 pt, German, 2×)
  found the bubble's existing Retry line overflowing by 150 px — run the
  same test against the old layout before assuming a new string caused it.

- 2026-12-18 · #279 merged with no review comments; nothing closed
  unmerged; open PRs are two drafts unrelated to this. An exception whose
  English message a widget shows with `'$e'` is a hard-coded literal the
  l10n audit cannot see (the voice player's "could not be downloaded" had
  been reaching every locale that way): grep for `replaceFirst('Exception: '`
  and `'$e'` in `showWeftMessage` calls. `just_audio` has no backend on
  Windows or Linux, which the pubspec alone does not tell you — check
  `pubspec.lock` for `just_audio_*` federated packages.

- 2026-12-21 · #287 merged with no review comments; nothing closed
  unmerged; the only open PR is an unrelated draft. The system `flutter`
  can be newer than CI's: with Flutter 3.50 `pub get` fails to resolve the
  workspace and `dart format` wraps lines differently. Put
  `~/.cache/flutter-sdks/<.flutter-version>/bin` first on `PATH` (the SDK
  `tool/ci_local.sh` clones) before any test, format or gen-l10n run, and
  undo the `Package.resolved` deletion a newer toolchain leaves behind.

- 2026-12-22 · #306 merged with no review comments; nothing closed
  unmerged. A `late final AnimationController _x = AnimationController(vsync:
  this)` that is only touched in `dispose` is first built there, and a
  ticker made from a deactivated element fails *every* test that opens the
  screen (38 of them here) — build controllers in `initState`. And
  `TestGesture.moveBy` sends zero timestamps, so a gesture's end velocity is
  always zero in a test: use `tester.flingFrom` when the speed matters.
  Before picking an audit item, check it against the code: UI-04c/d
  ("Attach" 20 × 20, "Record voice message" 16 × 16) are already 28 and 24
  on `main`, so the UI audit's open table is stale there.

- 2026-12-23 · #323 merged with no review comments; nothing closed
  unmerged; the open PRs are unrelated. Flutter's `MediaQuery` does not
  listen for the 12/24-hour setting (only metrics, text scale, brightness
  and accessibility features refresh it), so a widget reading
  `alwaysUse24HourFormatOf` stays stale after a change: `DeviceClock` asks
  again on resume. In a test, set `alwaysUse24HourFormatTestValue`, then
  send the lifecycle through `inactive`, `hidden` and back. `intl` writes a
  narrow no-break space (U+202F) before AM and PM, so compare after
  replacing it.

- 2026-12-24 · #332 merged with no review comments; nothing closed
  unmerged; the open PRs are two unrelated drafts. A backlog line can
  undersell its bug: "overflows at 2× text" read like a corner nobody
  reaches, since macOS has no text scale of its own, but the app's own Text
  size setting goes to 1.6× and it was already cut there. Probe at
  `kTextScaleMax` before ranking a large-text item. A `Scaffold` bar states
  its height without a context, so one that depends on the text size has to
  be wrapped where the scaffold is built (`macSizedToolbar`).

- 2026-12-25 · #346 merged with no review comments; nothing closed
  unmerged; the open PRs are two unrelated drafts. Reading the code for a
  backlog item (the unread divider) turned up a worse bug beside it: ask what
  a feature would rest on before building it. `TickerMode.valuesOf(context)`
  is the one signal for "is this screen showing": off in a tab behind another,
  under a full page, and since today under the app lock. zsh does not split
  `$FILES` into words, so `flutter test $FILES` fails to load one long name;
  use braces. Two runs of the same tests need the SDK on `PATH` each time,
  since no shell call keeps the last one's environment.

- 2026-12-30 · #398 is open as a draft without review comments; nothing
  closed unmerged. Two recognisers in one paragraph are two nodes for a
  screen reader, so a link must not be cut into styled pieces; plain text may
  be. `find.bySemanticsLabel` does not see a link inside a paragraph, since
  it has no widget of its own: use `find.semantics.byLabel`. A chat screen
  has two text fields once its search is open, and `find.byType(TextField)`
  finds the composer first. To hand something to every bubble, an inherited
  widget around the list (`SearchMarksScope`) keeps the change out of the
  screens that open pull requests are editing.

## Ideas backlog

- ~~**Count what arrived while scrolled up.**~~ Done 2026-11-27 (own
  messages from another device do not count). Left out: the count is not
  kept when the reader leaves the chat and comes back; the unread divider
  below would cover that.
  Was: The jump-to-latest button knows
  the reader is away from the bottom but not that anything new landed there.
  A small `UnreadBadge` on it for messages that arrived since they scrolled up
  is the natural second half. Where: `_syncRefresh` / `_announceIncoming` in
  `apps/weft/lib/features/chat/chat_view.dart` already see each arrival;
  `jump_to_latest_button.dart` would take a count. Open question: whether an
  own message sent from another device counts.
- ~~**A key for it on the desktop.**~~ Done 2026-11-19. Left out: a
  *Conversation ▸ Jump to Latest* entry in the Mac menu bar. A menu item with
  ⌘↓ as its key equivalent is handled by AppKit before Flutter sees the key, so
  it would take ⌘↓ from the composer's "caret to end" even mid-draft. It needs
  the item shown without a key equivalent, or a way to let AppKit pass it on.
  Was: Jump to latest has no shortcut. ⌘↓ is what
  other Mac messengers use; it would go through `shortcuts.dart` and
  `shortcuts_sheet.dart` as a `WeftGuardedAction` that reports itself disabled
  at the bottom, per the keyboard rules in `a11y-audit.md`.
- ~~**Timed mute from inside the app.**~~ Done 2026-12-08 (`MuteLength`,
  `showMuteSheet`, `muteChatFor`). ~~Left out: a "1 day" choice~~ — done
  2026-12-21 (`MuteLength.oneDay`, as Signal offers it). Still left: a timed
  mute does not follow the
  reader to their other devices — only a design with account data
  (`m.push_rules` cannot expire) could do that.
  Was: **Timed mute from inside the app.** "Mute for 1 hour" exists only as a
  notification action (`notification_actions.dart`); the inbox menu and the
  contact profile offer on/off only, although
  `NotificationPolicyNotifier.muteChat(until:)` and the "Muted for another …"
  line in Settings ▸ Notifications are already there. A 1 h / 8 h / until I
  turn it back on choice in `inbox_shell.dart` and `contact_profile.dart`.
  Open question: a timed mute is Sennit's own while a plain one is a Matrix
  push rule, so the menu has to be clear about which it writes.
  Found 2026-11-17: the inbox row's muted icon and the menu's Mute/Unmute
  choice read only `chat.muted` (the push rule), so a timed mute set there
  would leave the row looking unmuted and the menu offering "Mute" again.
  Both need to read `notificationPolicyProvider` too — why it is more than a
  menu entry.
  Half done 2026-12-04: the row, the menu, the selection bar and the profile
  now read both (`policyMutedProvider`, `isChatMuted`,
  `unmuteChatEverywhere` in `app/chat_mute.dart`), so what is left really is
  the menu entry — a "Mute for… 1 hour / 8 hours / until I turn it back on"
  choice writing `muteChat(until:)` for the timed ones.
- **An unread divider.** Opening a chat with unread messages lands at the
  bottom with no mark of where the new ones begin. Looked into 2026-12-25;
  one run, now that messages read live are marked read (before that the line
  would have sat above messages already seen). What it needs:
  - The read point per room, taken before anything marks the chat read. The
    inbox row (`open` in `inbox_shell.dart`) and the ⌘ keys in
    `shortcuts.dart` call `markRead` before `ChatView` exists, so `_open` is
    too late; `ChatView` already reads the chat itself, so those calls may be
    redundant.
  - `ownReadUpTo` plus the main-thread receipt and this session's `_readUpTo`
    in `matrix_chat_repository.dart`, whichever is latest. For a room marked
    unread by hand, `Room.fullyRead` instead: `markUnreadFrom` moves only that.
    Not the unread count, which is mentions only in some rooms and includes
    thread replies.
  - The line goes above the first message from someone else after that point,
    only once an older message is loaded, and never above one that arrived
    after opening. Albums, joins and deleted runs fold rows, so place it as
    `needsDayDivider` is placed.
  - Open question: whether opening should also scroll to it, or offer a jump.
- **A chat under the app lock still counts as open for notifications.**
  `OpenChats.isOpen` asks only whether the app is in the foreground, so a
  message for the open chat that lands while the PIN screen is up is not
  announced. Found 2026-12-25 by reading; not reproduced.
- ~~**Copy a link to a message.**~~ Done 2026-12-11 (see below). Was: There is no `matrix.to` permalink anywhere in
  the app. Only meaningful for unbridged Matrix rooms, so the action would
  have to hide itself on a bridged leg.
- ~~**Switching chats on the two-pane desktop keeps the old scroll offset?**~~
  Already fixed on `main`: `didUpdateWidget` sets `_startAtNewest`, and
  `_open` jumps to the newest message.
- **The rest of UI-04 and UI-05.** The search field's text box is 19pt tall
  inside its 24pt field (UI-04a, UI-05a/b); with the focus ring now painted
  over the field rather than inset, the `TextField` can take the full
  `MacMetrics.fieldHeight`. "Attach" and "Record voice message" (UI-04c/d) are
  in `chat_view.dart`'s composer; #3 has merged, so that file is free now.
- ~~**Escape empties the Mac search field.**~~ Done 2026-11-24, together with
  the clear button that never appeared while typing. Left out: Escape on the
  phone/tablet search screen (`features/search/`) and the in-conversation
  search bar still close rather than clear first; worth checking whether that
  is what people expect there before changing it.
- **A window per conversation on the Mac.** Element X for iOS added multiple
  windows on Mac and iPad in 26.04.1
  (https://newreleases.io/project/github/element-hq/element-x-ios/release/release%2F26.04.1).
  Far more than a run; worth a design note first.
- ~~**The merged-chats screen is still half English.**~~ Done 2026-12-02
  (`mergeHandleLabel`, `mergePickFirstTitle`, `mergePickSecondTitle`,
  `mergeDone`, `mergeKeptSeparate`, `mergeUnmerged`). The signal
  explanations had already moved to `mergeSignal`. Left out: the evidence
  list in the spoken proposal is still joined with ", " (see the Chinese
  `、` entry). Was: The merged-chats screen is still half English. The picker titles
  ("Merge which conversation?"), every snack bar ("Merged … with …. They are
  now one conversation.") and `handleLabel`'s "{name} on {network}" in
  `features/merge/merge_screen.dart` are literals the audit cannot see, because
  they reach the screen through a parameter (`_pickHandle(title)`,
  `_decide(…, message)`) rather than a `Text`. The signal explanations behind
  "because …" come from the domain in English too (`MergeSignal.explanation`)
  and need a code-to-words mapping in `l10n_labels.dart`. Also: the audit's
  `_isMachineValue` treats any lowercase single word (`'you'`, `'deleted'`) as
  an identifier, which is how two of the action sheet's words slipped by.
- ~~**Share sheet leftovers.**~~ Done 2026-11-23. Was: `share_target_sheet.dart`
  still builds "Nothing to send", "{n} files" and the network list joined with
  " and " by hand.
- ~~**File sizes ignore the language's decimal mark.**~~ Done 2026-11-26
  (`AppL10n.fileSize`). Left out: the unit names — French writes "Mo"/"ko",
  Arabic and Hindi have their own — which would want one ARB key per unit.
  Was: `formatAttachmentSize`
  (`packages/weft_attachments/lib/src/format.dart`) writes "2.4 MB" in every
  language; German and French expect "2,4 MB". It is pure Dart with no locale,
  so the fix is either a locale-aware twin in the app using `NumberFormat`, or
  a `decimalSeparator` parameter. Used by the share sheet, the attachment
  sheet and message bubbles.
- ~~**Chinese lists of three networks use ", ".**~~ Done 2026-12-16
  (`listSeparator`, used by every list joined inside a sentence; Arabic got
  `، ` with it). Left out: the MCP key's scope names (identifiers) and SMS
  group thread titles built from phone numbers in the data layer.
  Was: `networkNames` in
  `l10n_labels.dart` joins all but the last with `', '`; Chinese wants `、`.
  A `networkNamesSeparator` key (", " in most files, "、" in zh) would fix it.
- ~~**Tap an avatar to see it full size.**~~ Done 2026-11-25 for the
  contact profile. Left out: a member's avatar in a group (there is no member
  sheet yet) and the avatar in a chat's app bar, which opens the profile.
- ~~**Copy a link to a message — the other half is done.**~~ Done
  2026-12-11 (`messageLinkFor`, `messagePermalink`). Left out: the via list
  is the reader's server and the sender's, not the room's most-joined
  servers as Element picks them; and there is no "Share" next to it on the
  phone. ~~Inbound event
  links scroll to the message~~ since 2026-12-03 (`RichMention.eventId`,
  `OpenRoomLink.eventId`). Also left: a bare
  matrix.to url in a plain body still shows the whole url as its pill text
  (linkify makes it a `RichLink` before `parseMentions` sees it); a message
  link could read "message in <room name>" instead.
- ~~**Loading older history can call `setState` during layout.**~~ Done
  2026-11-20 (`_loadOlderSoon`). Left as it is: `keyboard_test.dart`'s
  `scrollIntoHistory` still stops short of the top; it no longer has to.
  Was: Found
  2026-11-19 while testing the jump-to-latest key: when the timeline's
  content dimensions change with the reader within a screen of the top, the
  ballistic scroll that `applyNewDimensions` starts dispatches a
  `ScrollStartNotification` from inside layout, and the listener in
  `chat_view.dart` calls `_loadOlder`, whose first line is a `setState`.
  Debug builds assert ("Build scheduled during frame"); release builds lag a
  frame. Deferring the call with `addPostFrameCallback` (or checking
  `SchedulerBinding.schedulerPhase`) is likely the whole fix, with a widget
  test that jumps to `maxScrollExtent` as the reproduction.
- **Let people refuse invites from strangers.** Matrix clients have started
  shipping invite blocking (seen in This Week in Matrix, 2026-09-25:
  https://matrix.org/blog/2026/09/25/this-week-in-matrix-2026-09-25/).
  Sennit has chat requests (`chat_requests_test.dart`); check which MSC the
  servers support and whether a "block invites from people you don't share a
  room with" switch fits there. Probably a design note first.
- ~~**The avatar's screen-reader label is English in every language.**~~
  Done 2026-12-01 through `WeftDesignStringsScope` (no caller changes
  needed). Left out: the merged list is still joined with ", " in both the
  avatar and `ChatTile` (see the Chinese `、` entry above).
  Was:
  `WeftAvatar._label` in `packages/weft_design/lib/src/components/weft_avatar.dart`
  builds "merged across 3 networks: …", "on Signal" and "online" by hand,
  inside a package with no `AppL10n`, so the l10n audit does not look there.
  Needs the words passed in (a `semanticsDetail` parameter, or a small
  strings object the app fills from `context.l10n`) by every caller: the
  inbox tile, the Mac sidebar, the profile.
- ~~**Share problems are still English sentences.**~~ Done 2026-12-07
  (`SharedFileProblem`, `shareFileTooLarge`, `shareFileUnreadable`). Left
  out: the fallback name "Shared file" for a file whose provider gave none
  (`_basename`, `_nameFromUri` in `intents.dart`) is English too, but it is
  also the name the file is uploaded under, so it would carry the sender's
  language into the room — worth a decision before changing.
  Was: `ResolvedShare.problems`
  in `apps/weft/lib/app/intents.dart` is a list of finished English strings
  ("{name} is 30 MB, which is too large to share — the limit is …",
  "{name} could not be read."), built below the widget tree and shown as-is
  by `share_target_sheet.dart`. Turning them into a small value (name,
  reason, size, limit) that the sheet words through `context.l10n` — the way
  `UploadRejection` already works — would localise them and their sizes.
- ~~**The unread badge reads "+99" in Arabic and the other RTL layouts.**~~
  Done 2026-11-30 (`textDirection: ltr` on the badge's text), together with
  the album's "+9" tile, which read "9+". Left out: the home-screen widgets
  draw `SnapshotRow.unreadLabel` natively (SwiftUI, Android `TextView`) and
  were not checked under an RTL system language; Arabic's "+{count} more
  tasks" is a translated sentence and left to its translators.
  Was:
  `WeftUnreadBadge` draws `'99+'` as plain text, so the bidi algorithm puts
  the `+` on the left in a right-to-left locale (seen on the jump-to-latest
  button, and the inbox rows use the same widget). Wrapping it in a
  left-to-right isolate (`\u2066…\u2069`) or `Directionality(ltr)` around
  the digits, with a widget test in `ar`, is probably the whole fix.
- **Home-screen widget badges under an RTL system language.** The iOS and
  Android widgets draw "99+" from `SnapshotRow.unreadLabel` with native
  text, which runs its own bidi; worth one look on a device set to Arabic
  before deciding whether they need an LTR mark.
- **`/myroomnick` and other slash commands.** Element X Android 26.06.3
  added `/myroomnick` to change your name in one room
  (https://newreleases.io/project/github/element-hq/element-x-android/release/v26.06.3).
  Check what the composer already understands before proposing any; only
  meaningful in unbridged Matrix rooms.
- **Tap a member's avatar in a group to see it full size.** Same Element X
  release opens the avatar preview from the moderation sheet; Sennit's
  viewer (#48) exists but there is no member sheet to open it from yet.
- ~~**Mute from inside an open chat.**~~ Done 2026-12-09 (the bar's menu,
  which is now always shown); the bar's bell-off glyph followed 2026-12-10.
  Left out: the glyph does not say *until when* a timed mute lasts; its
  tooltip could read "muted until 15:30" with a new string.
- ~~**A muted chat's profile could say until when.**~~ Done 2026-12-14,
  together with the bar glyph's tooltip (the item under "Mute from inside an
  open chat"). ~~Left out: the inbox row's glyph and the Mac sidebar
  still say only "muted"~~ — done 2026-12-15 (`ChatTile.mutedLabel`). Still
  left: a mute ending tomorrow morning reads "Muted until Tue, 16 Dec 09:00";
  "tomorrow 09:00" would be kinder but needs new strings in every locale.
  Was: `contact_profile.dart`
  shows Mute/Unmute but not the end of a timed mute (`mutedUntil` on the
  policy override). Telegram and WhatsApp show "Muted until …"; one string
  with a time placeholder in all locales.
- **Desktop message menu labels could be cut, not overflow.** Fixed in
  passing 2026-12-11: `showDesktopMessageMenu`'s rows now ellipsize a label
  wider than the 280pt menu. The phone sheet's `ListTile`s already wrap.
  Worth a look whether other `PopupMenuItem` rows built as a bare
  `Row(Icon, Text)` (inbox menu, Mac toolbar menus) have the same edge.
- **Voice notes do not play on Windows (#268).** Done 2026-12-18:
  Windows and Linux play through `just_audio_media_kit` (libmpv), started on
  the first play. Windows bundles an audio-only `libmpv-2.dll`; Linux uses
  the system's libmpv and the play button says to install it when it is
  missing. Left: the Linux tar.gz still relies on system libraries (FFmpeg,
  now libmpv) rather than bundling them; a Flatpak or AppImage would carry
  them.
- **Set up straight to the right model.** The bubble's new Set up button
  opens Local models; it could scroll to (or highlight) the voice model
  section, and on a build where the on-device runtime is missing it could
  open Endpoints instead.
- **Swipe to close a video or a PDF too.** Since 2026-12-22 a photo (and a
  video still loading as its poster) closes with a swipe up or down; a
  playing video and a PDF do not, because their pages are drawn by
  `StagedMediaView`, where a vertical drag already means scrubbing or
  scrolling pages. A video could take it outside its controls; a PDF only at
  the top or bottom of the document. The avatar viewer
  (`features/contact/avatar_viewer.dart`) and the status viewer could get
  the same gesture. Inspired by Signal Android 8.34's swipe gestures to
  leave the photo and video viewer
  (https://releasebot.io/updates/signal/signal-android).
- **UI audit's open table is stale.** UI-04c/d are fixed in code (see the
  lesson of 2026-12-22); a re-run of the desktop walk would say whether
  UI-04a and UI-05 are too, and the table could be closed out.
- **Mute until a time of your choosing.** Telegram-style pickers ("until
  18:00", "until Monday") would cover what fixed lengths miss. The mute
  sheet (`mute_sheet.dart`) could add an "Until…" row opening
  `showTimePicker`/`showDatePicker`; `muteChatFor` already takes any
  duration. Open question: whether a sixth row crowds the phone sheet at
  large text.
- ~~**The Mac chat overflows at 2× text.**~~ Done 2026-12-24
  (`macToolbarHeightFor`; it already did at the 1.6× the app's own setting
  offers). Left out: the sidebar's rows are still 28 pt around a line that
  is 30 at 1.6×, which cuts nothing visible yet, and the icons beside large
  text stay at 13 to 15 pt on the Mac.
- **A 12/24-hour switch of Sennit's own.** Times follow the device since
  2026-12-23. Somebody who wants "15:30" in Sennit on a 12-hour Mac has no
  way to say so; `applyClockFormat` is the one place a setting would go.
  Only worth it if people ask.
- **Mark the words after a search over all chats too.** Since 2026-12-30 the
  search inside a chat marks what it found (`SearchMarks`). A result opened
  from the inbox search still lands on a tinted bubble with no word marked.
  `chat_opener.dart` would have to carry the query along, and the marks need
  an end: with the tint, after three seconds, or when the reader scrolls.
  Also left out: a searched name inside a mention pill is not marked.
