---
type: architecture
title: Modularization
created: 2026-12-21
tags:
  - architecture
  - packages
  - testing
  - plan
related:
  - '[[L10n-Pipeline]]'
  - '[[Notifications]]'
  - '[[Calendar]]'
---

# Modularization

A review of how the app is put together today, and a plan to split it into
feature modules that each stand alone: built, tested and reviewed on their
own, and joined to the rest through a small, typed interface.

This is a plan. Nothing here has been refactored yet. Numbers were measured on
`main` at 1.0.43 (2026-12-21).

## Summary

- The **packages are in good shape**. 21 `packages/weft_*` hold about 53k lines
  of mostly pure Dart with their own tests, and their dependency graph has no
  cycles. `weft_domain` is a real foundation.
- The **app is one large module**. `apps/weft/lib` is 149k lines in 420 files.
  Of its 57 folders (`features/*`, `services/*`, `app`, `data`), **49 form one
  import cycle**: from almost any feature you can reach almost any other.
- A feature lives in **up to four places**: its screen in `features/<x>`, its
  logic in `services/<x>`, its Riverpod providers in `app/<x>_providers.dart`
  and its settings page in `features/settings/<x>_screen.dart`. Its settings
  keys live in a fifth place, the shared `WeftSettings` class in `weft_store`,
  and its words in the shared ARB file.
- Joining a feature means **editing the shell by hand**: `main.dart` starts
  services and feeds them the chat list one by one, the settings screen
  imports every settings page, the inbox shells import the screens they open,
  the notification action handler has a `switch` over every action.
- **Proposal:** feature packages (`packages/feature_<x>`) that export one
  `SennitFeature` object. The app collects them in a registry and asks them
  for routes, settings entries, inbox shortcuts, notification actions,
  background jobs, AI tools and chat-list observers. Features talk through
  ports (interfaces in a small core package) and app events, never by
  importing each other. A dependency check in CI keeps it that way, and a
  `weft_testkit` package gives every feature fakes for the chat repository,
  storage, AI and time, plus contract tests that keep fakes honest.
- **First three steps**, all mergeable on their own and in parallel:
  1. a dependency check with a baseline that may only shrink;
  2. the `SennitFeature` contract and an in-app registry, with settings
     entries and chat-list observers as the first extension points;
  3. an AI core package (`weft_ai`) behind an `LlmClient` port, because the
     AI layer is what most small features depend on.

## 1. Where we are

### 1.1 Packages

The workspace is a pub workspace (`pubspec.yaml` at the root) with one app,
21 Dart packages and one Go bridge (`bridges/simplex`, separate toolchain).
Internal package dependencies, read from each `pubspec.yaml`:

```mermaid
graph BT
  domain[weft_domain]
  attachments[weft_attachments] --> domain
  autoreply[weft_autoreply] --> domain
  bridges[weft_bridges] --> domain
  call[weft_call] --> domain
  merge[weft_merge] --> domain
  mcp[weft_mcp] --> domain
  remote[weft_remote] --> domain
  search[weft_search] --> domain
  transcribe[weft_transcribe] --> domain
  design[weft_design] --> domain
  richtext[weft_richtext] --> domain
  notify[weft_notify] --> domain
  notify --> richtext
  snapshot[weft_snapshot] --> domain
  snapshot --> notify
  share[weft_share] --> domain
  share --> attachments
  sms[weft_sms] --> domain
  sms --> attachments
  sms --> merge
  store[weft_store] --> domain
  store --> backup[weft_backup]
  store --> richtext
  store --> search
  matrix[weft_matrix] --> domain
  matrix --> attachments
  matrix --> call
  matrix --> merge
  matrix --> notify
  matrix --> richtext
  sync[weft_sync]
  crispasr[weft_crispasr]
  app[apps/weft] --> matrix
  app --> store
  app --> design
  app -. all 21 .-> domain
```

