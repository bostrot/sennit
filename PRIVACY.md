# Sennit Privacy Policy

*Published at <https://erictrenkel.com/apps/sennit/privacy.html> — that
hosted copy is the one the app stores link to.*

*Effective: 30 December 2026*

Sennit is a messenger for Matrix and the networks bridged into it. No ads, no
tracking, and no telemetry unless you opt in to anonymous usage statistics.
No account with us is required: with your own Matrix server and local AI, the
developer of Sennit **cannot** see your data. Our community server
(matrix.aachen.dev) and Sennit AI are optional; the hosted copy of this policy
describes what they store when you choose them.

## What Sennit collects

Nothing, unless you opt in to anonymous usage statistics (below). The app
contains no crash reporting service, no advertising SDKs, and no tracking of
any kind. Unless you choose our community server or Sennit AI, the developer
operates no server that your messages or contacts ever reach. The exceptions,
licence checks in builds downloaded outside the app stores and the push
gateway the App Store and Google Play versions use for notifications, are
described under *Sennit Pro* and *Push notifications* below.

## Anonymous usage statistics (opt-in)

Sennit uses [Plausible](https://plausible.io/data-policy), a
privacy-friendly analytics tool without cookies, **only if you opt in**. It is
off until you say yes: Sennit asks once on each device, as the last step of the
first start, or once in the chat list if you had the app before and were never
asked. Nothing is sent before you say yes. You do not have to answer: going on
or closing the question is a no.

If you say yes, this is all that is sent:

- **App starts:** at most once per calendar day (UTC) that Sennit was opened on
  the device, and each time you start it that the chat list was shown. The day
  of the last count is kept on your device.
- **Pages opened:** which kind of page, never which chat, person or messenger
  it showed or what you searched for. There are only these: `/` (the chat list,
  at a start), `/chat`, `/chat-info`, `/media`, `/search`, `/new-chat`,
  `/requests`, `/threads`, `/saved-messages`, `/scheduled`, `/broadcasts`,
  `/status`, `/call`, `/calendar`, `/todo`, `/ai-companion`, `/messengers`,
  `/discover`, `/settings`, `/settings/ai`, `/settings/notifications`,
  `/settings/security`, `/settings/backup`, `/settings/device-sync`,
  `/settings/sennit-web` and `/settings/pro`. Other pages are not counted.
- **Messengers connected:** that a messenger was connected, with its name (such
  as Signal). Never your account, number or name there.
- **Features used:** that an AI feature was used and which (translate, quick
  message or transcription), and that device sync was switched on.
- **With each of these:** the app version and the system (such as Android). The
  daily count also has the system's main version number (such as 16; on Linux
  the kernel's).

What else there is to know:

- **No lasting ID:** the app sends no ID of you, your device or your account.
  As with every request, our server sees the IP address and the name the app
  gives itself, which holds nothing but the system. From both, the site name
  and a random value, Plausible calculates a value on the server, to tell how
  many visitors there were on a day, and stores it with each event. So the
  events of one day from one device can be linked with each other. The random
  value is replaced every day and old ones are deleted, so the calculated value
  changes daily and is not a lasting ID. Plausible does not store the IP
  address.
- **Country, region and city:** Plausible works them out from the IP address and
  stores them with each event, and we see them. It does not store the IP
  address itself. The place is approximate and can be wrong.
- **What is never sent:** message content, search words, contacts, names,
  Matrix IDs, room IDs or anything you type. There are no cookies and no
  identifier that follows you across apps, sites or days.
- **Your answer is for one device.** Each of your devices asks for itself,
  unless you said no to the earlier question (up to version 1.0.53): then you
  are not asked again, and can switch it on in Settings → Privacy & security.
  The answer and the day of the last count are neither synced nor put into a
  backup.
- **Sennit Web** is not counted with this answer: it is a window to your
  phone, which is.
- **If you said yes to the earlier question,** the one Sennit asked up to
  version 1.0.53, that yes stays as it was, and you are not asked again. For
  you the daily count leaves out the system's version number. Sennit also sends
  every screen you open, named after the screen (for example `/ai-settings` or
  `/chat`, never which chat), the messengers and features listed above, and
  Sennit Pro bought (store or licence key). These carry the app version, the
  system without its version number, and the screen width, from which Plausible
  derives the kind of device. That answer syncs to your other devices if you
  use device sync, and is part of a backup; a no you gave to the earlier
  question always wins over a yes there. Sennit Web follows your phone in this:
  a browser is counted once a day as well, with "web" as the system, and sends
  the same events. Sennit leaves out the address it was opened at. A browser
  adds some things to every request that no page can take out: its own name and
  version, the kind of system it runs on, and your preferred languages.
  Settings → Privacy & security shows which of the two applies to you.
  Switching off ends the earlier yes on all devices that sync; if you switch it
  on again, only what is listed at the top is sent, and only from that device.
- **"What stopped you?"** If the earlier yes applies to you and you leave
  connecting a messenger without a connection, Sennit may ask what stopped
  you. The earlier question did not mention this, so nothing is sent by
  itself: only if you pick one of the four fixed answers, that answer and the
  name of the messenger are sent, as the question says. If you skip it,
  nothing is sent.
- **Where it goes:** Plausible Community Edition, self-hosted by us at
  `analytics.bostrot.com`, on our own server in Germany, reached through
  Cloudflare. It does not go to the company behind Plausible, is not shared
  with anyone and not used for advertising. The linked policy describes how
  Plausible works in their own hosted service.
- **Legal basis:** your consent, Art. 6(1)(a) GDPR.
- **Withdrawing:** switch off Settings → Privacy & security → *Share
  anonymous usage statistics* at any time, on each device you allowed it on; it
  takes effect immediately. An earlier yes can also be switched off for one
  browser in Sennit Web. There, a browser set to send "Do Not Track" or Global
  Privacy Control sends nothing, whatever the setting says.
- **Retention:** Plausible keeps each single event with its time, the country,
  region and city and the value that changes daily, but not your IP address,
  for as long as the statistics are useful to us. We look only at totals, not
  at single events.

## Sennit Pro

Sennit Pro is an optional one-time purchase.

- **From the App Store or Google Play:** Apple or Google handle the payment
  and tell the app whether you own Pro. The developer receives the store's
  usual sales reports, which contain no messages, contacts or other content
  from the app.
- **Builds downloaded from the project's release page:** you buy a licence
  key through Stripe. Stripe processes the payment, and the developer keeps
  your email address and licence key to deliver and support the licence.
  A key works on up to five devices at a time. To count them, the app sends
  the developer's licence service the key, the platform (for example
  "Windows") and an **anonymous device ID**: a salted hash of a random number
  made up for this install, which says nothing about you or your hardware.
  It sends no account, name or app data. It does so when you enter the key,
  at app start and about once a week. The service keeps, per key, each
  device's ID, platform, the name you give it and when it was first and last
  seen; a device not seen for 180 days is deleted.

