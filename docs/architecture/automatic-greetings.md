---
type: architecture
title: Automatic Greetings
created: 2026-12-29
tags:
  - greetings
  - notifications
related:
  - '[[Notifications]]'
  - '[[SMS-Integration]]'
---

# Automatic Greetings

`OccasionService` (`apps/weft/lib/services/occasions`) prepares a greeting once
for each birthday and holiday. It goes out on the day or not at all: it never
enters the send queue, and what did not get out is left in the chat as a draft
with a notification that says so.

- **Time.** It may go out until one hour after the set time, never past
  midnight.
- **Stopped app.** A greeting is noted on the device before it is written and
  again before it is sent. If the app was stopped while writing, the next start
  leaves the template as a draft. If it was stopped while sending, the next
  start finds out whether the greeting got out and does not send it again. An
  SMS has no id to find it by, so the same words sent since the set time count.
- **Lost answer.** When the server does not answer, the next sync says whether
  the message arrived. Only then is it taken back and called not sent.

## Known limits

- **Two devices at the set time.** The list of greetings already prepared is
  synced, but two devices that both run at the set time may both send before
  either has heard of the other.
- **SMS sent late by the phone.** The phone has one minute to say that an SMS
  went out. If it sends it later than that, Sennit has already called it not
  sent and left a draft, although it arrives.
- **No sync after a lost answer.** If no sync comes back within 75 seconds, the
  greeting is called not sent. Should the server have taken it, it shows up in
  the chat with the next sync, next to the draft.
