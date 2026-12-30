---
type: decision
title: 'ADR-008: switchable designs from values, slots and few layouts'
created: 2026-12-23
status: accepted
tags:
  - design-system
  - theming
  - inbox
  - testing
related:
  - '[[Modularization]]'
  - '[[Calendar]]'
---

# ADR-008: switchable designs from values, slots and few layouts

**Status:** accepted · **Date:** 2026-12-23

## Context

Sennit gets four designs to choose from in Appearance: **Current** (the
default, shown as "Classic"), **Clean**, **Bold** and **Now**. They apply at once, keep the open
chat and the scroll position, and combine with light, dark and AMOLED, the
accent colour, density, text size, high contrast and reduced motion. Settings,
calendar and to-dos follow the chosen design too.

The screens they change are the largest in the app: the message bubble alone
is about 900 lines of behaviour (receipts, semantics, selection, polls,
invitations), and the inbox carries selection, pins, peeking and drag. A copy
per design would mean four places for every fix.

The theme already carries what every widget needs to know without asking:
`WeftPalette` for colour, `WeftSurfaceTokens` for phone or Mac,
`WeftMotionTokens` for motion. Widgets read those and never the setting.

## Options

| | Shared | What it costs |
|---|---|---|
| A. Colours and type only | everything | Cannot draw Bold's messages without a bubble, Clean's floating bars or Now's start tab |
| B. One set of screens per design | providers | Four inboxes, timelines and settings; each fix four times; they drift within a release |
| C. `if (design == …)` in the widgets | everything | A fifth design means finding every branch; no list of what a design is |
| **D. Values, component variants, slots** | everything but a few layouts | A token class to keep small, and a rule to keep the name out of widgets |

## Decision

**Option D.** A design is one `WeftDesignSpec` in one file. It is made of
three things, and a design uses the first that is enough:

1. **Values** in theme extensions: sizes, corners, weights, colours.
2. **Component variants**, chosen by a value that says how something looks
   (`WeftIncomingFrame.plain`), never by which design is on.
3. **Slots** for a different arrangement: a layout object places parts that
   exist once. Only the inbox and the start tab need this.

State and logic stay in the providers and shared parts. No design has its own
copy of a screen.

### Values

`packages/weft_design/lib/src/designs/`:

| File | Holds |
|---|---|
| `design.dart` | `WeftDesign` (the ids that are stored) and `WeftDesignSpec` |
| `design_tokens.dart` | `WeftDesignTokens`, a theme extension with one small style per component, read as `context.design` |
| `current.dart`, `clean.dart`, `bold.dart`, `now.dart` | one design each |

`WeftDesignSpec` has `tokens`, `scheme`, `palette`, `text`, `sketch` (what the
picker draws) and `ready`.
`scheme` runs before `WeftPalette` is derived, so the contrast corrections
that already protect every accent also correct a design's own colours. What
`palette` replaces afterwards is not corrected; `contrast_test.dart` covers
it. Other colour extensions follow the same rule: a design passes its hues
into the factory that corrects them and does not replace finished colours.

The styles in `WeftDesignTokens`:

| Style | Decides |
|---|---|
| `avatarShape` | circle or rounded square |
| `chatRow` | avatar size, padding, corners and weights of a row |
| `message` | bubble or plain, corners in a run, where the network is named |
| `hero` | gradient card or big type over the list, and the calendar's header |
| `card` | corners of tinted cards: events, to-dos, what was found in a chat |
| `section` | how a settings section is set off from the page |
| `nav` | words or icons, and the ink, of the floating bar with the app's places |
| `suggestion` | something found in a chat as a small chip or a large card |
| `bar` | the bar over a chat: one surface, floating pills or round buttons on the page |
| `composer` | where a message is written: a row, floating pills or one pill |
| `filters` | the quick filters over the list as chips or as underlined words |
| `replies` | quick replies as filled chips, or as outlined pills with one for a draft |
| `board` | the points and leaderboard page: places on steps, faces in rings, loud blocks or a deck of cards |

A style is added with the first design that needs it: `bar` and `composer`
(floating pills) with Clean, `suggestion` (the large card) with Bold.

Colours stay in `WeftPalette`, `WeftTodoColors` and the `ColorScheme`.

### Variants