## Sennit AI

Sennit AI is an optional subscription that brings an AI model for Sennit's
AI features. It is off unless you pick it in Settings → AI and either
subscribe or turn on its free requests (a few each month without a
subscription), after a step in the app that says what is sent where. Nothing
is sent to Sennit AI before that. If you use a model on your device or your
own server, nothing is sent to Sennit AI at all.

- **What is sent, and when.** Only what an AI feature you use needs — for
  example the recent messages of the chat you asked for a reply suggestion
  in, or the one picture you asked to have described — and only for that
  request; search by meaning, below, is the one exception. Pictures are
  shrunk and their metadata (such as where they were taken) removed first.
- **Search by meaning.** Only if you subscribe and agree to it in the app.
  Then the text of your messages, old and new, and what you search for are
  sent to Sennit AI, which turns them into numbers that describe their
  meaning. The numbers are kept on your device only. You choose whether
  end-to-end encrypted chats are included. Chats you left out of the AI are
  never sent. You can switch it off at any time in Settings > AI.
- **Where it goes.** To Sennit's gateway, run by the developer in Germany,
  and from there to an AI hosting provider, which runs an open model and
  processes the request on servers in the EU, only on the developer's behalf
  and under a data processing agreement (Art. 28 GDPR). No other AI provider
  sees it.
- **What is kept.** Your prompts and the AI's replies are not stored or
  logged — neither by us nor by our AI hosting provider — and never used to
  train models. What is kept are usage counts: the time of each request and
  its number of tokens, for your monthly limit and for billing (the hosting
  provider keeps the same, without content, for its invoices to us). The
  gateway also keeps, per account, an HMAC of your Matrix ID (not the ID
  itself), your access key, which purchase is yours and until when, and how
  much of the month's allowance you have used. It deletes these 30 days
  after the subscription ends.
