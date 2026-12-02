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
| ICS files | `weft_domain/ics_event.dart` | UTC times, a stable UID, ORGANIZER/ATTENDEE on a `METHOD:REQUEST` |
| Shared calendars | `services/agenda/ics_calendar.dart` | ICS subscriptions (Pro), read busy-only |
| Device calendar | `services/agenda/native_calendar.dart`, `app/native_calendar_providers.dart` | Read and write the phone's calendar through `device_calendar_plus` (MIT) |
| Settings | `features/settings/device_calendar_screen.dart` | Access, which calendars are used, where new events go, AI busy times |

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
  and `calendar.native_target` (unset: the account's primary calendar, else
  the first writable one). The `calendar.` keys never sync between devices:
  a calendar id means nothing on another phone.
- **Invitation link.** An event Sennit writes for an invitation carries
  `sennit://invite/<uid>` in its URL field. Every sync provider keeps the URL,
  so the link survives a reinstall and an answer or a reschedule finds the
  same event again.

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

- a **month strip** (the month as a compact grid, a dot under days with
  events, day labels for screen readers);
- the **agenda** from the chosen day, 30 days ahead, grouped by day, with the
  calendar's colour, the place, and a chat mark on events from invitations;
- the **day view**, hour by hour, through `kalender` (MIT) with every
  interaction switched off.

Read-only by design: a tap opens the event in the system calendar, which
edits it. Only the calendars chosen on the device calendar screen show.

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
the share sheet.

## Bridged invitations

The body line is the only part of an invitation that crosses a bridge. Two
shapes are read; new invitations send v2.

- v1: `📅 Dinner — 22.8.2026, 19:30` — sender's local time, no end, no zone.
- v2: `📅 Dinner — 2026-08-22 19:30–21:00 (UTC+02:00)` — ISO order that reads
  the same in every language, an optional end, and the sender's offset so the
  receiver lands on the same instant. Digits in other scripts are folded.