One widget turns each style into pixels, and the content inside does not know
which: `WeftMessageFrame` for messages, `WeftHeroCard` for headers,
`WeftNavBar` for the places, `BoardPanel` for the parts of the points page, `SettingsList` and `SettingsSection` for settings,
`cardTone` for a tinted card's three colours. The AI chat uses the same
widgets, so it follows every design.

### Slots

An `InboxLayout` gets the inbox's parts (`InboxParts`: header with search and
menu, stories, filters, networks, requests, threads, companion) and returns
them in its order, with its own additions such as Clean's favourites or Bold's
unread cards. It also says whether the network rail shows and whether the
app's places are in a floating bar (`HomeTabs`). A layout that hides the rail
must place `InboxParts.networks`, the same filter as chips; the matrix test
checks that every filter, menu entry and shortcut is still reachable.

The bar's `HomeBar` is only what it starts with. The user arranges it, up to
five places with the chats among them, and the icons in the header over it
(Settings, Main screen, or by holding the bar). Each design has a synced row of
its own, `inbox.bar.<design>`, because the designs start from different places
and two devices may use different ones. `inbox.shortcuts` stays the header of
the design without a bar, and what a header under a bar shows until it is
arranged there. What is in neither bar is in the header's menu.

Tabs come from the composition root (`apps/weft/lib/`), like
`sennit_features.dart`, so the inbox does not import the start tab and no new
edge between features appears in `tooling/deps_baseline.json`.

The Mac keeps its window: sidebar, toolbar and rows are the platform's. A
design changes its colours, messages, settings and content there, not its
panes. Tablets keep two panes, with the design's list in the first.

### The name stays in three places

`WeftDesign` may be named in `designs/`, in the app's table of layouts, and in
the setting and its picker. `WeftDesignTokens` does not carry it, so a widget
has nothing to compare. `design_boundaries_test.dart` reads the sources and
fails on any other mention.

### The setting

`appearance.design` holds the id, next to the other appearance settings, and
is synced and backed up like them. An unknown id, or one of a design that is
not `ready`, reads as Current. The picker lists only ready designs and is not
shown while there is just one.

## A fifth design

1. Add the id to `WeftDesign` and a file with its `WeftDesignSpec`.
2. Name its inbox layout in the table, or reuse one.
3. Add its name and one-line description to every locale.
4. Run the tests: the matrix and contrast tests pick it up from the enum. Add
   its goldens.
5. Set `ready: true`.

No widget changes unless the design needs a look that does not exist yet. Then
the style gets a new value and its one widget a new case.

## Tests

Not four times the goldens. The existing images stay Current's.

| Test | Covers | Images |
|---|---|---|
| `contrast_test.dart` | every colour pair, each design in seven themes and accents | none |
| `design_matrix_test.dart` | inbox, chat, calendar, to-dos and settings in every design: no overflow at 2.0× text, in Arabic and at 320 points; tap targets; labels; every function reachable; switching keeps state | none |
| `design_boundaries_test.dart` | the name stays where it belongs | none |
| `goldens/design_<id>_golden_test.dart` | what the design is meant to look like | at most eight per design |

## Performance and size

- A design is chosen while the theme is built, not in widgets. Building the
  theme takes about 3 ms in a debug test, nearly all of it Material's colour
  derivation, and is the same for every design.
- A style lookup is one map read, as for `context.palette`.
- Lists stay lazy. Blur is limited to one floating bar and is replaced by a
  solid fill under high contrast.
- No fonts or images are added. The four designs are Dart code, some tens of
  kilobytes.

## Who owns what

| Part | Files |
|---|---|
| Foundation | `designs/design.dart`, `design_tokens.dart`, `current.dart`, `theme.dart`, the shared widgets named above, the setting and picker, header card, calendar, settings section, the tests |
| Clean | `clean.dart`, `inbox/layouts/clean_*`, the floating bar, composer and navigation variants, its goldens |
| Bold | `bold.dart`, `inbox/layouts/bold_*`, the plain message, big type, large suggestion and quick reply variants, its goldens |
| Now | `now.dart`, `features/now/`, `services/now/`, its goldens |

A design that needs a new field in a shared style adds it with Current's
behaviour as the default, so the other designs do not move.

## Consequences

- One look for everything that is not named in a style. That is the point: a
  difference has to be named to exist.
- `WeftDesignTokens` can grow into a list of exceptions. A field used by one
  widget for one design is a sign that it belongs in a layout.
- Now reads messages to say who is waiting. That is a feature with its own
  consent and data rules, and is recorded separately with its first change.