- **Free requests.** They are text only, and features that run by
  themselves in the background (learning about people, smart reply
  reminders) are not used on them. For them the gateway keeps, per account,
  the same HMAC of your Matrix ID, a separate access key and how many free
  requests you made this month and last month. It deletes the key and the
  counts after 60 days without a free request.
- **Proving the account.** To give every device of your account the same
  access, the app asks your homeserver for an OpenID token, which says who
  you are and nothing else, and the gateway asks your homeserver whose token
  it is.
- **Payment.** Apple, Google or, for downloaded builds, Stripe process the
  payment. The gateway asks them whether the subscription is active; they do
  not receive any content from the app. The gateway also counts, per month
  and store, how many trials started and how many became paid
  subscriptions, and how many accounts used up their free requests: totals
  only, linked to no account.
- **Other people's messages.** Messages you ask about may contain what
  others wrote to you. They are processed only to answer your request or, if
  you agreed to search by meaning, to prepare that search, as above, and not
  kept.

Legal basis: performance of the contract (Art. 6(1)(b) GDPR).

## Push notifications

The App Store and Google Play versions can wake your phone when a message
arrives while Sennit is closed. Before they do, Sennit explains this once and
asks you.

- **What is sent:** this device's push token, the ID of the room and of the
  event, your unread count, and the time. Never the message text, the sender
  or the room name: Sennit asks your homeserver for "event ID only"
  notifications, and fetches and decrypts the message itself, on your device.
- **Who gets it:** your homeserver sends it to Sennit's push gateway
  (push.bostrot.com, run by the developer in Germany), which passes it to
  Google (Firebase Cloud Messaging) on Android or Apple (Apple Push
  Notification service) on iOS for delivery to your device. Google and Apple
  handle it under their own privacy policies.
- **What the gateway keeps:** nothing that links your token to your account
  or to a conversation. It keeps no access log; its error log is deleted
  after 7 days.
- **Your choice:** in Settings → Notifications → Advanced → Push you
  can use your own gateway instead, or turn push off, which removes this device from your
  homeserver and deletes the push token. On Android, the built-in connection
  and UnifiedPush notify you without Google or Sennit's gateway. Builds from
  the release page do not use Sennit's gateway unless you choose it.

## Where your data goes

Apart from the push gateway described above, Sennit talks only to servers
**you** configure:

- **Your Matrix homeserver.** Messages, media, contacts and encryption keys
  sync with the homeserver you sign in to. That server is operated by you or
  by whoever you chose — its privacy practices are its operator's.
  **Link previews** are fetched by that homeserver, never by your device, so
  the linked site does not see your IP address. They are on for chats that
  are not end-to-end encrypted (the homeserver already holds those messages)
  and off for encrypted chats unless you turn them on in Settings →
  Privacy & security → Link previews, because asking tells the homeserver a link it could not otherwise
  read. Previews a bridge attached to a message are shown without asking
  anyone. A link you type is previewed the same way, and the card you see
  above the message field is sent with your message; you can remove it
  before sending. You can switch previews off entirely.
- **Bridges you install** on your own infrastructure relay messages to
  third-party networks (for example WhatsApp or Telegram). Those networks
  see what any client on them sees; the bridge runs under your control.
- **Optional AI endpoints.** Voice transcription, reply suggestions, quick
  messages and auto-reply only run if you configure an endpoint for them;
  semantic search embeddings only if you do so, or if you subscribe to Sennit
  AI and agree to it. A quick message sends the last twelve
  messages of the chat you picked it in, only when you pick it, and its
  draft lands in the composer — nothing is sent to the chat until you do. On-device models never send audio or text anywhere. If
  you point Sennit at a remote endpoint, the content you asked it to process
  is sent to that endpoint — which, again, you chose and control.
