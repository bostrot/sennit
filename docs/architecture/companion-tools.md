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
| "Using …", questions and Stop | `CompanionToolDesk` |
| Which chats exist for it | `companionChats`, `VisibleChatsDataSource` |
| Talking to another server | `McpHttpClient` in `weft_mcp` |

Sennit's own tools run through `WeftToolRegistry.view`: the MCP server's
registry over a narrower data source, called in-process. No port, no key, and
the server may be off.

## Rules that hold in every mode

- A switch decides what exists; a mode only decides what asks.
- The settings are written by the screens alone. No tool changes them. The one
  exception is a server's list of tools, which can only take permission away.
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
- **Keys from before `send_message` asked** carry no `asks` mark.
  `kExistingMcpKeysAsk` says whether they ask as well, or keep sending to one
  chat without asking until the user picks a mode on the MCP page.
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