| Package | Lines (lib) | Test files | Flutter? | Role |
|---|---:|---:|---|---|
| weft_matrix | 11,020 | 32 | yes | Matrix session, timeline, sync (adapter) |
| weft_design | 7,129 | 19 | yes | Widgets, tokens, `WeftDesignStrings` |
| weft_domain | 3,633 | 14 | no | Chat, message, network types |
| weft_notify | 3,471 | 8 | no | Notification decision rules |
| weft_store | 3,353 | 8 | yes | Database, secure storage, settings keys |
| weft_richtext | 3,186 | 9 | no | Formatted bodies |
| weft_backup | 2,805 | 3 | no | Backup format and crypto |
| weft_bridges | 2,679 | 6 | no | Bridge login flows, bot protocol |
| weft_call | 2,539 | 7 | no | Call state machine |
| weft_attachments | 2,184 | 6 | no | Attachment planning |
| weft_keep_alive | 80 | 0 | yes | Android service behind a notification's buttons |
| others (11) | 11,048 | 38 | no | merge, mcp, search, share, sms, snapshot, remote, sync, transcribe, autoreply, crispasr |

What already works well and should be kept:

- Pure-Dart packages run in CI's fast `unit` job without Flutter.
- `weft_design` takes its words through `WeftDesignStrings` instead of
  depending on the app's ARB files (see [[L10n-Pipeline]], "Packages and their
  words"). That is exactly the pattern a feature package needs.
- `weft_mcp` already has a tool registry (`WeftTool`) and a
  `WeftMcpDataSource` port that the app implements.
- `ChatRepository` is an interface with three implementations (Matrix, demo,
  remote for Sennit Web), and `BackgroundWorkHost` is an interface with a
  per-platform implementation. Ports exist; they are just not used
  consistently.

### 1.2 The app

| Folder | Files | Lines | What it holds |
|---|---:|---:|---|
| `lib/features/` | 177 | 75,849 | Screens and widgets, 25 sub-folders |
| `lib/services/` | 160 | 45,406 | Logic, platform code, background work, 33 sub-folders |
| `lib/app/` | 58 | 15,937 | Riverpod providers, shortcuts, intents, menus, glue |
| `lib/data/` | 25 | 10,608 | `ChatRepository` and its implementations |
| `lib/main.dart` | 1 | 1,219 | Entry points, app widget, startup wiring |

**State and DI.** Riverpod 3 with hand-written providers (281 top-level
providers; `riverpod_annotation` is a dependency but no code uses
`@riverpod`). There is no separate DI container: providers *are* the DI, and
tests swap implementations with `overrideWithValue` (174 `overrides:` lists
in tests; `chatRepositoryProvider` and `storesProvider` are overridden 86 and
78 times). The data source is chosen at compile time (`kDemoMode`,
`kRemoteClient`) inside `chatRepositoryProvider`.

**Routing.** Imperative `Navigator.push` with screens constructed directly
(57 `Navigator.push` sites, 91 `MaterialPageRoute`s). `go_router` is a
dependency but is not imported anywhere. Deep links, notification taps and intents are resolved by
hand in `main.dart`, `app/intents.dart` and `features/chat/room_link.dart`.

**Composition roots.** There are two. The UI one is `main.dart` plus the
providers in `app/`. The headless one (push wake-up, sync daemon, calendar
mirror) in `services/notifications/background_push.dart` builds its own
object graph by hand with module-level mutable variables (`_bootedSession`,
`_bootedActions`, …) and no Riverpod. Every service that also runs headless
is wired twice.

### 1.3 Feature areas

Lines include the screen, logic and provider files of each area (settings
pages are counted under Settings).

