---
type: decision
title: 'ADR-006: Sennit AI, a hosted model as a subscription'
created: 2026-11-30
status: proposed
tags:
  - billing
  - ai
  - privacy
related:
  - '[[ADR-004-sennit-pro]]'
---

# ADR-006: Sennit AI, a hosted model as a subscription

**Status:** proposed — built, switched off · **Date:** 2026-11-30

## Context

Every AI feature in Sennit needs a model, and today the user brings it: an
OpenAI-compatible server they run, or a model downloaded to the device. Sennit
Pro ([[ADR-004-sennit-pro]]) unlocks the features, once and for good, and
never came with a model. Many people who would buy Pro have no server and a
phone too small for a useful local model.

Sennit AI is the model for them: an open model served by an AI inference
provider with servers in the EU, behind Sennit's own gateway, paid for monthly
because every request costs tokens.

## Decision

### Two products, said plainly

| | Sennit Pro | Sennit AI |
|---|---|---|
| What | the app's AI features and integrations | a model to run them on, run in the EU |
| Paid | once, kept for good | monthly or yearly, while subscribed |
| Model | none: your own server or the device | ours |
| Pro features | yes | yes, while the subscription is active |

The purchase screen shows them as two cards, and every text that sells Pro —
the screen, the settings row, the store descriptions, the README — says that
Pro brings no model. A subscriber does not need Pro as well: the subscription
includes Pro's features while it runs, so there is one thing to buy whichever
way someone wants to use AI. Someone who owns Pro and subscribes keeps Pro
when they cancel.

### Entitlements

`ProFeature.hostedAi` is the one gate Pro does not open
(`ProFeature.inPro`). `ProStatus` keeps the two purchases apart —
`ownership` for Pro, `aiSubscription` for Sennit AI, saved under
`billing.pro_ownership` and `billing.sennit_ai` — so neither replaces the
other. A live subscription unlocks every feature; `hostedAi` is never free,
not even in a build that charges for nothing, because such a build has no way
to take the subscription.

A subscription counts for seven days after the store last confirmed it, as in
ADR-004.

### Products

| Store | Product | Detail |
|---|---|---|
| App Store | `sennit_ai_monthly`, `sennit_ai_yearly` | auto-renewable, subscription group `sennit_ai`, introductory offer: free trial |
| Play | `sennit_ai_monthly`, `sennit_ai_yearly` | one subscription each, base plan `monthly` / `yearly`, offer `trial-7d` (free trial, new customers) |
| Stripe | product "Sennit AI", prices `sennit_ai_monthly`, `sennit_ai_yearly` (lookup keys) | the release page's apps: Checkout through the gateway (`/account/checkout`), made out to the Matrix account; trial set by the gateway |

The same ids on both stores, as for Pro. Play lists a subscription once per
base plan and offer; `pickPlayOffer` buys the free trial when Play offers it
to this user, and otherwise the base plan, and the screen shows the renewal
price rather than the trial's nothing. "Manage subscription" opens the store's
own page; neither store lets an app cancel.

### The provider

