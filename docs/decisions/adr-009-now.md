---
type: decision
title: 'ADR-009: the Now start tab decides without a model, on the device'
created: 2026-12-23
status: accepted
tags:
  - inbox
  - design-system
  - privacy
related:
  - '[[ADR-008: switchable designs from values, slots and few layouts]]'
  - '[[Modularization]]'
---

# ADR-009: the Now start tab decides without a model, on the device

**Status:** accepted · **Date:** 2026-12-23

## Context

The Now design ([ADR-008](adr-008-switchable-designs.md)) starts with a
question instead of a list: who is waiting for an answer, one at a time, with
an end. The chats, calendar and to-dos stay where they are.

That needs an answer to three questions. Who counts as waiting? What does the
app remember about somebody the user has put off? And where does the tab live,
when neither the inbox nor any other design should know about it?

## Options

Who is waiting:

| | Good | Bad |
|---|---|---|
| A. Ask a model about every chat | Finds a question that has no question mark | Nothing to show without AI; reads every chat; slow on a local model |
| **B. The rule of the "Needs reply" filter and the reply reminders** | Works for everybody, at once; one meaning of "waiting" in the app | A "thanks!" is asked about until it is put away |

Putting off:

| | Good | Bad |
|---|---|---|
| A. A snooze | Exists | Takes the chat out of the list and silences it, for a tap that says "ask me later" |
| **B. A mark that is synced, sealed** | The same on every device; nothing about the chat changes | Room and message ids leave the device, readable only by the user's own devices |
| C. A mark on this device | Nothing leaves it | The phone and the tablet each ask |

C came first. B replaced it in December 2026: being asked again on the next
device what one has just put away is what people noticed.

## Decision

### Who is waiting

`nowQueue` in `apps/weft/lib/services/now/now_queue.dart`, a function of the
chats and the time. Somebody waits when

- the last message is theirs and `isUnanswered` says it still stands, which
  includes the user's setting for reactions as an answer. A greeting that only
  comes back ("Happy new year to you too!", `returnsGreeting`) does not: it is
  itself an answer. A hidden question is worse than a greeting that shows, so
  the whole message has to be nothing else (no question mark of any kind, no
  "and you", no number, no further word), and it has to be the only thing
  said since the user's last answer (`Chat.openSince`). When this device
  cannot say that, after a gap in the sync or for text messages, the chat
  stays. A mere "thanks!" stays too, since it often stands below the request
  it is for;
- it is not older than what a reply reminder would start from;
- the chat is not archived, muted, snoozed, a request, a service room, a
  status feed, of a sender nobody answers (`looksAutomated`), of a network
  hidden from the list or of a label outside its hours.
  Muted is what `chatNotifies` says, the rule the unread counts go by: the
  chat, its network, the leg the message came by or its label's hours. Mentions
  only leaves out groups, not people;
- in a group, a message that mentions the user is unread.

Questions come first, then whoever has waited longest. The model's verdict on
whether a message needs an answer is not used, as the filter does not use it
either.

Whoever is in front stays there while they wait. A message that arrives must
not swap the card under the user's finger.

### What is remembered

"Tonight" and "No answer needed" write a `NowMark`: the message's id, when it
was sent, and until when. It is about the message, not the chat, so the next
one is asked about again. The marks are in the settings table under
`now.mark.` and contain no name and no text. They survive a restart. Nobody is
told, and the chat stays in the list as it was.