| Feature | Lines | Where it lives today |
|---|---:|---|
| Chat (timeline, composer, bubbles) | 26,111 | `features/chat` (54 files) |
| Settings | 18,641 | `features/settings` (49 files, one page per feature) |
| AI core and AI features | 13,372 | `services/ai` (30), 9 files in `app/` |
| Notifications | 7,959 | `services/notifications` (20), `features/notifications`, `app/` |
| Calendar / agenda | 6,816 | `features/calendar`, `services/agenda`, 3 files in `app/` |
| Calls | 5,600 | `features/call`, `services/call`, `app/call_providers.dart`, `weft_call` |
| Bridges / networks | 5,302 | `features/bridges`, `weft_bridges`, `app/bridge_command_prefix.dart` |
| Inbox shell | 4,429 | `features/inbox` |
| To-dos | 3,832 | `features/todo`, `services/todo`, 2 files in `app/` |
| Pro / licensing | 2,580 | `services/billing`, `app/billing_providers.dart`, `features/settings/pro_screen.dart` |
| Companion | 2,457 | `features/companion`, `services/companion`, `app/companion_providers.dart` |
| Greetings (occasions) | 1,417 | `services/occasions`, `app/occasion_providers.dart`, settings page |
| Stories (status) | 1,066 | `features/status`, `services/status` |
| Reply reminders | 976 | `services/notifications/reply_reminders.dart`, `app/`, settings page |
| Analytics | 234 | `services/analytics`, `app/usage_stats_providers.dart` |

### 1.4 Where features are tangled

Measured with a script that reads every `import` in `apps/weft/lib` and
groups files by folder (`features/<x>`, `services/<x>`, `app`, `data`).

**One big cycle.** 49 of 57 folders are in a single strongly connected
component. Only leaf services (`billing`, `models`, `analytics`, `update`,
`sms`, `review`, `search`, `siri`) are outside it. Typical cycles:
`chat ↔ contact`, `chat ↔ inbox`, `chat ↔ settings`, `settings ↔ contact`,
`app ↔ features` and `app ↔ services`.

**Imports between layers** (count of import lines):

| From → to | Imports | Should be |
|---|---:|---|
| features → app | 502 | fine (providers), but `app` is a grab bag |
| features → services | 193 | fine |
| app → services | 154 | fine |
| features → features | 138 (63 folder pairs) | via ports / registry only |
| services → app | 67 | none: logic should not know the app layer |
| app → features | 18 | none: `menus.dart`, `shortcuts.dart`, `stores.dart`, `todo_providers.dart` import screens |
| services → features | 1 | none: `account_deletion.dart` imports `bridges_screen.dart` |

**Fan-in and fan-out per folder** (import lines, distinct folders in brackets):

| Folder | Out | In | Note |
|---|---:|---:|---|
| `app` | 191 (38) | 601 (42) | Everything depends on it and it depends on everything |
| `features/settings` | 285 (35) | 44 (11) | Imports almost every feature to show its page |
| `features/chat` | 209 (27) | 29 (10) | |
| `services/ai` | 9 (3) | 134 (10) | Healthy shape: many users, few dependencies |
| `features/inbox` | 77 (16) | 8 (4) | Opens to-dos, calendar, companion, merge, search directly |
| `features/contact` | 77 (15) | 9 (3) | |
| `services/notifications` | 48 (12) | 37 (11) | |
| `data` | 9 (5) | 50 (16) | |
| `services/billing` | 0 (0) | 25 (8) | Entitlement checks spread through the UI |

**God files.** The largest files are also the ones every change touches:

| File | Lines | Imports |
|---|---:|---:|
| `features/chat/chat_view.dart` | 9,322 | 142 (48 app/services files, 15 other features) |
| `data/matrix_chat_repository.dart` | 5,333 | implements all 57 members of `ChatRepository` |
| `services/ai/person_memory.dart` | 2,389 | |
| `features/chat/attachment_bubble.dart` | 2,142 | |
| `features/bridges/bridge_login_flow.dart` | 2,133 | |
| `features/share/share_target_sheet.dart` | 1,741 | |
| `services/notifications/notification_service.dart` | 1,710 | |
| `features/inbox/inbox_shell.dart` | 1,559 | |
| `data/demo_repository.dart` | 1,538 | |
| `app/shortcuts.dart` | 1,373 | |
| `main.dart` | 1,219 | 69 imports |
| `app/providers.dart` | 1,001 | |

**Shared catalogues every feature edits.**

- `WeftSettings` in `weft_store` holds 149 setting keys for every feature, so
  a to-do change edits the storage package.
- `apps/weft/lib/l10n/app_en.arb` is 16,838 lines, times eight locales. Two
  features adding strings at the same time conflict here more than anywhere
  else.
