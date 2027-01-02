---
type: reference
title: Apple Reminders
created: 2026-12-23
tags:
  - todo
  - reminders
  - ios
  - macos
related:
  - '[[calendar]]'
  - '[[multi-device]]'
  - '[[home-assistant-todos]]'
  - '[[todo-order]]'
---

# Apple Reminders

On iPhone, iPad and Mac the to-do list can live in one list of the Reminders
app as well. Off unless switched on in the to-do settings; hidden everywhere
else.

| Piece | Where | What it does |
| --- | --- | --- |
| EventKit | `ios/Runner/RemindersChannel.swift`, in both `Runner` targets | Access, lists, one list's reminders, writes. The rule "only the chosen list" is kept here |
| Seam | `services/todo/reminders/apple_reminders.dart` | `AppleReminders`: the channel, `UnsupportedAppleReminders`, and `FakeAppleReminders` in tests |
| Comparing | `services/todo/sync/todo_plan.dart` | `planList`, a pure function: to-dos, entries and what was last the same in, changes out. Shared with [[home-assistant-todos]] |
| Rounds | `services/todo/sync/todo_list_sync.dart` | `TodoListSync`: one round at a time, trying again, waiting before believing something is gone. Shared as well |
| When | `services/todo/reminders/reminder_sync.dart` | `ReminderSync`: what is Apple's own, and switching on and off |
| Settings | `features/todo/todo_reminders_settings.dart` | The switch, the list, what is wrong |

`device_calendar_plus`, which the calendar uses, has no reminders and no
macOS, so this has a channel of its own.

## What goes where

A reminder gets the to-do's title, its day and `weft://todo/<id>`. Not the
chat's name, not the message, not a room id: reminders sync through iCloud.
The link opens the to-do's message, or the list for one typed by hand. It is
in the URL field and in the notes, because the Reminders app shows only the
notes.

Sennit's to-dos have a day and no time. A time set in Reminders stays there,
and moves along when the day changes in Sennit.

Sennit sets no alarm and changes none, apart from moving it with the day.
It has no notification of its own for a to-do that is due, so nothing
alerts twice. Whether Reminders notifies about reminders without a time is
the user's setting there.

A priority set by hand goes both ways: high is 1 in Reminders (1 to 4 when
read), normal 5, low 9 (6 to 9), and none is "Automatic". One Sennit worked
out stays in Sennit. It changes with the day, so it would rewrite reminders
nobody touched, and come back looking like one set by hand. See
[[todo-order]].

Repeating reminders stay out, because Sennit's to-dos do not repeat.

## One to-do, one reminder

- **The link** is in the reminder, so every device finds it, and switching
  off and on again matches what is there.
- **A reminder typed by hand** becomes a to-do whose id is made from the
  reminder's external identifier, which is the same on every device. Two
  devices that both find it write the same row.
- **Written twice**: two devices added the same to-do before iCloud brought
  them together. Every device keeps the older of the two, with the later
  content, and removes the other.
- **A link to an unknown to-do** waits two minutes for device sync to bring
  the to-do itself, which knows its chat. After that it is added as it is, so
  devices without device sync share their to-dos through the list.

## Changes and conflicts

`reminders.links` holds what both sides said when they were last the same.
Each of title, day, tick and priority is taken from the side that differs from
it. Where both do, the later change wins: `TodoItem.changedAt`, or
`TodoMarks.levelAt` for the priority, against the reminder's modification
date. A link from before priorities were compared says nothing about them;
one that is set then wins over none. A change taken over from Reminders keeps the time it was
made there, so it does not beat a later one.

A reminder that is gone takes its to-do along only after 30 seconds in front,
counted again after each return to the app. The to-dos are kept, and the
settings say so, when the list itself is gone, when three or more reminders
are gone at once with none left, and without access.

Switching off, or choosing another list, asks whether to keep or remove the
reminders. Removing leaves `todo.reminders_cleared` for device sync, and the
other devices switch off as well. Otherwise they would write everything back,
or take it for deleted to-dos.

All `reminders.*` keys stay on the device and out of backups.

The sync runs while the app does. EventKit does not wake an app, so a tick
made in Reminders arrives when Sennit is opened next.

## App Review

- `NSRemindersFullAccessUsageDescription`, and `NSRemindersUsageDescription`
  for iOS 16, in every `InfoPlist.strings`.
- macOS needs `com.apple.security.personal-information.calendars`; it covers
  reminders too.
- EventKit is not a required-reason API, so `PrivacyInfo.xcprivacy` stays as
  it is. Nothing read from Reminders goes to a server of Sennit's. With
  device sync on, a to-do made from a reminder is shared end-to-end encrypted
  like every other.

## Testing

`test/apple_reminders_test.dart` plays several devices on one iCloud.
`integration_test/apple_reminders_test.dart` runs against EventKit; its header
says where and how.