A third choice beside "Server" and "On this device" in the AI settings,
stored per device in `ai.sennit_ai` (not synced: the subscription belongs to
this device's store account). `llmEndpointOf` answers with the gateway and
the model alias `sennit-chat` when it is picked and subscribed, so every
feature that already asks it — reply chips, the AI draft button,
auto-replies, quick messages, memory, translation, the to-do assistant — uses
Sennit AI with no change of its own. Picked but not subscribed, it answers
nothing, and the features go quiet; it never falls back to the user's own
server, because what was agreed to go to one place must not go to another.

Pictures go to `visionEndpointOf`, the alias `sennit-vision`
(`describeImage`: a description, or the text in it). Only Sennit AI answers
there: a self-hosted text model cannot be assumed to see. The picture viewer
offers both on a picture's AI button; the picture is shrunk and re-encoded
first (`kImageAiPlan`), which also drops its metadata, and the answer is
labelled as written by AI.

### The gateway

bostrot/sennit-ai-gateway (private): Caddy as the only entrance, LiteLLM in
front of the inference provider's OpenAI-compatible API, a verifier service and Postgres,
on the DMZ host public-01 behind a Cloudflare tunnel. The app asks for three
names — `sennit-chat`, `sennit-vision` and `sennit-embed` — so the chat and
vision models can change without an app update (`sennit-embed` cannot, see
"Search by meaning"). Until 2026-12-08 chat and vision run on
the provider's free experiment (Qwen3.6-35B-A3B); from then on, or as soon as the
experiment token fails, the gateway answers from the paid token
(GLM-5.3-Flash; embeddings bge-m3) with no change in the app. A global
budget in the gateway keeps the paid token under its monthly cap.
Each subscriber's key has a monthly budget and rpm/tpm limits; over the
budget the gateway answers 422 `budget_exceeded`, over the rate 429.
`noteSennitAiAnswer` sees both on the way back from every request and
`SennitAiLimitNotice` says so once; the settings and the purchase screen show
"x % of this month's AI used" from `GET /account/usage`.

### Free requests

Since 2026-12-15 every account gets a few free requests a month (a gateway
setting, `FREE_REQUESTS_PER_MONTH`, 30 at launch) before any subscription,
and the 7-day trial is offered when they run out. It is strictly opt-in:
picking the Sennit AI card, or its "Try for free" button, opens a sheet that
says what is sent where; only its "Turn on" fetches the account's free key
(`POST /account/free`, the OpenID token as for activation), stores it in the
keychain (`sennit_ai_free_key`) and sets `ai.sennit_ai_free`. Until then
`llmEndpointOf` answers nothing for Sennit AI, as before. Someone on a model
on the device or their own server never sees the free requests, the trial
offer or any request to the gateway.

On free requests `llmApiKeyOf` sends the free key; the subscription's key
wins as soon as there is one. They are text only (`visionEndpointOf` stays
subscription-only, and the free key may not call `sennit-vision`,
`sennit-embed` or `sennit-quality`), and the features that run by themselves
— memory learning and the reply reminders' AI check (`kSennitAiFreeOff`) —
are off: nobody sees them run, they read the most of a chat, and they would
use up the month before the user saw a reply. Their requests carry
`X-Sennit-Purpose: background`, which the gateway refuses on a free key
(403 `background_not_included`) without counting it.

The gateway counts per account and calendar month and refuses over the
limit with 402 `free_quota_exhausted`. `noteSennitAiAnswer` reads that as
`SennitAiLimit.free`, and `SennitAiLimitNotice` offers the trial in a bar at
the bottom (a close icon, never a dialog), at most once a day
(`ai.sennit_ai_trial_offered`); its button opens the purchase screen with
the yearly plan first. The AI settings show what is left of the month
(`GET /account/usage` with the free key answers `free: {limit, used,
remaining, resets_at}`).

### Search by meaning

Search by meaning needs a vector of every message, so it is the one feature
that sends more than the user asked about just now. Until 2026-12 the app did
not use `sennit-embed` at all, and people on Sennit AI had search by words
only. Since then:

- **Asked once.** Subscribers are asked "Search by meaning, too?" with "All
  chats", "Only unencrypted chats" and "Not now", stored per device in
  `ai.source.search_consent`. Without an answer nothing is sent, and people
  who already had Sennit AI are asked too, never switched on.
- **Subscribers only.** Free keys may not call `sennit-embed`, and people on
  free requests are not asked. They are when they subscribe.
- **An own search model wins.** One on the device or on the user's server is
  kept; Sennit AI is used only when it is the main choice and there is none.
- **What is left out:** chats left out of the to-do assistant or the
  companion, networks kept from remote access, and the bridges' own rooms.
  Text messages (SMS and MMS) are never sent, whatever the answer; search by
  words still finds them.
  A room that cannot be asked whether it is encrypted counts as encrypted.
- **Limits.** 128 messages a request, a request every 10 seconds, more than
  64 messages only on Wi-Fi with battery to spare, at most 20 million
  characters a month and device (€0.20 at most), and nothing once 80 % of
  the month's allowance is used. 20,000 messages are 250,000 to 500,000
  tokens, under one cent.
- **Ranking.** The query is embedded whole, not word by word as for the
  small on-device model, and a message counts from a similarity of 0.59.
  Context from neighbouring messages put a few more right answers first, but
  hardly more among the first five, for more than twice the text sent; it was
  left out.
- **The name is the model.** Vectors of two models cannot be compared, and
  the gateway answers with the alias, so the app cannot see a swap.
  `sennit-embed` therefore stays bge-m3 with 1024 dimensions; another model
  gets another name, and the app then makes its vectors anew.

"Learn from encrypted chats" is a separate setting; neither answer changes
the other.

### Keys, receipts and the account

A subscription belongs to the Sennit (Matrix) account, not the phone. On
every subscription purchase and every launch's restore the app sends the
store's proof — Play's purchase token or StoreKit 2's signed transaction —
and an OpenID token from the user's homeserver to `POST /account/activate`.
The gateway asks the homeserver whose token it is
(`/_matrix/federation/v1/openid/userinfo`), checks the purchase with the
Play Developer API or the App Store Server API, binds the purchase to that
account (the latest account to claim a purchase takes it over) and returns
the account's one key, the same on every device. The app keeps it in the
keychain (`sennit_ai_key`). The request carries the proof, the OpenID token
and nothing else; the gateway stores an HMAC of the Matrix ID, never the ID.

The gateway's answer is also the check that the subscription is live: a 402
or 403 (lapsed, refunded, not genuine) records nothing and unlocks nothing,
which covers a StoreKit restore replaying a lapsed subscription (ADR-004).
Unreachable is not a "no": the store's answer stands until the next launch
asks again. The key is the real gate either way — the gateway blocks it on
expiry, refund or revoke (Play real-time developer notifications, App Store
Server Notifications V2, Stripe webhooks, and an hourly sweep for a renewal
notice that never came) and unblocks the same key on renewal.

The gateway also answers Stripe Checkout and the Customer Portal for the
direct builds (`/account/checkout`, `/account/portal`). The direct build's
Sennit AI card opens Checkout with the OpenID token and then asks
`/account/activate` without a store token until the subscription shows up.
`release.yml` passes `SENNIT_AI_URL` to the release page's apps
(`DIRECT_APP_DEFINES`), not to Sennit Web.

### Privacy

The promise, and what it takes to keep it: the model runs at an AI inference
provider with servers in the EU, which stores and logs no prompts or
outputs (zero retention; it keeps time and token counts for billing); the
gateway, run by Sennit in Germany,
logs no message content — LiteLLM keeps only each key's running spend, no
per-request rows — and requests are not stored after the answer and never
used for training. A data processing agreement (Art. 28 GDPR) with the
inference provider covers it (concluded 2026-12-01); `PRIVACY.md` (section "Sennit AI"), the website and the store
privacy labels say so.
The data processing agreement was concluded on 2026-12-01 for the whole
provider account, the experiment platform included, and the provider keeps
no prompts or outputs there either; so the free experiment token serves until
2026-12-08 with the paid one as fallback. `SENNIT_PAID_ONLY=true` in the
gateway sends everything to the paid token at once, should that ever be
needed. Checked on 2026-12-01 with a marker string in failing and succeeding
requests: no prompt or reply in any container log or in the database.

## Switching it on

1. The gateway runs (it does, on public-01, as
   `https://inference.bostrot.com`), has the provider's key and the store
   credentials, and `/v1/account/activate` answers.
2. The products exist in Play Console and App Store Connect, with their
   prices and trial.
3. The release pipelines build with
   `--dart-define=SENNIT_AI_URL=https://inference.bostrot.com/v1`. Without
   it there is no third provider, no second card and nothing is ever sent —
   which is every build until then.

## Consequences

- A new AI feature that goes through `llmEndpointOf` works with Sennit AI for
  free; one that builds its own request must use `llmApiKeyOf` for the key.
- `in_app_purchase_android` is a direct dependency, for the pricing phases.
- Pro's wording is part of this decision: "one-time, the app's features, no
  model". A text that lets someone believe Pro includes a hosted model is a
  bug.
