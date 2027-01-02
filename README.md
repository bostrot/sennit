<p align="center">
  <img src="docs/images/sennit-icon.png" width="128" alt="Sennit icon" />
</p>

<h1 align="center">Sennit</h1>

<p align="center"><b>All your chats in one app, with an assistant that keeps track.</b></p>

Sennit is an open-source Matrix client made for bridges. WhatsApp, Signal,
Telegram and more land in one inbox, and one person on three networks can be
one chat. If you want, an assistant keeps a to-do list from your chats, turns
voice messages into text and suggests replies.

- **You have no server?** Start on our free community server: it is already
  filled in, so pick a name and a password. Or
  [set up your own](tooling/selfhost/) with Docker.
- **You run Matrix with bridges?** Sign in with your account. Sennit looks for
  your bridges; you can also add one by its address.
- **You want the assistant?** It works with a model on your device, your own
  server (Ollama, llama.cpp and others) or Sennit AI, our optional service in
  the EU.

Chatting is free. The assistant is part of Sennit Pro, a one-time purchase. A
build from source has everything switched on.

<p align="center">
  <a href="https://sennit.app"><b>sennit.app</b></a> ·
  <a href="#features">Features</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#install">Install</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#building">Building</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#sennit-pro">Sennit Pro</a> ·
  <a href="#license">License</a>
</p>

<p align="center">
  <a href="https://apps.apple.com/app/sennit-messenger/id6804951341"><img src="docs/images/badge-app-store.svg" width="144" height="48" alt="Download on the App Store" /></a>
  &nbsp;
  <a href="https://play.google.com/store/apps/details?id=com.bostrot.weft"><img src="docs/images/badge-google-play.png" width="161" height="48" alt="Get it on Google Play" /></a>
  <br />
  <a href="https://www.opensourcealternatives.to"><img src="https://www.opensourcealternatives.to/badge-osa.svg" alt="As seen on Open Source Alternatives" width="270" height="20"></a>
</p>

<p align="center">
  Desktop: <code>brew install --cask bostrot/tap/sennit</code> on macOS, or
  <a href="#install">Linux and Windows builds</a>
</p>

<p align="center">
  <img src="docs/images/now-start.webp" width="32%" alt="Start page of the Now design: a question from a friend with suggested answers" />
  <img src="docs/images/now-chats.webp" width="32%" alt="Chat list of the Now design: favourites, networks and conversations" />
  <img src="docs/images/now-chat.webp" width="32%" alt="One conversation with the same person over WhatsApp and Signal, Now design" />
</p>

<p align="center">
  The Now design. Since version 1.0.46 you can switch the design under
  <b>Appearance</b>: <a href="#other-designs">Clean, Bold or Classic</a>.
</p>

---