- **Personal memory.** Notes you write about a chat ("This chat") or a
  person ("About …", on the contact screen), and the facts Sennit learns for
  them, stay on your device, encrypted in the platform keychain, and are not
  synced to your other devices. Nothing is sent to your AI endpoint until you
  turn on "Use personal memory in AI" — then every AI feature (reply
  suggestions, quick messages, auto-replies, to-dos and calendar titles)
  sends a shortened memory of the chat and its people with its request. With
  "Learn automatically" on (the default once memory is on), Sennit sends an
  active chat's recent messages to the same endpoint after about 30 new
  messages or once a day, only while the app is open, and writes what it
  learns into the memory, marked with when it was learned, for you to edit,
  pin, delete or undo. "Learn now" does the same on request. Both skip
  end-to-end encrypted chats unless you allow them. What is learned includes
  a short description of how you write in each chat and how the other person
  writes; reply suggestions, quick messages and auto-replies send it along
  with up to ten of your own recent messages in that chat as examples — from
  an encrypted chat only if you allow learning from those.
- **AI companion.** Off until you turn it on. Its conversation and the notes
  it keeps about you stay on this device and in your encrypted backups, are
  not synced to your other devices and are used for nothing else; you can view
  and delete the notes, or the whole conversation, in its settings. A backup
  made before that still holds them. What you write to it, its
  recent messages and those notes are sent to the AI you set up (Sennit AI,
  your own server, or nowhere with the model on this device) when it
  answers or, if you let it, when it writes to you first. Your chats with
  other people are not sent for it unless you turn on its tools, below.
- **AI companion: tools.** All off until you turn them on, each on its own.
  - *Use Sennit: read* lets it search and read your chats, contacts, to-dos
    and calendar when you ask for something that needs them. What it looks up
    is sent to the AI you set up. It never sees archived, snoozed or hidden
    chats, chat requests, chats you left out here or left out of the to-do
    assistant, or networks you keep from remote AI; end-to-end encrypted
    chats only after a switch of their own.
  - *Use Sennit: write to people* lets it write messages in your name, now
    or scheduled for later, to one chat or to a broadcast list. By default
    every message waits for you to tap Send or Schedule. You can let it send
    without asking, to chats you pick or to everyone; each such message is
    shown in its chat, and after a few people it asks again.
  - *Use Sennit: change settings* lets it change how Sennit looks and sounds
    when you ask for it in your own words, with Undo. What others notice,
    what is about your privacy, what uses mobile data and what may send,
    share or let an AI read something changes only after your tap, and so
    does what would keep messages silent with no end. So does every other
    change in "Ask every time", and once the companion has read any of your
    data in Sennit, an answer of another server or a text you pasted. The lock, your keys, backups, accounts,
    devices, deleting and its own permissions it cannot change at all.
    Settings it looks up or changes are sent to the AI you set up, with their
    values, but no address, key or token. Text in chats, quotes and pages
    never changes a setting.
  - *MCP servers* you add receive what the companion passes to their tools,
    which can include what it read, and their answers go to your AI. By
    default you are asked before each call and shown everything it would
    send. Once the companion has read any of your data in Sennit, it asks
    before every such call, even for a tool you allowed for good, until you
    delete the conversation; only the mode that never asks does not. A
    server's address and access token stay in this device's secure
    storage.
  - Programs you connect to Sennit's own MCP server with a key follow the
    same setting. What they ask for waits in Sennit for you, and the program
    is told whether you agreed. These requests stay on this device. A
    program can change settings only with a permission of its own, off
    unless you tick it for its key, and within the same limits: in "Ask
    every time" each change waits for your tap. After a no it cannot ask for
    the same change again for a day.
  - What an AI or a program changed is listed under "Changed by AI" on this
    device, and nowhere else.
  - None of these choices is synced or put into a backup, and messages the
    companion starts on its own never use a tool. The tools do not work with
    the model on this device.

## Auto-reply

Sennit can answer messages for you, using the same model endpoint you
configured above and no other. Nothing about this feature reaches the
developer, and there is no service in the middle.

- It is **off until you write a rule and switch that rule on**. A rule you
  have saved but not enabled sends nothing.
- When a rule fires, Sennit sends your prompt and **the last few messages of
  that conversation** to your endpoint, and sends what comes back as a
  message from you. Nothing else about the conversation is included.
- The reply is marked as machine-written, so you and anyone using a client
  that understands the marker can tell it apart from something you typed.
- **The conversation stays unread.** Sennit does not send a read receipt for
  an auto-reply and does not clear the badge — on this device or on your
  others. The other side is told a message arrived, not that theirs was
  read.
