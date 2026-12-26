---
type: reference
title: Calendar
created: 2026-12-01
tags:
  - calendar
  - agenda
  - invitations
related:
  - '[[auto-reply]]'
  - '[[multi-device]]'
  - '[[l10n-pipeline]]'
---

# Calendar

Sennit is a calendar-aware messenger, not a calendar app. It agrees on events
in chats and lets a real calendar store them: the **phone's own calendar**
(Android `CalendarContract`, iOS EventKit), fed by whatever the phone syncs —
Stalwart or Nextcloud through DAVx5, Google, iCloud, Exchange. Sennit speaks
no CalDAV and installs no sync adapter.

## Layers

| Piece | Where | What it does |
| --- | --- | --- |
| Event detector | `services/agenda/event_detector.dart` | Rules for dates and times in all eight shipped languages; the chip under a message |
| Invitations | `weft_domain/calendar_invite.dart`, `weft_matrix/mapping.dart`, `matrix_chat_repository.dart` | `com.bostrot.weft.calendar` events, answers, edits; the readable line bridges carry |
| ICS files | `weft_domain/ics_event.dart` | The one `.ics` writer: UTC times, a stable UID, `METHOD:CANCEL` for a cancellation, nobody named |
| Files for other networks | `data/calendar_file_sender.dart` | The `.ics` that goes with an invitation, per network |
| Shared calendars | `services/agenda/ics_calendar.dart` | ICS subscriptions (Pro): busy times for the AI and invitations, events on the calendar screen |
| Device calendar | `services/agenda/native_calendar.dart`, `app/native_calendar_providers.dart` | Read and write the phone's calendar through `device_calendar_plus` (MIT) |
| Sennit's calendar | `services/agenda/calendar_mirror.dart`, `calendar_mirror_background.dart`, `CalendarMirrorWorker.kt` | The "Sennit" calendar on the phone, for other apps |
| Settings | `features/settings/device_calendar_screen.dart` | Access, which calendars are used, where new events go, AI busy times, "Show in phone calendar" |

## Device calendar

`NativeCalendar` is the seam: `PluginNativeCalendar` on Android and iOS,
`UnsupportedNativeCalendar` elsewhere, `FakeNativeCalendar` in tests.

- **Access.** The settings screen explains what full access is for before the
  system prompt, and asks only from its button. iOS 17's write-only tier is
  shown as such, with a way to upgrade; a refusal for good points at the
  system settings, and coming back re-reads the access. Purpose strings are
  `NSCalendarsFullAccessUsageDescription`,
  `NSCalendarsWriteOnlyAccessUsageDescription` and the pre-17
  `NSCalendarsUsageDescription`, in every `InfoPlist.strings`. Android needs
  `READ_CALENDAR` and `WRITE_CALENDAR`.
- **Which calendars.** `calendar.native_read` (unset: all visible calendars)
  and `calendar.native_target` (unset: a synced account's primary calendar,
  else any synced writable one, else a calendar kept on the phone only).
  Synced first because Android calls a local account's calendar primary too,
  and a phone maker's "My calendar" usually comes first: calendar apps that
  show synced accounts leave it out, so an event saved there seemed lost.
  The add-to-calendar sheet names each calendar with its account ("Eric
  (Google)", "My calendar (On this phone)"), warns under a local one, and
  keeps the calendar picked there as `calendar.native_target`. The
  `calendar.` keys never sync between devices: a calendar id means nothing
  on another phone.
- **Saved means saved.** After a write the event is read back by its id;
  only an event found, on the same start, in the calendar it was written to
  counts as saved (`InviteSaveOutcome.notSaved` otherwise, and the sheet
  says so and stays open). Saving again into another calendar moves the
  event. The "Saved in …" message offers to open the event in the system
  calendar.
- **Calendar app instead.** "Open in calendar app", in the sheet and on every
  live event card, hands the event to an app the user picks: the way into a
  calendar that shares nothing with the phone's store, such as an end-to-end
  encrypted one. It stays on the card after the event was saved. When every
  writable calendar is kept on the phone only, it is the sheet's main button.
  - Android (`CalendarChannel.kt`, `chooseApp`): the system chooser over
    `ACTION_INSERT`. Editors register for `vnd.android.cursor.item/event`,
    `…dir/event` or both; Proton Calendar takes only the first, so the
    chooser asks with that. Apps that have no editor to prefill but open
    `text/calendar` files are added with the `.ics`; Android shows two such
    additions at most.
  - iOS: the share sheet with the `.ics` from the card, the EventKit editor
    from the sheet.
  - Desktop: the `.ics` opened with its default app.
  - The file is in `calendar-events/` in the app's cache, readable by the
    picked app only, and removed an hour later (`removeOldEventFiles`, on
    start, on resume and before the next one).
- **Invitation link.** An event Sennit writes for an invitation carries
  `sennit://invite/<uid>` in its URL field. Every sync provider keeps the URL,
  so the link survives a reinstall and an answer or a reschedule finds the
  same event again.

## Sennit's calendar on the phone

Events saved from a chat and accepted invitations already go into the
user's own calendar. "Show in phone calendar" (device calendar screen, off
unless set) adds what only Sennit knows, so launchers, widgets and other
calendar apps show it too: a calendar of its own, "Sennit", holding