- `main.dart`'s `_startInboxSurfaces` feeds the chat list to six services by
  hand (share shortcuts, snapshot, watch replies, read-elsewhere, reply
  reminders, greetings); a seventh feature means editing it.
- `services/sync/store_sync_local.dart` imports `todo_store.dart` to know
  which keys to sync.

**Mutable globals.** Few, which is good: about ten module-level variables,
mostly in the headless boot (`background_push.dart`) plus
`reviewSessionHadError` and two `static` singletons
(`OnDeviceLlm.instance`, `NotificationSoundPlayer.instance`).

### 1.5 Tests and build

| What | Number |
|---|---|
| App test files | 346 `*_test.dart`, 105k lines, all in one flat `apps/weft/test/` |
| Package test files | 150 across 21 packages |
| Test fakes | `test/support/`: `RecordingChatRepository`, `SeededChatRepository` (both wrap `DemoChatRepository`), session, calendar, model-installer, backup and SMS fakes; app-only, not reusable from packages |
| `flutter analyze` (whole workspace, warm) | 28 s on an M-series Mac |
| `flutter pub get` (warm) | 7 s |
| App tests with coverage (`flutter test --coverage`, Mac, all files) | 12 min wall clock, 4,470 tests; the only failures were 139 golden comparisons, because goldens are rendered in CI's Linux container |
| App line coverage (generated l10n excluded) | 77.4 % (41,399 of 53,504 lines) |

Coverage by area is high where features are self-contained and low in
platform glue: `features/merge` 96 %, `features/calendar` 95 %,
`services/todo` 92 %, `services/ai` 90 %, `features/chat` 84 %,
`features/settings` 79 %, `app` 71 %, `data` 68 %, `services/attachments`
57 %, `features/status` 55 %, `services/audio` 49 %, `services/diagnostics`
38 %.

The app's tests are good at what they do, but almost every widget test pulls
in the whole app through `chatRepositoryProvider` and `storesProvider`. A
feature cannot be tested without the app because the feature is not anywhere
else.

## 2. Target architecture

### 2.1 Layers

```mermaid
graph BT
  core["Foundation<br/>weft_domain · weft_core (ports, events) · weft_design"]
  infra["Adapters<br/>weft_matrix · weft_store · weft_ai · platform code"]
  testkit["weft_testkit<br/>fakes + contract suites"]
  feat["Feature packages<br/>feature_todo · feature_companion · feature_greetings · …"]
  app["apps/weft<br/>shell + composition root"]
  infra --> core
  feat --> core
  testkit --> core
  app --> feat
  app --> infra
  feat -. dev only .-> testkit
```

| Layer | May depend on | Must not depend on |
|---|---|---|
| Foundation (`weft_domain`, `weft_core`, `weft_design`) | each other, downwards only | anything else in the repo |
| Algorithm packages (`weft_merge`, `weft_notify`, `weft_search`, …) | foundation | adapters, features, app |
| Adapters (`weft_matrix`, `weft_store`, `weft_ai`) | foundation, algorithm packages | features, app |
| Feature packages (`feature_<x>`) | foundation, algorithm packages; `weft_testkit` as dev dependency | other features, adapters, app |
| App (`apps/weft`) | everything | (it is the root) |

Two rules carry most of the weight:

1. **A feature never imports another feature.** It talks to the rest through
   ports and events defined in `weft_core`.
2. **A feature never imports an adapter.** It gets a `ChatReader`, not a
   `WeftMatrixSession`; an `LlmClient`, not the HTTP client; a
   `FeatureSettings`, not `SettingsStore`. The app binds the real ones.

### 2.2 The feature contract

`weft_core` (new, small, Flutter-aware because routes and widgets are
Flutter types) defines what a feature can contribute. Every feature package
exports one object:

```dart
abstract class SennitFeature {
  /// Stable id, also the prefix of the feature's settings keys and routes.
  String get id; // 'todo'

  /// Providers the feature needs the app to bind (ports), and the ones it
  /// exposes. Lets the registry fail early on a missing binding.
  List<ProviderOrFamily> get requires => const [];

  // Contributions. Every list defaults to empty.
  List<FeatureRoute> routes(FeatureContext c) => const [];
  List<SettingsEntry> settingsEntries(FeatureContext c) => const [];
  List<InboxAction> inboxActions(FeatureContext c) => const [];
  List<ChatAction> chatActions(FeatureContext c) => const [];
  List<NotificationActionHandler> notificationActions(FeatureContext c) => const [];
  List<BackgroundJob> backgroundJobs(FeatureContext c) => const [];
  List<AiTool> aiTools(FeatureContext c) => const [];
  List<String> syncedSettingsPrefixes() => const [];
  LocalizationsDelegate<Object>? get localizationsDelegate => null;

  /// Lifecycle, called by the shell instead of hand-written code in main.dart.
  Future<void> onSignedIn(FeatureContext c) async {}
  Future<void> onSignedOut(FeatureContext c) async {}
  void onChats(FeatureContext c, List<Chat> chats) {}
}
```

The contribution types are small value classes:

| Type | Fields | Replaces today |
|---|---|---|
| `FeatureRoute` | name (`todo/list`), builder, optional deep-link pattern | `Navigator.push(MaterialPageRoute(builder: (_) => TodoScreen()))` from other features |
| `SettingsEntry` | section, icon, title, search keywords, page builder, `visible(ref)` | hard-coded tiles and 58 imports in `settings_screen.dart` |
| `InboxAction` | slot (app bar, overflow, rail, mac sidebar), icon, label, badge provider, route | direct imports in `inbox_shell.dart` and `mac_shell.dart` |
| `ChatAction` | slot (message menu, composer, app bar, bubble decoration), predicate, handler | feature code inside `chat_view.dart` (agenda chip, AI reply, translation, stickers) |
| `NotificationActionHandler` | action-id prefix, handler, headless-safe flag | the `switch` in `notification_actions.dart` |
| `BackgroundJob` | id, schedule, `run(HeadlessContext)` | per-feature code paths in `background_push.dart` and `--calendar-mirror` |
| `AiTool` | name, JSON schema, handler, required entitlement | tools spread across `weft_mcp` and AI services |

The app holds a `FeatureRegistry`:

```dart
final features = <SennitFeature>[
  TodoFeature(),
  CompanionFeature(),
  GreetingsFeature(),
  // …
];
final featureRegistryProvider = Provider((ref) => FeatureRegistry(features));
```

Settings, inbox shells, the chat view, the notification handler and the
background entry points iterate the registry. Adding a feature is then one
line in that list plus the package dependency; removing one (for a build
flavour, an experiment, or a test) is deleting the line.

This is deliberately a plain list, not code generation or reflection: it is
easy to read, works in the headless isolate and on the web, and a test can
build a registry with exactly one feature in it.

### 2.3 How features talk