- Sennit never auto-replies to a message request from someone you have not
  answered. Replying would confirm your handle is live and being read, and
  that is a decision only you make.
- No conversation receives more than three automatic replies an hour,
  whatever your rules say. This limit is not adjustable.

## SMS (Android only)

On Android, Sennit can be your default messaging app. This is optional and
off until you choose Sennit in Android's own "Default SMS app" dialog; until
then Sennit cannot read or send text messages at all.

- **What it reads.** While it holds that role, Sennit reads, receives and
  sends the SMS and MMS on your phone so they appear in the same inbox as
  your other conversations.
- **Where they go.** Nowhere new. Text messages stay in Android's message
  store on your device and travel over your carrier, as they do with any
  SMS app. Sennit does not upload them to your Matrix homeserver, to a
  bridge, or to the developer.
- **On-device use.** Their text is added to the local search index, and a
  number that also has a chat on another network can be shown as one
  conversation. Both happen on the device.
- **Features you switch on.** If you configure a remote AI endpoint and use
  it on a text conversation — an auto-reply rule that covers SMS, for
  example — the content you asked it to process goes to that endpoint, as
  described above. A backup file you create may include your text messages;
  it is encrypted on your device as described under *Backups*.
- **SMS is not encrypted.** Your carrier and the recipient's carrier can
  read every text message. Sennit cannot change that, and says so above the
  composer whenever a message will go out as SMS.
- Choosing another default messaging app in Android's settings ends
  Sennit's access immediately.

## What stays on your device

- Message history, search indexes and media caches, stored locally. The
  message history and the search index are encrypted, with a key made on the
  device and held in the platform keystore/keychain. A Linux desktop without a
  secret service has nowhere to keep that key; there they are not encrypted,
  and Settings → Chats → Storage and media says so. On an iPhone where Sennit
  is your carrier messaging app, texts are kept in separate files, protected
  by iOS's own file encryption; their text in the search index is encrypted
  like the rest.
- Encryption keys, held in the platform keystore/keychain.
- Notes about chats and people (personal memory), held in the same keychain.
- Contact names, if you enable address-book matching. Matching happens
  entirely on the device; your address book is never uploaded.
- Notifications are decrypted on the device.

On Android, Sennit keeps all of this out of the system's own backup to your
Google account and out of the transfer to a new phone. To move to a new
phone, sign in there and restore a Sennit backup, described below.

## Backups

Sennit can write your history to a single `.sennit` file. That file is
**created on your device, encrypted on your device, and never uploaded**.
There is no Sennit cloud to upload it to.

- The file is encrypted with a passphrase you choose, using Argon2id and
  XChaCha20-Poly1305. The passphrase is not stored anywhere and is not
  recoverable — if you lose it, nobody can open the backup, including us.
- Where the file goes is entirely your choice: the system save dialog on
  desktop, the share sheet on mobile. If you put it somewhere that syncs to
  a cloud drive, that is your decision and that provider's terms apply to
  the encrypted file.
- A backup deliberately **excludes your encryption keys, your sign-in token
  and your bridge credentials**. Restoring history is not the same as
  signing in, and a file that could do both would be an account takeover in
  an attachment.
- Restoring reads only the file you pick. Nothing is contacted, and nothing
  is written until you have seen what the file contains.

## Permissions

Sennit asks for permissions only when a feature needs them: microphone for
voice messages and calls, camera for photos and QR device verification,
contacts for local name matching, location only when you explicitly share
it into a chat, notifications, and — on Android, only if you make Sennit
your default messaging app — SMS. Denying a permission disables only the
feature that wanted it.

## Your rights

Your data lives on your homeserver and your device. Deleting the app
removes its local data; your homeserver's data is managed through your
homeserver. There is nothing held by the developer to request, export, or
delete.

**Deleting your account.** Settings → Account → *Delete account* signs
every bridge out, asks your homeserver to deactivate the account and erase
what it can, and then deletes everything Sennit stored on the device. How
that works, and how to ask for deletion without the app, is at
<https://erictrenkel.com/apps/sennit/delete-account.html>.

## Changes and contact

Changes to this policy are published in this repository with the app's
release notes. Questions: **eric@bostrot.com**.