Sennit is built on [Matrix](https://matrix.org). Pair it with a homeserver
and [mautrix](https://github.com/mautrix) bridges, and every network your
contacts live on becomes one conversation list.

Chats between Matrix users can be end-to-end encrypted. A bridge to another
messenger has to read messages to pass them on. On our community server, we
run those bridges.

**Private by design.** No ads, no tracking. You need a Matrix account: one on
our community server, or one on a server you choose. The community server and
Sennit AI are optional.

## Features

**One inbox, really**
- 🧵 **Merged chats** — the same person on WhatsApp, Signal and Telegram
  collapses into a single thread. Replies ride the network the last message
  arrived on, or the one you pin. Identical names across networks merge
  automatically; everything else is a suggestion you decide.
- 🔀 Per-message network badges, per-network notification channels, and
  one-tap filtering by network. Hide a work bridge from the combined view and
  reach it only from its own entry.
- 📱 Android, iOS, macOS, Linux, Windows — with home-screen widgets, watch
  companions, share sheet integration and full desktop pointer UX
  (right-click menus, hover actions).

**Private by architecture**
- 🔒 End-to-end encryption for Matrix chats (vodozemac), with device
  verification, cross-signing and key backup.
- 🎙️ **On-device voice transcription** (Whisper or Cohere Transcribe) and
  **on-device semantic search** (embeddings + FTS5 + vector index) — or point
  both at endpoints you host. Nothing leaves your machines either way.
- 🤖 **AI reply suggestions** from your own OpenAI-compatible LLM (Ollama,
  llama.cpp, vLLM…), rendered as tappable chips on notifications.
- ⚡ **Quick messages** in the attach menu — a birthday wish, a thank-you,
  "on my way" — drafted by your LLM in the chat's language with the other
  person's first name, into the composer for you to check and send.
- 🔕 Read receipts, typing indicators and presence — sent and shown, with a
  privacy switch for each.
- 📊 **No analytics unless you opt in.** Each device asks once whether Sennit
  may count how it is used (not again if you said no to the earlier question;
  the switch is in Settings): app starts, kinds of pages opened, messengers
  connected and features used, with app version, system, country and city, no
  lasting ID, never your chats or contacts. It goes to our self-hosted
  Plausible, a privacy-friendly analytics tool without cookies. No is the
  default and can be changed any time. See [PRIVACY.md](PRIVACY.md).
- ⏳ **Disappearing messages**, per conversation: erase after an hour, a day or
  ninety days, counted from when a message arrived or from when you read it.
  Your own messages are redacted for everyone; the rest — text, photos and the
  bytes staged on disk — go from this device.

**Reliable in the real world**
- 🔔 Background delivery without Google: a built-in connection service
  (foreground service holding your own sync), or
  [UnifiedPush](https://unifiedpush.org)/ntfy if you prefer one distributor
  for all your apps. Messages decrypt on-device into full notifications
  with inline reply. The App Store and Google Play builds can also wake
  your phone through Firebase / Apple push, relayed by our push gateway;
  the connection service and UnifiedPush don't need it.
- 📅 Calendar invites negotiated inside chats (accept / decline / propose a
  new time), location sharing, polls, voice messages, PDF preview,
  scheduled sending, reminders, and Home&nbsp;Assistant / paperless-ngx
  integrations.
- 🛠️ An embedded [MCP](https://modelcontextprotocol.io) server, so your own
  agents can search, send, schedule and change settings through Sennit —
  guarded by scoped API keys, and by default nothing is sent without your OK.

## Screenshots

<p align="center">
  <img src="docs/images/now-todos.webp" width="32%" alt="To-do list with points, due dates and the chats the to-dos came from" />
  <img src="docs/images/now-ai.webp" width="32%" alt="Chat with the AI companion about food for a picnic" />
  <img src="docs/images/now-appearance.webp" width="32%" alt="Appearance settings with the four designs, theme and accent colour" />
</p>

<p align="center">
  <img src="docs/images/now-start-dark.webp" width="32%" alt="Start page of the Now design, dark" />
  <img src="docs/images/now-calendar-dark.webp" width="32%" alt="Calendar month with appointments, dark" />
  <img src="docs/images/now-photos-dark.webp" width="32%" alt="Photo and video in a group chat, dark" />
</p>

<p align="center">
  <img src="docs/images/now-desktop.webp" width="97%" alt="Chat list and an open conversation side by side in a wide window" />
</p>

### Other designs

<details>
<summary><b>Clean</b>: plain and calm</summary>
<br />

<p align="center">
  <img src="docs/images/clean-chats.webp" width="32%" alt="Chat list, Clean design" />
  <img src="docs/images/clean-chat.webp" width="32%" alt="Conversation over WhatsApp and Signal, Clean design" />
  <img src="docs/images/clean-todos.webp" width="32%" alt="To-do list, Clean design" />
</p>

</details>

<details>
<summary><b>Bold</b>: large type and cards</summary>
<br />

<p align="center">
  <img src="docs/images/bold-chats.webp" width="32%" alt="Chat list, Bold design" />
  <img src="docs/images/bold-chat.webp" width="32%" alt="Conversation over WhatsApp and Signal, Bold design" />
  <img src="docs/images/bold-todos.webp" width="32%" alt="To-do list, Bold design" />
</p>

</details>

<details>
<summary><b>Classic</b>: the original look</summary>
<br />

<p align="center">
  <img src="docs/images/classic-chats.webp" width="32%" alt="Chat list, Classic design" />
  <img src="docs/images/classic-chat.webp" width="32%" alt="Conversation over WhatsApp and Signal, Classic design" />
  <img src="docs/images/classic-todos.webp" width="32%" alt="To-do list, Classic design" />
</p>

</details>

## Install

On phones, get Sennit from the
[App Store](https://apps.apple.com/app/sennit-messenger/id6804951341) or
[Google Play](https://play.google.com/store/apps/details?id=com.bostrot.weft).

Desktop builds are attached to every
[GitHub release](https://github.com/bostrot/sennit/releases/latest). The
one-liners below fetch the latest one; set `VERSION=1.0.6` (or
`$env:VERSION = '1.0.6'` on Windows) first to pin a release. Prefer to read
before you pipe? The scripts live in [`tooling/install/`](tooling/install/).

<details>
<summary><b>macOS</b> (Apple silicon, macOS 14 or later)</summary>

With [Homebrew](https://brew.sh):

```bash
brew install --cask bostrot/tap/sennit
```

`brew upgrade` keeps it current, and `brew uninstall --cask --zap sennit`
removes it with its data. Or without Homebrew:

```bash
curl -fsSL https://raw.githubusercontent.com/bostrot/sennit/main/tooling/install/install.sh | sh
```

Installs the app into `/Applications` (or `~/Applications` if that isn't
writable), after checking the download against the SHA-256 the release lists
and the app's Developer ID signature. To do it by hand, download `*-macos.zip` from the release, unzip
it and drag the app into Applications.

</details>

<details>
<summary><b>Windows</b> (x64)</summary>

In PowerShell:

```powershell
irm https://raw.githubusercontent.com/bostrot/sennit/main/tooling/install/install.ps1 | iex
```

Installs for the current user into `%LOCALAPPDATA%\Programs` and adds a
Start menu shortcut — no admin rights needed. The download is checked against
the SHA-256 the release lists first. To do it by hand, download
`*-windows-x64.zip`, extract it anywhere and run `weft.exe`.

</details>

<details>
<summary><b>Linux</b> (x64)</summary>

Releases ship an x64 build; on arm64,
[build from source](#building) for now.

Install the runtime libraries first:

```bash
sudo apt install libgtk-3-0 libgles2 libsecret-1-0 libsqlite3-0 libmpv2   # Debian / Ubuntu
sudo dnf install gtk3 libglvnd-gles libsecret sqlite-libs mpv-libs         # Fedora
```

The app needs GTK 3, OpenGL ES, libsecret and glibc 2.38 or newer (Ubuntu
24.04, Debian 13, Fedora 40). libmpv plays voice messages. Two things are
optional: with FFmpeg 8 (`libavcodec.so.62`, as in Ubuntu 26.04) videos get a
preview picture, and on-device transcription needs glibc 2.43. Without them
the rest works the same. libjpeg and ONNX Runtime come with the app.

Then:

```bash
curl -fsSL https://raw.githubusercontent.com/bostrot/sennit/main/tooling/install/install.sh | sh
```

Installs into `~/.local/share`, links the binary into `~/.local/bin` and adds
a desktop entry to your app launcher, after checking the download against the
SHA-256 the release lists. At the end it names any library that is still
missing. To do it by hand, download
`*-linux-x64.tar.gz`, extract it and run `./weft`.

</details>

## Getting started

The quick way needs no server of your own: install Sennit, create an account
on the community server (it is free, with no guarantees) and connect your
messengers. Connecting takes a code or a pairing number; a phone can't scan a
code from its own screen.

Sennit is the *client*. To run your own server instead, you bring:

1. **A Matrix homeserver** — [Synapse](https://element-hq.github.io/synapse/)
   or any spec-compliant server you run.
2. **Bridges** for the networks you want —
   [mautrix-whatsapp](https://github.com/mautrix/whatsapp),
   [mautrix-signal](https://github.com/mautrix/signal),
   [mautrix-telegram](https://github.com/mautrix/telegram),
   [mautrix-gmessages](https://github.com/mautrix/gmessages), and friends.
3. Sennit, signed into your account. It discovers your bridges, walks you
   through their sign-in (with a code or a pairing number), and starts weaving.

**[`tooling/selfhost/`](tooling/selfhost/)** sets up the first two in one
Docker Compose stack: the homeserver with TLS, TURN for calls, push, and
every bridge Sennit supports, each one optional. `./setup.sh && docker
compose up -d` and you have a server that works with Sennit the way the
public one does.

[`tooling/docker/`](tooling/docker/) holds a throwaway Synapse for Sennit's
own integration and end-to-end tests — open registration, no TLS — not a
template for running your server.

> **A note on third-party networks:** bridges automate your own accounts on
> networks whose terms of service may not allow it. That is your call to
> make. The connection runs through a bridge on a server, not through the app.
> Use a dedicated number where you can, and know that bans, while rare, are
> possible.

## Building

Sennit is a Flutter app in a Dart workspace of focused packages.

```bash
flutter pub get
flutter test                      # ~1000 unit, widget and golden tests
flutter run -d <device>           # Android, iOS, macOS, Linux, Windows
```

Release builds: `flutter build apk --release`, `flutter build macos
--release`, etc. For the two-Mac development loop (build on one, test on
another) see [`tooling/scripts/`](tooling/scripts/).

## Architecture

```
apps/weft/            The Flutter app: features, platform integration
packages/
  weft_domain/        Entities and rules, pure Dart, zero Flutter
  weft_matrix/        Matrix session, sync, E2EE, timelines, push
  weft_merge/         The identity graph: who is the same person where
  weft_search/        FTS5 + vector search + on-device embeddings
  weft_transcribe/    Speech-to-text adapters (local Whisper + endpoints)
  weft_crispasr/      On-device Cohere Transcribe, built from CrispASR
  weft_store/         SQLite persistence, settings, secrets
  weft_keep_alive/    Keeps Android running while a reply goes out
  weft_ai/            The LlmClient port, budgets, limits, AI prompts
  weft_bridges/       Bridge provisioning (mautrix bridgev2 API)
  weft_notify/        Notification decisions, rendering, policies
  weft_mcp/           The embedded MCP server
  ...
```

The pure-Dart packages carry the bulk of the test suite — merge scoring,
timeline interleaving, notification policy — and run without a device.
Golden tests pin every screen in light, dark and accessibility variants.

## Sennit Pro

All of Sennit is in this repository, and a build from source has every feature
switched on. The builds published on Google Play, the App Store and the
release page are free for messaging — every network, merged chats, calls, SMS,
keyword search, backups — and sell the parts that take the most work to build
and keep working as **Sennit Pro**, a single payment with no subscription that
is yours for good:

- AI auto-replies, reply suggestions, quick messages and the to-do assistant
- semantic search and voice-note transcription
- the MCP server
- the Home Assistant, paperless-ngx and shared-calendar integrations

Pro is the app's features, not an AI model: the AI features run on a model you
bring — any OpenAI-compatible server you host, or one downloaded to the
device. For people who would rather not run a model themselves there is
**Sennit AI**, a separate, optional subscription: an open model, processed on
servers in the EU behind our own gateway, with Pro's features included while
it is active. Your prompts and the AI's replies are not stored. See
[PRIVACY.md](PRIVACY.md#sennit-ai).

Buying Pro is what pays for the project. If you would rather build it
yourself, that is what the licence is for.

## How Sennit is built

I use AI coding tools heavily: a lot of Sennit's code is written by agents.
But it isn't "prompt and ship". I decide the architecture and what gets
built, agents review each other's changes, CI has to be green, and I test
releases on real devices before they go out. What ships is my decision,
and so are the bugs: if something breaks,
[open an issue](https://github.com/bostrot/sennit/issues) and it's on me to
fix it.

## Contributing

Issues and pull requests are welcome — see
[CONTRIBUTING.md](CONTRIBUTING.md). Security reports: see
[SECURITY.md](SECURITY.md).

## Chat

Questions or ideas? Join the Matrix room for all bostrot projects:
[#bostrot:matrix.aachen.dev](https://matrix.to/#/#bostrot:matrix.aachen.dev).
Please report bugs as issues.

## License

[AGPL-3.0](LICENSE). You can self-host, modify and redistribute Sennit
freely; if you offer a modified Sennit to others over a network, share your
changes the same way.

The licence covers the code, not the name: a fork you publish needs its own
name and icon. See [TRADEMARKS.md](TRADEMARKS.md).
