---
type: decision
title: 'ADR-007: weekly instead of nightly promotion to the stores'
created: 2026-12-17
status: accepted
tags:
  - release
  - play
  - app-store
  - ci
related:
  - '[[ADR-005-daily-store-promotion]]'
---

# ADR-007: weekly instead of nightly promotion to the stores

**Status:** accepted · **Date:** 2026-12-17 · **Amends:**
[[ADR-005-daily-store-promotion]]

## Context

ADR-005 sends whatever testers got to the public every night at 03:00
Berlin time: Play open testing, Play production (staged at 20 %, completed
the next night) and App Review. That schedule has costs:

- **Every night is a store review.** Play and Apple each review one set of
  changes at a time. A new submission every night keeps both queues full. A
  review that takes longer than a day holds the next night back (Play:
  `previous release still in review`; App Store: "waits for the next
  night"), so builds are skipped anyway, and what goes public depends on
  how fast a review happens to be.
- **Twenty-four hours at 20 % is not enough to catch much.** Vitals and
  reviews need more than one night of a staged rollout to say anything.
- **People get an update every day.** An app store update a day is noise
  for users, and the "What's new" texts become fragments of one week.

WSL Manager, the owner's other store app, ships once a week: it is released
on Friday at 23:00 Berlin time, and `publish-store.yml` in its repository
submits that release to the Microsoft Store, with a daily catch-up run for a
submission that was held back.

## Decision

**The public promotion runs once a week, on Saturday at 03:00 Berlin time.**
The nightly uploads to Play's internal track and TestFlight stay as they
are: testers still get every build the night it is made, and the version
bumps that produce those builds are not touched.

Saturday 03:00 is the morning after Friday's nightly build, a few hours
after WSL Manager's weekly release, so both apps go public over the same
weekend. The 03:00 slot is kept from ADR-005.

What changes in `tooling/store/promote.py` and `promote_to_stores.yml`:

| | Nightly (ADR-005) | Weekly |
|---|---|---|
| Schedule | `0 1 * * *` and `0 2 * * *` (UTC) | `0 1 * * 6` and `0 2 * * 6`: the same two-slot trick for Berlin's summer time, only on Saturdays |
| Slot check | the slot's hour is 03:00 Berlin on the day the run started (UTC) | the same, and the slot's day is a Saturday. The slot's date is the cron line's weekday on or before the day the run started, so a run GitHub starts after midnight keeps its slot |
| Window (`max_age_hours`, default) | 26 h | 192 h: the week since the last run, plus a day for late starts. Rule 1 (newer than the store) still stops a build going twice |
| Staged rollout completed after | 24 h since its build landed | 144 h (six days) since its build landed |
| Held back by a review in progress | next night | next Saturday, or a manual run once the review is through |

Each week's build reaches 20 % of production on Saturday and everyone the
Saturday after, when the next build replaces it at 20 %. Six days, not seven:
Play does not say when a rollout started, so the age is counted from when
its build landed on the internal track, which is before the run that staged
it. GitHub starts this repository's scheduled night runs about ten hours
late, often more. Two weekly runs are therefore at least seven days less
GitHub's lateness apart, about six and a half days. With a six-day threshold
every rollout a Saturday run started is completed by the next one. A rollout
started by hand in mid-week stays staged until its build is six days old,
or is replaced by the next Saturday's build.

`workflow_dispatch` is unchanged: a manual run is a dry run unless asked
otherwise, and with `dry_run` off it promotes at once. That is how to catch
up after a review cleared mid-week, or to ship a fix before Saturday
(`max_age_hours=0` for an older build).

### Not chosen

- **Keep nightly, just skip while a review is open.** That is what ADR-005
  already does, and it is what makes the public build depend on review
  timing.
- **A different weekday.** Saturday follows WSL Manager's Friday release
  and the week's last nightly. Reviews that start on Saturday usually
  finish over the weekend or on Monday, ahead of the next week's builds.
- **An earlier UTC slot because GitHub runs it late.** The run is gated on
  its slot, not on the clock, so a late start promotes the right build. It
  only means the stores see the submission around midday on Saturday
  instead of at 03:00, which does not matter for a weekly release.

## Consequences

- What testers get on Friday night goes public on Saturday. A build that
  must not go out needs `STORE_PROMOTION_ENABLED` off (or the build fixed)
  before Saturday 03:00.
- A staged production build gets a week at 20 % instead of one night.
  That gives vitals and reviews a week to show a problem before it reaches
  everyone, if someone halts it in the Console.
- A review that does not finish within the week still holds the next
  Saturday back. Builds in between are skipped, as before.
- The tests in `tooling/store/test_promote.py` pin the Saturday slot
  (exactly one passes on every Saturday of 2026 and none on other days,
  including the weekends the clocks change), check that the workflow's cron
  lines and window default match the script, and pin the 192 h window and
  the six-day completion.
