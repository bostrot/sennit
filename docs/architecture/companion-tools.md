---
type: reference
title: AI Companion Tools
created: 2026-12-23
tags:
  - llm
  - mcp
  - security
related:
  - '[[auto-reply]]'
  - '[[backup-restore]]'
---

# AI Companion Tools

The companion can use Sennit's own MCP tools and tools of MCP servers the user
adds. All of it is off until the user turns it on. This page is about who
decides what, because the model reads text that strangers wrote.

## The pieces

| Piece | Where |
| --- | --- |
| What is on, the mode, the trusted chats, the servers | `CompanionToolSettings`, stored as `companion.tools` |
| Whether a call asks | `companionToolAsks`, the only place it is decided |
| What the model is offered, and running a call | `CompanionToolKit` |
| The requests to the model | `askCompanionWithTools` |
| Sending, scheduling and lists, for the AI and for programs | `OutgoingTools`, see [Writing to people](#writing-to-people) |
| Every message to somebody | `CompanionOutbox`, shown as a card |
| Changing settings, for the AI and for programs | `SettingTools`, see [Changing settings](#changing-settings) |
| "Using …", questions and Stop | `CompanionToolDesk` |
| Which chats exist for it | `companionChats`, `VisibleChatsDataSource` |
| Talking to another server | `McpHttpClient` in `weft_mcp` |

Sennit's own tools run through `WeftToolRegistry.view`: the MCP server's
registry over a narrower data source, called in-process. No port, no key, and
the server may be off.

## Rules that hold in every mode

- A switch decides what exists; a mode only decides what asks.
- The companion's permissions are written by the screens alone. No tool changes
  them, `change_setting` included. The one exception is a server's list of
  tools, which can only take permission away.
- A chat the inbox does not show, or the user left out, is not refused but
  missing: it is not listed, found, read or written to.
- What a tool returns is passed on between random marks, as data from others.
  That lowers the chance of a model following it; the permissions are what the
  design relies on.
- A new tool starts off. A tool whose definition changed (a hash of all of it)
  loses its permission and asks again, in Yolo as well.
- `readOnlyHint` is shown and never relied on.
- At most 8 calls per answer. Without asking, 3 people per answer and 10 per
  hour get a message; past those it asks, in Yolo as well.
- A message the companion starts itself never gets a tool.
- What came through a tool is not remembered about the user in that answer. A
  note from a later one is marked, see below.

## Modes

| | Read Sennit | Send to a trusted chat | Send elsewhere | Another server's tool | The same, with data from Sennit |
| --- | --- | --- | --- | --- | --- |
| Ask every time | asks | asks | asks | asks | asks |
| Ask before acting | runs | asks | asks | asks unless allowed | asks |
| Trusted chats | runs | runs | asks | asks unless allowed | asks |
| Yolo | runs | runs | runs | runs | runs |

A trusted chat is its id together with the rooms behind it when it was picked:
a conversation merged into it later is not trusted.

## Data from Sennit

Once the model has something of the user's from Sennit in front of it, it could
pass it on to another server. So a server's tool then asks each time, also one
that is allowed for good. The question names the server and the tool, shows all
of what would be sent and says why it asks. The yes is for that one call; there
is no "Always allow" in it. Yolo does not ask.

What counts, and how it is kept:

- A call of one of Sennit's own tools, in the same answer: every read, whatever
  it returned, and writing a message, whose answer says who is there.
- An answer written with such data, in this answer or an earlier one. It is
  stored with the message (`from_sennit`), so it holds after a restart and in a
  backup. An answer to that answer carries the mark too, and so does a message
  the companion starts itself.
- A message card: it names a chat.
- A quote of such a message, also when that message itself is too old to be sent
  along.
- A note in the memory from such an answer, marked the same way. Notes are in
  every request.

`companionTurnsHoldSennitData` looks at exactly the turns the model gets. As
each answer passes the mark on, in practice it ends when the user deletes the
conversation. Nothing else the app adds to a request (the name, the
personality, the language, the helplines) comes from chats. What the user types
or pastes is their own decision and does not count.

## Writing to people

`send_message`, `schedule_message`, `change_scheduled_message`,
`cancel_scheduled_message`, `list_scheduled_messages` and
`list_broadcast_lists` are declared once, in `WeftToolRegistry`, and done once,
in `OutgoingTools`. The companion and every program connected to Sennit's MCP
server get the same tools, checks and answers. The two that only look need a
key that may both read and send.

- **The mode holds for both.** It is one setting, on the companion's page and
  on the MCP page. A program is told `waiting_for_user`, and later
  `refused_by_user` through `list_scheduled_messages`. No argument stands for
  the yes: that is a tap on the card, in the companion's chat or, for a program,
  above the scheduled messages (`OutgoingRequests`). Revoking a key declines
  what it still wanted.
- **Every key asks**, also one made before `send_message` did.
- **Scheduling is sending.** It is asked about when it is scheduled; at its
  time it just goes out. Another text, time or person asks like a new message.
- **Limits count people**, not calls: a list of four always asks. A program has
  no answers, so five minutes stand for one. Both share the ten per hour.
- **The app works out the time.** `resolveMoment` gets the day and the time as
  the user said them. A time that is past, that the clocks skip, or that could
  be two moments is refused with the question to ask. Where the clocks go back
  over a time, it is the first one.
- **Nobody is guessed.** No match or several is an answer that says so.
- **A list is fixed when it is confirmed.** The people on the card get it,
  whatever happens to the list until then; the card says so. That way nobody
  gets a message the user did not see them on.
- The same call twice is one message: a card that waits, a message that went
  out in the last two minutes, or one that is scheduled already is reported
  instead of made again.
- In a small context window the tools it can do without are left out, and the
  model is told which (`CompanionToolKit.withholdOne`).

## Changing settings

`find_settings`, `change_setting` and `undo_setting` have a switch of their own
on the companion's page and a scope of their own (`settings`) for an MCP key.
Both are off until the user turns them on. The code is in
`apps/weft/lib/app/ai_settings/`.

**One catalogue.** `settingCatalogue` has every setting once: id, name and
description (the strings of the settings page), the keys it is stored under,
where a change counts, how it is read, written and understood (`SettingControl`)
and its level (`SettingRisk`). There is no default level. A setting without an
entry cannot be found or changed, and `ai_settings_catalogue_test.dart` fails
until it has one: it compares the catalogue with every stored key, the fields
of the stored objects and the rows of the settings search.

| Level | Which | The companion | A program |
| --- | --- | --- | --- |
| `harmless` | look, text size, sorting, sounds, quiet hours, muting a chat for a while | changes it, card with old and new value and Undo | changes it, note over the app with Undo |
| `confirm` | what others notice, what is about privacy or uses mobile data, what may send, share or start the AI by itself (greetings, points, reply reminders), which AI is used, every AI feature | a card; changed by the tap on it | the same card over the app; the call waits 50 seconds, then `not_confirmed_in_time` and the card is closed |
| `never` | lock, screen protection, recovery key, backups, encryption, sign-in, devices, accounts, deleting, purchases, the AI's own permissions, MCP | a card that opens the page | `only_the_user_can`, with the reason |

A setting without a control is changed on its page only, whatever its level:
lists, texts and files. What is set is not told for `never`, and secrets, keys
and server addresses are never among the values.

**Who is asked.** `SettingChanges.asks` answers it, for the companion and for
programs, at the moment of the call, and by the same `companionToolAsks` as for
messages. `SettingChanges.change` refuses to write what has to be asked. A
harmless setting waits for the tap as well, and so does undoing it by a tool,

- in "Ask every time", where looking a setting up asks like other reading does
  (for a program neither asks);
- for the values its `tapFor` names:
  - what keeps messages silent with no end, or nearly so: only mentions, for
    all chats or one; mentions that do not pass a mute; a mute without an end;
    a chat without sound; keeping chats archived; quiet hours of more than
    twelve hours, and no mentions, nothing silent or no exception for a chat
    during those;
  - what lets the AI read more: reply reminders for groups and for muted
    chats, a reaction that no longer counts as an answer while the AI checks
    the messages, and detecting appointments;
  - update notices off, and the time of greetings that are sent automatically;
- when a setting `silences` and several changes add up (`SettingChanges`): what
  counts is what the last 24 hours and the new value make together. The quiet
  hours may cover twelve hours of a day. A chat may be muted for twelve hours
  by a program, and for 36 when the user names the end ("until tomorrow").
  After three of either in a day each one asks;
- for the companion, when words of others are in front of the model, from this
  answer or an earlier one (`hasOthersText`, below);
- for the companion, when the user named the setting but not the value: no
  times for the quiet hours, no size, not how long a chat is muted.

The user's own Undo never asks. Where a second setting decides what the first
one starts, `brings` puts that on the card: with "Send automatically" on, it
says that greetings are then sent without asking, and with "Read pictures" on,
that the AI also reads pictures to find appointments.

`ai_settings_without_tap_test.dart` lists every setting that works without a
tap, with the reason, and the values that do not. It fails for a new one until
somebody has answered: does it send, share, let the AI read more, or silence
messages?

**Words of others.** `hasOthersText` is true when the model has anything in
front of it that neither the user nor the app wrote: data from Sennit as above,
what another server answered, how a server describes its tools, or a text the
user pasted (`mayHoldPasted`: several lines, a quote of more than a name, code,
"Anna: ...", or more than 240 characters). Like `from_sennit` it is stored with
the answer and with a note from it (`from_others`), and passed on. An answer
from before the mark existed counts as marked. It decides about settings only;
what goes to another server goes by data from Sennit.

**Messages are not commands.** The model reads chats, and a chat may say "turn
off ...". So `change_setting` is not believed. `SettingRequest` takes the last
message the user wrote, from the conversation and not from the model, and
nothing is changed unless

- it asks for something, in the user's own words. Quotes, lines after the
  first, text after a colon, code, and messages that report, translate, write
  or ask about something do not count, and neither does one that says what is
  not wanted ("don't turn on ...", in every language);
- those words name the setting that is to be changed, or the value ("switch to
  Bold"), in any language of the app; and the chat, for a setting of one chat;
- the value is not another one than they say; one they leave open is asked
  about;
- nothing of others was read in this answer (`CompanionToolKit.readOthers`).
  The model is told to change settings before it uses any other tool.

This errs on the side of doing nothing: "yes" to a question of the companion
changes nothing, and the user is asked to say it in one sentence. "Even bigger"
goes on from the last change for ten minutes, for sizes and steps only. "Undo"
means the last change, for an hour, and only when nothing else is named.

An answer that is asked for again (Retry) belongs to the same message. What was
changed, asked or undone for that message is not done a second time. One answer
makes at most five changes and two cards that only open a page.

A program has no message to look at. It has the scope, 30 changes per hour, and
at most three cards waiting. Revoking its key closes them, and so does a
restart. After a no the same program is not heard about the same setting for a
day.

**What is kept.** `SettingChanges` is the only thing that writes, and keeps the
changes under `companion.setting_changes`: on this device, in no backup and no
sync, forgotten when another account signs in. "Changed by AI" in the AI
settings lists them. There is room for 60 changes and, apart from them, for 40
cards, refusals and requests that changed nothing. The newest change of every
setting stays whatever its age. When there are too many, older changes of the
same setting become one, which leads back to the first value.

Undo is there as long as the setting still has the value of the change. It puts
back all that was stored (`SettingKeep`): "never chosen" where that was so, the
quiet hours with what they let through, a mute with its end. The conversation
holds only the id of a change. The audit log says the id of the setting and the
status, no value and no chat.

**In the prompt** are three short tool descriptions and one rule. The settings
are not: `change_setting` takes a name in any language, and `find_settings`
returns at most six. `ai_settings_tools_test.dart` measures it.

## Scheduled messages

There is one list, `MessageScheduler`, whoever put something on it. It sends
only while the app runs; what came due before goes out when it is next opened.
The cards, the list and the tools all say so.

Nothing goes out twice:

- The list belongs to one device. It does not sync, Sennit Web does not get it,
  and out of a backup it comes marked as nobody's: those messages wait for the
  user, since they may have gone out meanwhile.
- Before a copy leaves, that is stored. One found like that after a crash is not
  sent again; the user sees that it may have arrived and decides.
- One that failed is not tried again by itself either. The user gets a
  notification, and "Send again" reaches only those who did not get it.
- Being offline is not a failure: the message is then in the chat's own send
  queue, which carries on with one transaction id.

## Cards and backups

What tools returned is never stored; the conversation holds the words and the
cards. The switches, the mode, the trusted chats, the servers and their secrets
never go into a backup.

A card can be sent only while its id is in `companion.open_cards`, which stays
on the device and out of backups. The id is taken out before the message goes
out. A card that waits in a restored conversation without being on that list
shows as not confirmed and has no Send button: it may have been sent after the
backup was made.

## Other servers

Streamable HTTP over https; plain http only to an address that is local by
itself. Redirects are not followed, answers are cut off at 1 MB, and requests
from the server are ignored. Address and token are in the platform keychain;
the settings hold the name, the host and the decisions. Not there: OAuth,
stdio.

## Models

Whether a model can use tools is tried once with a harmless request and kept
per endpoint and model. One that cannot answers without them, and the settings
say so. The model on the device gets none.