- every invitation seen and not answered yet, tentative, with a 15-minute
  alert; accepting moves it to the user's calendar (so it leaves this one),
  declining or a cancellation removes it;
- with "Include subscribed calendars", the shared ICS calendars' events, 90
  days ahead, recurrences expanded.

How it works (`CalendarMirror`):

- **The calendar.** Android: a local account calendar (`ACCOUNT_TYPE_LOCAL`,
  account "Sennit", inserted with `CALLER_IS_SYNCADAPTER`), the documented
  way for an app without a sync adapter to own one. iOS: EventKit, in the
  local source when iCloud has not hidden it, else the default one. Made
  when switched on, after the permission prompt if access is missing;
  switching off deletes it with its events.
- **Sync.** Each row carries `sennit://mirror/<key>` in its URL
  (`invite:<uid>` or `ics:<uid>@<start>`). `planMirror` compares wanted
  entries with the rows by that key: create, update in place, delete, and a
  key held twice keeps one row. What was written is kept as a signature per
  key, so changes the platform cannot read back (alerts, tentative) still
  update. A shared calendar that cannot be fetched keeps its rows.
- **When.** On every invitation update while the app runs
  (`CalendarMirrorFollower`), on start and resume, after answering, and on
  Android every six hours from WorkManager: `CalendarMirrorWorker` starts a
  headless engine on `--calendar-mirror`, which opens the stores, syncs
  once and stops. It stands aside while the UI or the sync daemon runs. iOS
  syncs when the app opens.
- **No loops.** The rest of Sennit reads the device through
  `WithoutOwnCalendar`, which leaves the "Sennit" calendar out of the
  calendar list, the agenda, group calendars and busy times. The mirror's
  URL prefix is not the invitation link, so `InviteCalendar` never takes a
  mirrored row for the event the user saved.
- **State.** `calendar.mirror`, `calendar.mirror_subscribed` and
  `calendar.mirror_state` (the calendar id, the invitations seen, the
  signatures), local like every `calendar.` key. Invitations are remembered
  while the switch is off too, so turning it on shows those already seen.

One way only: an edit made to a mirrored event in another app is
overwritten when its entry next changes.

## Invitations as events

`InviteCalendar` (`services/agenda/invite_calendar.dart`) turns an accepted
invitation into a device event and keeps it in step:

- **Accept** saves it in the chosen calendar under the invitation's uid —
  remembered in `calendar.invite_links` and written into the event's URL, so
  either one finds it again. Accepting twice updates, never duplicates.
  Without write access the system editor opens prefilled, as before.
- **Reschedule.** The sender's edit (a new time, or adopting a proposed one)
  keeps the uid. `InviteCalendarFollower` listens to
  `ChatRepository.watchCalendarInvites()` — originals and edits, native
  blocks and bridged lines alike — and moves the saved event.
- **Cancel** is an edit with `cancelled: true`; over a bridge the line is led
  by `🚫 <word>: `. The saved event is removed and the card is struck through.