| Need | Mechanism | Example |
|---|---|---|
| Read chats or messages | Narrow port in `weft_core`: `ChatReader`, `MessageSender`, `ChatActions` | To-dos read a conversation to find tasks; they never see `MatrixChatRepository` |
| Ask an AI model | `LlmClient` port (in `weft_ai`'s interface library) with budget and limits behind it | To-dos, companion, greetings, reply drafts |
| Store settings and state | `FeatureSettings`: a key-value view scoped to `<featureId>.` | `todo.item.<id>` instead of a key in `WeftSettings` |
| Check Pro | `Entitlements` port (`bool has(Entitlement e)`, stream of changes) | features never import `billing_providers.dart` |
| Show a notification | `Notifier` port with channel ids owned by the feature | greetings, reply reminders, companion |
| Open another feature's screen | route name through `FeatureNavigator.open('calendar/event', args)` | inbox opening to-dos, contact opening calendar |
| React to something happening | typed app events on a broadcast stream (`AppEvents`) | `ChatsChanged`, `ChatRead`, `MessageSent`, `SignedOut`, `SettingsChanged(prefix)` |
| Provide data to another feature | the provider feature defines an interface in `weft_core` (or a tiny `<feature>_api` package), the app binds it | calendar exposing "events for a contact" to the contact page |

Events are for "something happened, whoever cares may react"; ports are for
"I need an answer". A feature must keep working when nobody listens to its
events and when an optional port is bound to a no-op.

`ChatRepository` today has 57 members. Splitting it into a handful of
capability interfaces (reading, sending, reactions, threads, polls, members,
moderation) lets each feature ask for only what it uses, and lets a fake
implement only that.

### 2.4 Localisation in feature packages

Feature packages need their own words without depending on the app's
`AppL10n`. Two options:

- **Strings object** (as `weft_design` does today): the package declares a
  `TodoStrings` class and the app fills it from `AppL10n`. No tooling change,
  but every string is written three times.
- **ARB files per package** (recommended): each feature package has
  `lib/l10n/<feature>_<code>.arb` and its own `gen-l10n` output, and exposes a
  `LocalizationsDelegate` through `SennitFeature.localizationsDelegate`. This
  also splits the 16.8k-line ARB file, which is the biggest merge hotspot.

The second needs `l10n_lint.dart`, `l10n_audit.dart`, the l10n tests and
`docs/TRANSLATING.md` to cover every `packages/*/lib/l10n/` directory, plus
the native string files staying where they are (Android, iOS, Wear). The
rule from `AGENTS.md` (all locales in the same change) stays unchanged.

### 2.5 Dependency rules in CI

A new `tooling/scripts/deps_lint.dart`, run in the `analyze` job and by
`tool/ci_local.sh`:

1. **Packages:** classifies every workspace member (foundation, algorithm,
   adapter, feature, app, tooling) in one table and fails if a `pubspec.yaml`
   dependency breaks the table in §2.1, or if a package is not classified.
   A new package must be added to the table, which makes the decision
   visible in review.
2. **Inside the app, until it is empty:** reads every import in
   `apps/weft/lib` and fails on a *new* edge `features/<a> → features/<b>`,
   `services → features`, `services → app` or `app → features`. Existing
   edges are listed in `tooling/deps_baseline.json`; the check also fails if
   an edge in the baseline no longer exists, so the baseline can only shrink
   and every PR that removes a tangle has to record it.
3. **Feature packages:** no `import 'package:weft_matrix/…'`,
   `package:weft_store/…` or `package:feature_…` other than its own.

The check is in place: [`tooling/deps_baseline.json`](../../tooling/deps_baseline.json)
started with 229 edges (141 features → features, 67 services → app,
19 app → features, 2 services → features), counted in its `counts` field.
Run `dart run tooling/scripts/deps_lint.dart --prune` after removing an
import to drop its line.

This mirrors a pattern that worked well in a Rust workspace the maintainer
runs: every crate is classified in one rule table, a check fails on an
unclassified crate or a forbidden edge, and changes to the foundation crates
re-run everything while a change in one domain crate only runs that crate and
its dependents.

### 2.6 Testing a feature alone

A new `weft_testkit` package (dev dependency only) holds:

- **Fakes** for every port: `FakeChatReader`/`FakeChatRepository` (built from
  today's `RecordingChatRepository` and `SeededChatRepository`),
  `InMemoryFeatureSettings`, `FakeLlmClient` (scripted answers, records
  prompts, can fail with each `LlmFailure`), `FakeEntitlements`,
  `FakeNotifier`, `FakeClock`, `FakeAppEvents`, `FakeBackgroundWorkHost`.
- **Contract suites**: one test suite per port, written once and run against
  every implementation, the fake included. `chatReaderContract(make)` runs
  against `FakeChatRepository`, `DemoChatRepository` and, in the e2e job,
  `MatrixChatRepository` on the local Synapse test stack. A fake that drifts
  from the real thing then fails the same test the real thing passes. The
  same Rust workspace does this (`testkit::contract::<port>::suite!(make)`
  run by both the real adapter and the fake) and it is what makes tests on
  fakes trustworthy.
- **A feature harness**: `pumpFeature(tester, feature, overrides: …)` builds
  a `MaterialApp` with a registry of just that feature, its localizations
  delegate, the design theme and the fakes bound. Golden helpers move here
  too.

Each feature package then has `test/` with unit tests on its logic, widget
tests through the harness, and one registry test ("its settings entry opens
its page", "its notification action is handled headless"). CI runs a
feature's tests when it or a package below it changes.

### 2.7 What does not need to change

- Riverpod stays. Providers become the binding mechanism between ports and
  adapters; feature packages declare providers for their ports and the app
  overrides them in the root `ProviderScope` (or binds them in the headless
  `ProviderContainer`).
- No router migration is required. Named feature routes on top of
  `Navigator` are enough; adopting `go_router` (already a dependency) is an
  option later, or the dependency can be dropped.
- Existing `weft_*` packages keep their names and APIs. The plan adds
  packages and moves app code into them.

## 3. Migration plan

Each step is sized for one agent and one PR (1–3 days), leaves `main`
releasable, and is checked by `tool/ci_local.sh` like any other change. Steps
in the same wave touch different files and can run in parallel.

### First three steps (wave 1, in parallel)

**Step 1. Dependency check and baseline** (1 day, low risk)

- Add `tooling/scripts/deps_lint.dart` with the package classification
  table and the in-app folder rules from §2.5.
- Generate `tooling/deps_baseline.json` from today's imports (the 138
  feature→feature, 67 services→app, 18 app→features and 1 services→features
  import lines).
- Run it in `.github/workflows/ci.yaml` (`analyze` job) and make sure
  `tooling/scripts/ci_local.dart --check` accepts it.
- Remove the two unused dependencies (`go_router`, `riverpod_annotation`) if
  nothing needs them.
- Done when: CI fails on a new cross-feature import and on a stale baseline
  entry; the doc links to the baseline count.

**Step 2. Feature contract and registry, inside the app** (2–3 days, low–medium risk)

- Create `packages/weft_core` with `SennitFeature`, `FeatureContext`,
  `SettingsEntry`, `InboxAction`, `FeatureRoute`, `FeatureRegistry` and
  `AppEvents` (only the types needed now; no ports yet).
- In the app, add `featureRegistryProvider` and two extension points:
  - the settings screen builds its feature tiles from
    `registry.settingsEntries` (core tiles stay hard-coded for now);
  - `main.dart`'s `_startInboxSurfaces` calls `registry.onChats` instead of
    six hand-written calls.
- Register the existing in-app code as features without moving it (`TodoFeature`,
  `GreetingsFeature`, `ReplyRemindersFeature`, `CompanionFeature` as small
  adapter classes in `apps/weft/lib/features/<x>/<x>_feature.dart`).
- Done when: those four features' settings tiles and chat-list hooks come
  from the registry, behaviour and goldens are unchanged, and a test builds
  a registry with one feature.

**Step 3. AI core package behind an `LlmClient` port** (2–3 days, medium risk)

- Create `packages/weft_ai` with `LlmClient` (the interface), `LlmRequest`,
  failures, the budget and limits logic and the prompt store, moved from
  `services/ai/llm_request.dart`, `llm_budget.dart`, `llm_limits.dart`,
  `sennit_ai.dart` and `ai_prompts.dart`. The on-device runtime stays in the
  app and implements an `OnDeviceRuntime` interface the package declares.
- Add `FakeLlmClient` (to `weft_ai`'s `testing.dart` library until
  `weft_testkit` exists) and move the AI unit tests that only need it.
- Rewrite imports in the app (these files have 50+ importers: mechanical,
  but conflict-prone, so merge it quickly).
- Done when: `services/ai` no longer contains transport, budget or prompt
  code, the package has its own tests in the `unit` job, and nothing in the
  app constructs an HTTP client for AI outside the binding provider.

These three touch disjoint files except `ci.yaml` (step 1 only) and
`main.dart` (step 2 only), so they can be worked on at the same time.

### Later steps

| # | Step | Size | Depends on | Wave | Risk |
|---|---|---|---|---|---|
| 4 | `weft_testkit`: move `test/support` fakes into a package, add `FakeClock`, `InMemoryFeatureSettings`, `pumpFeature` harness | 2 d | 2 | 2 | low |
| 5 | `FeatureSettings` scoped store; feature keys move out of `WeftSettings` one feature at a time; sync reads `syncedSettingsPrefixes` from the registry | 2 d | 2 | 2 | medium (stored keys must not change: scope maps to the existing key names) |
| 6 | Per-package ARB support in `gen-l10n` setup, `l10n_lint`, `l10n_audit`, l10n tests and `docs/TRANSLATING.md` | 2–3 d | – | 2 | medium |
| 7 | Ports in `weft_core`: `ChatReader`, `MessageSender`, `Entitlements`, `Notifier`, `FeatureNavigator`; app binds them; contract suites in `weft_testkit` | 3 d | 4 | 2 | medium |
| 8 | **Pilot: `packages/feature_todo`** (UI, logic, providers, settings page, words, tests) using only ports | 3 d | 3, 5, 6, 7 | 3 | medium; proves the pattern, write down what hurt |
| 9 | Inbox shells take destinations from `registry.inboxActions` (removes inbox → todo/calendar/companion/merge/search imports) | 2 d | 2, 7 | 3 | low |
| 10 | Notification actions and background jobs from the registry; headless boot builds a `ProviderContainer` with the same bindings as the UI | 3 d | 2, 7 | 3 | high (push and headless paths; test on devices) |
| 11a–f | One package per small feature, in parallel: `feature_companion`, `feature_greetings`, `feature_reply_reminders`, `feature_stories`, `feature_stickers`, `feature_broadcast` | 1–3 d each | 8 | 4 | low–medium each |
| 12 | `feature_calendar` (agenda detection, ICS, native calendar mirror and its background job) | 3 d | 8, 10 | 4 | medium |
| 13 | Split `ChatRepository` into capability interfaces; `MatrixChatRepository` into parts by capability | 3 d (two PRs) | 7 | 4 | medium (big file, keep behaviour) |
| 14 | `chat_view.dart` into timeline, composer, app bar and message menu files, with `ChatAction` extension points; agenda chip, AI reply, translation and stickers become contributions | 3 × 2–3 d, serial | 2, 7 | 5 | high (most edited file; do it when chat work is quiet) |
| 15 | Settings screen fully registry-driven; feature settings pages move with their features | 2 d | 11 | 5 | low |
| 16 | Larger features: `feature_calls`, `feature_bridges`, AI feature pages (`feature_ai_assist`: drafts, smart replies, person memory) | 3 d each | 13, 14 | 6 | medium–high |
| 17 | Tests by feature: app tests move next to their feature package; CI runs only affected packages on a PR (full run on `main`) | 2 d | 11 | 6 | low |
| 18 | Shrink the app's `deps_baseline.json` to zero and delete the in-app rule; the package rule remains | ongoing | all | – | – |

### Parallel work without conflicts

- **Wave 1:** steps 1, 2, 3.
- **Wave 2:** steps 4, 5, 6 in parallel (testkit, `weft_store`, l10n
  tooling: disjoint files); step 7 after 4.
- **Wave 3:** step 8 (pilot) alone first, then 9 and 10 in parallel.
- **Wave 4:** steps 11a–f in parallel, one agent each, plus 12 and 13. After
  steps 5 and 6 they no longer collide in `WeftSettings` or `app_en.arb`;
  after step 2 they no longer collide in `main.dart` or the settings screen.
  Each adds one line to the registry list, a trivial merge.
- **Wave 5–6:** chat view and repository splits are serial and should not
  overlap with other chat work.

### Rules for every migration PR

- Move, then change: a PR that moves code to a package does not change its
  behaviour, so the diff reviews as a move.
- Settings keys, notification channel ids, background task ids and
  deep-link formats never change during a move; they are stored on devices.
- Each moved feature keeps all eight locales and its goldens (rendered with
  `tool/ci_local.sh --update-goldens`).
- The baseline in `tooling/deps_baseline.json` shrinks in the same PR.

## 4. Open questions

- Strings object versus per-package ARB files (§2.4): decide before step 6.
- Whether `weft_core` may depend on Flutter. Routes and settings entries
  carry widget builders, so the contract does; ports and events could live
  in a pure-Dart `weft_ports` instead if pure-Dart features (no UI) become
  common.
- Whether the headless isolate should run the full registry or only features
  that declare headless contributions (start-up time on push wake-ups).
- Which features should be optional per build flavour once the registry
  exists (for example the web client or a minimal build).