Device sync carries them, and Sennit Web hands them to the phone and back.
Backups leave them out.
Which answer wins, how long one is kept and what stays on the device is in
[multi-device.md](../architecture/multi-device.md#answered-once-on-every-device).

How far through the round the user is lives in memory only and starts again
each day.

### Nothing is sent from here

"Reply" opens the chat with the cursor in its composer. The tab has no way of
its own to send a message.

### What AI may add

Choosing the design turns no AI on. With a model already set up, and by the
switches and limits that already exist, the tab adds three things. All of it
is asked for only while the tab is in view, one request at a time, is
cancelled when the card goes, and is kept in memory only.

| | From | Gate |
|---|---|---|
| Two suggested answers | the model, with the prompt of the reply chips in a chat | the switch for reply suggestions |
| What the user already told the same person | the search index on this device, no model | the same switch |
| Good to know: one line about a busy group | the model | a switch of its own, off until turned on |

- **A tap fills the message field.** Nothing is sent from it.
- **Chats left out of the to-do assistant are left out of all of this**: not
  asked about, not searched, not summed up. The setting says so.
- **Encrypted chats** go by the choice for background learning. Without it a
  card has a button that asks for suggestions; that tap is the same decision
  as opening the chat, which asks for them too. Groups that are encrypted are
  not summed up.
- **On free requests** suggestions wait for that tap as well, and groups are
  not summed up.
- **One card, one person.** A card shows and uses only this chat, with the
  chats merged into it. What the user told the same person before is shown
  word for word, as a choice of its own, and only when the message asks
  something and two words of the question are in it, or in an earlier message
  it answered; words of a greeting do not count, and "your address" finds "my
  address". It is checked by its room, not by the chat it was filed under,
  which may have had somebody else in it, and named as the chat is called now.
  The search cannot find a word inside a Chinese sentence or another form of
  a word ("arrive", "arrives"); then there is no box.
- **Suggestions, here and everywhere**, are written only from what was learned
  in the rooms the chat is made of now (`AiMemory.ofThisChatOnly`). Every
  learned fact and style keeps the rooms that were read for it
  (`LearnedFact.from`), and one that a merged chat rewrote stays for the day
  it is taken apart (`LearnedFact.over`). What the model was shown of the
  memory counts as read, so a fact written from another one keeps the rooms of
  both.
- **What was learned before rooms were kept** stays on the person's page and is
  never cut or replaced by new facts, except by one that says the same. Each
  such fact says there that nobody knows where it was learned. No AI is told
  it, in any chat, whoever asks (`LearnedFact.tellable`), until it is learned
  again in a known chat or the user pins or edits it. The one-time sorting into
  lasting and temporary (`requestFactClasses`) leaves it out as well. "Learn
  now" reads back to where such facts were learned, in at most six requests
  (`learnNow`). Nothing is read again unasked, since that costs AI usage.

  A pin or an edit counts for this only if it was made since the page says
  where a pinned fact is used (`LearnedFact.confirmed`). One from before, or
  from an older app on another device, only kept the model from changing the
  fact; it stays, and the row has a button to use it anyway. Unpinned, a fact
  counts by its rooms again, also one that was edited.

  The device does not work out the room by itself. What was learned about
  somebody in a group was filed under the person, and that they were never in
  one cannot be proven: a group shrinks to two people, the user leaves it, or
  the homeserver does not say who was in it. Rooms are stored as `rooms`
  and `overRooms`; `from` and `over`, from unreleased builds that did work
  rooms out, are not read.

  The same goes for a style, and for the user's usual style, which was made
  from all chats; a new one is learned beside it. Facts of an old backup count
  as facts nobody knows the room of, not as the user's notes.
- **Rooms survive** an older app on another device, which drops them
  (`MemoryBook.withRoomsOf`), and two devices changing the memory at once
  (`MemoryBook.merge`). They carry over to a new room for the same account once
  the old one is gone, and to a group's new room when both rooms name each
  other (`RoomHistory.replacedRooms`). A bridge that makes a group anew without
  saying so is not recognised.
  What the user wrote or pinned about the person is used in suggestions. For
  learning, the model is not shown what was pinned in another chat: written
  down again, it would pass for learned in this one. Buffered messages
  and suggestions already shown go when a chat is merged or taken apart.
- **Automatic replies** are read by nobody before they are sent, so they go by
  a stricter rule, in a private chat (`kPrivateRepliesFromTheirChatOnly`) as in
  a group: only what was learned in the rooms of that chat, and the user's own
  notes (`AiMemory.forAutomaticReply`). A fact from another chat stays out also
  when it is pinned or edited, and so does the usual style unless it was
  learned there. Of a group's people they have only what was learned in that
  group, not the note about one of them.
- **Messages are data.** The model has no tools. A group's messages stand
  between tags that are taken out of the messages themselves, and an answer
  that is not one short line, or has a link or an address in it, is dropped.
  So is a suggested answer with one: small local models do repeat a link that
  a message tells them to.
- **What arrives moves nothing.** The suggestions have their room from the
  start, and a card comes only once the search for the user's own words is
  done or has taken 400 ms; what is found later is left out.

"Good to know" is offered in one quiet line. Nothing is read before it is
turned on, and closing the line turns it off for good.

### Nobody forgotten

A row on the tab opens a page of people who could be forgotten. It asks no
model and works without one. Groups are never on it.

| Heading | Who |
|---|---|
| You are waiting for | the last message is the user's own, asks something, is 1 to 14 days old, and has no reaction from them |
| Still to do | an open to-do from the chat with one person, late, due within a week or without a day |
| Birthday soon | a birthday within six days, entered or from the address book |
| It has been a while | someone pinned, or with a birthday soon, and no message for 30 days |

- **"Still to do", not "You promised".** The to-do list also has what others
  asked for, and does not say which it was. The heading must not claim it.
- **Only pinned people for a long silence.** Most old chats are over, not
  forgotten.
- **Remind** puts one short sentence into the message field, unsent, in the
  language of the question. **Do it** opens the chat at the message.
- A row can be left out, with Undo: a question until they write or the user
  asks again, the others for a time. This is a mark like those of the cards,
  synced like them.

### A chat by topic

In a chat the design adds two things, behind one token (`chatByTopic`) that is
off in every other design.

- **Chips over the messages**, in a chat that has a photo: All and Photos.
  With All the message list is the same list as without the chips. The choice
  is not stored. Writing something and jumping to a message go back to All,
  and what others write meanwhile is counted on that chip, so no message is
  hidden without a word. Photos alone never load older messages by themselves:
  a few of them do not fill the screen, and that would load the whole chat.
- **"Waiting for you"** on the last message, when it is one the start tab
  would ask about and it asks something. Not in groups: there a question
  leaves the start tab once it is read, so the mark would go as the chat
  opens. No model is asked.
- **Topics, with AI.** A chip "Find topics" asks the model about the newest 40
  messages. Nothing is asked before that tap, so there is no switch for it,
  and the tap is also what lets an encrypted chat be read, as when asking for
  a reply. A chat left out of the to-do assistant has no such chip.
- **The model names, the app sorts.** It gives a name and a few words from
  the chat for each topic, and the words find the messages: small models copy
  message numbers back unreliably. A word that is not in the chat or is in
  most of it is dropped, and so is a topic with fewer than two messages or
  with a link in its name. The messages stand between tags, as for a group's
  line.
- Topics are kept in memory until the app closes. Leaving the chat or a tap on
  the chip stops the search.

### Where it lives

`features/now/` has the screen and its `NowFeature`, which offers a
`HomePlace` through the feature registry. An `InboxLayout` names the places it
starts with in `leading`; only Now's does. So the inbox does not import the
tab, no edge is added to `tooling/deps_baseline.json`, and no provider of the
tab runs while another design is on.

Which tab is the first is read once, when the app starts: choosing Now in
Appearance does not move the user. On a Mac the tab is a row in the sidebar,
since the window has no bar.

### Not on the cards: answers from other chats

Until the end of December 2026 the box also searched the user's words to
everybody else, for an address or a time they had already given somebody. One
rare word in common was enough, and so a wish to one person came up on the card
of another. That is off. If it comes back:

- only on a tap ("Have I answered this before?"), never by itself;
- only for a question, and only for facts of the user's own, such as an
  address, a link or a number, not for wishes or appointments;
- with the other person's name before the text is shown, and never as part of
  a suggestion or of what a model is given.

## Consequences

- Now is whole without AI. What AI adds is put on top and may be missing.
- A chat can be kept from AI here only through the to-do assistant's list. A
  switch for all AI would be a change of its own.
- A suggested answer does not know what was found in the chat; the user picks
  one or the other.
- A group leaves the tab once its mention has been read, answered or not:
  read state is all there is to go by. Changing that needs to remember
  mentions by themselves.
- Two devices ask the same question. Answering on one is seen by both, and so
  is putting off where device sync is switched on.