- **Decline** after accepting removes it.
- Only events Sennit saved are touched: an invitation never accepted does not
  appear because someone moved it, and an event deleted by hand stays
  deleted.

Attendee status shows on the card, one line per person. Matrix answers are
`com.bostrot.weft.calendar.response` references. Answers from across a
bridge come back as text — `✅ <word>: 📅 …`, `❌ …`, `🔄 <word with the
proposed time>: 📅 …` — in the replier's language; the mapping reads the
emoji and the quoted line, never the word, and folds the newest answer per
person onto the bridged invitation.

## Chat to event

The detector (`event_detector.dart`) finds dates in every shipped language;
`AgendaChip` offers them under the message. A tap opens `EventSheet`:

- the rule-made title at once, then — when a model is configured — the
  model's title, place and length (`suggestEventDetails`, one request, the
  conversation around the message, in the chat's language);
- every field editable; what the user typed is never overwritten by a late
  suggestion;
- **nothing is written before Save.** With write access Save writes the
  device calendar directly (under `msg-<event id>`, so saving again moves the
  same event); without, it opens the system editor or the `.ics` share sheet.

What reaches the model is the conversation, as before — never anything from
the user's calendar.

## Calendar screen

`features/calendar/calendar_screen.dart`, opened from the inbox menu on
phones:

- the **month grid**, which it opens on (`month_grid.dart`): the month at
  full height, Monday first, the ISO week number beside each week, and every
  event a chip in its calendar's colour on its day — past ones muted, a light
  chip with the colour as a bar at its start, today's and later ones filled.
  An event over several days is one bar across them, in the week's top
  lanes; what does not fit in a day shows as "+n". Today is outlined, the
  days of the months around the one in view are greyed, and it scrolls on
  through the weeks. Rows are built as they scroll in (a fixed-extent sliver
  each way from the opening month), and each reads only its own week. A tap
  on a day lists its events with **New event**; the header has the month,
  a button back to today showing its date, **+** for a new event (the
  calendar app's editor, prefilled with the day) and the view menu;
- a **month strip** over the other two views (the month as a compact grid,
  a dot under days with events, day labels for screen readers);
- the **agenda** from the chosen day, 30 days ahead, grouped by day, with the
  calendar's colour, the place, and a chat mark on events from invitations;
- the **day view**, hour by hour, through `kalender` (MIT) with every
  interaction switched off.

What the calendar app changed shows on return: the screen reads the
calendar again when the app comes back to the foreground.

A tap (or long press) shows the event — when, where, which calendar — with
**Open in calendar app**, which edits it, and **Delete**; a swipe in the
agenda deletes too. Only the calendars chosen on the device calendar screen
show.

The **shared calendars** (the ICS addresses on the integrations screen) show
in every view too, in their own colour, next to the device's events
(`calendarEventsProvider`), and without device calendar access. Recurrences
are expanded; events marked free (holiday and birthday feeds) and events
with no length show but block no time. Their sheet says they are only read
and has neither button. A feed that cannot be read leaves the device events
and the other feeds' on screen, and a notice on top says how many are missing,
with "Try again" (`readSharedCalendars`, `SharedCalendarNotice`). Busy times
stay all or none. The log names only the kind of failure, never the address,
which often holds a private token.

Their links are one keychain entry, one per line. What keeps them:

- A keychain that does not answer fails the start and is asked again; the
  Android plugin's own reset, which deletes what it cannot read, is off.
  Only one that has refused at least three starts over ten minutes is
  started over.
- `KeptSecrets` lists the *names* of the entries this device stored, in the
  settings table. An entry on it that is missing or damaged is **lost**
  (`WeftStores.lostSecrets`), not removed: the calendar and the integrations
  screen say so, the "Sennit" calendar keeps its events, and the log has
  `keychain: calendar_ics_url is lost (missing|damaged)`.
- Device sync does not pass a lost entry on as a removal and writes the value
  last shared back. Links edited on two devices at once are merged line by
  line (`mergeIcsLines`), and so are a joining device's own.

- **Delete** asks first, then removes the event through the plugin
  (`deleteDeviceEvent`, `services/agenda/event_deletion.dart`) and reads it
  back by id: only an event gone (or, for an occurrence of a series on
  Android, read back cancelled) counts as deleted, as for saving. On a
  synced calendar the provider marks it deleted and the sync adapter sends
  that on, so it leaves the user's other devices too.
- **Undo** in the "Event deleted" message writes it back into the same
  calendar, with its place, notes, alerts and invitation link. A repeating
  event deletes the occurrence on that day only, and has no Undo: a removed
  occurrence cannot rejoin its series.
- **Read-only calendars** (subscriptions, birthdays, shared without write
  rights) offer no swipe and no Delete; the sheet says why and keeps "Open
  in calendar app". A calendar that keeps the event anyway is reported as
  such, with the same way out.
- Deleting an event Sennit saved for an invitation does not bring it back:
  an event deleted by hand stays deleted (see below).

## Group calendars

A group chat can be linked to one device calendar — the family group to the
"Familie" calendar DAVx5 syncs from Stalwart, say — from the group's info
screen (`GroupCalendarTile`). The link lives in `calendar.chat_pins`.

- The chat shows that calendar's next event, within two weeks, in a slim bar
  under the header (`GroupNextEventBar`); a tap opens the calendar screen on
  that day.
- Invitations accepted in the group, and events made from its messages, go
  into that calendar rather than the default one.

## Privacy

The AI is told *when* the user is busy, never *what*: `BusyBlock` has no
title or place, and that holds for the device calendar as for shared ones.
Device busy times reach a prompt only with `calendar.native_for_ai` on (off
unless set) and only when the conversation is about scheduling
(`mentionsScheduling`). Event titles are shown in Sennit's own UI and never
leave the phone.

## Desktop and web

There is no calendar store on Windows, Linux or the web, and the plugin does
not cover macOS yet. There the device calendar row in settings and the
Calendar entry in the menu are hidden, the settings screen (if reached) says
so, and Sennit keeps to shared ICS calendars for busy times and `.ics` files
for adding events — the chip's sheet still works, and Save hands the event to
the share sheet; the card's button opens the file with the default app. "Show in phone calendar" is not offered there either; an
ICS feed of Sennit's invitations for desktop calendar apps would need a
served URL and is not built.

## Bridged invitations

People without Sennit get the readable line and the event as an `.ics` file
(`CalendarFileSender`, `calendarFileRouteOf`):

- **Captioned** — Matrix, WhatsApp, Signal, Telegram, Slack, LinkedIn: one
  `m.file` with the line as its caption and the invitation's block, so every
  Sennit draws one card and Element shows both.
- **After** — Messenger, Discord, Mattermost, Google Chat, iMessage and other
  networks that take files: their bridge drops captions, or is not known to
  keep them, so the text (the card) goes first and the file follows, marked
  `com.bostrot.weft.calendar.file` with the uid. Sennit does not draw a marked
  file; one from before the marker draws a second card, from the block.
- **Text only** — networks without files, SMS, and Google Messages, where the
  file could go out as an MMS the user pays for.

The file is encrypted where the room is. It holds the title, the times and a
random uid; no organizer, attendee, Matrix id or alarm. A failed upload costs
the file, not the invitation.

A new time or a cancellation edits the card. On a network a new, marked file
follows with the same uid, a higher `SEQUENCE` (the seconds since the
invitation was sent) and, for a cancellation, `METHOD:CANCEL` and
`STATUS:CANCELLED`; on Matrix the edit itself carries it. Whether a calendar
moves or removes the event is up to the app. Deleting the card deletes the
marked files.

A Sennit across a bridge sees neither block nor marker. It rebuilds the card
from the caption or text, and leaves out a calendar file that has the card's
name or repeats its line (`MatrixTimelineSource`).

Apart from the file, the body line is the only part of an invitation that
crosses a bridge. Two shapes are read; new invitations send v2.

- v1: `📅 Dinner — 22.8.2026, 19:30` — sender's local time, no end, no zone.
- v2: `📅 Dinner — 2026-08-22 19:30–21:00 (UTC+02:00)` — ISO order that reads
  the same in every language, an optional end, and the sender's offset so the
  receiver lands on the same instant. Digits in other scripts are folded.
