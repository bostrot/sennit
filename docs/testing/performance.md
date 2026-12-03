# Performance tests

Sennit's performance tests come in two halves: **counted** tests that run
headless in every CI run, and **timed** tests that need a real engine and run
nightly. The counted half is the gate; the timed half is the alarm.

## What runs where

| Test | What it holds to a budget | Runs |
| --- | --- | --- |
| `apps/weft/test/perf/chat_scroll_work_test.dart` | Scrolling back through a merged chat of 2,000 loaded messages (text, photos, link previews, replies, reactions, formatted bodies, two networks): builds, layouts and paints per bubble; body parses, date-detector runs and photo fetches per bubble; µs per parse and per detector run; nothing rebuilt, laid out or painted for a sync that changes no message | CI, widget job, every push |
| `apps/weft/test/perf/chat_list_scroll_work_test.dart` | Scrolling 1,000 chats: builds, layouts and paints per row; rows and widgets rebuilt for quiet and busy syncs | CI, widget job, every push |
| `apps/weft/test/agenda_detector_budget_test.dart` | µs per message for the date detector alone | CI, widget job |
| `apps/weft/test/chat_scroll_budget_test.dart` | Debug-mode ms of frame time per bubble | CI, widget job |
| `apps/weft/test/chat_switch_load_test.dart` | Pages, index writes and bubbles when opening and switching chats | CI, widget job |
| `apps/weft/integration_test/perf/scroll_budget_test.dart` | Profile-mode build and raster p90/p99 and missed frames for the same two scrolls | `.github/workflows/perf.yml`: nightly, on demand, and on a PR that changes the perf tests; never a merge gate |
| `apps/weft/integration_test/perf/perf_test.dart` | Nothing; prints frame timings and a CPU profile per scenario | By hand |
| `apps/weft/benchmark/inbox_rebuild_benchmark.dart` | Nothing; times the inbox refold after a sync | By hand |

The counted tests count instead of time because a count is the same on a
laptop and on a shared runner. Builds, layouts and paints come from the
framework's debug hooks (`test/perf/support/frame_work.dart`). The expensive
calls come from `HotPath` (`lib/app/hot_path.dart`), which wraps them in debug
builds only.

One number in them is still timed: the average cost of each `HotPath` call.
That is the number that catches the slow chat scrolling that #135
introduced and 3d2aa116 fixed, before 1.0.29 shipped. The date detector had
started compiling its patterns for every message. That was no extra *work*,
only slow work: 10ms a bubble on a Mac, and 220ms a message in the debug test.
The budget (3ms) is ten times what the call costs now and seventy times below
what it cost then.

## Running them

```sh
cd apps/weft
flutter gen-l10n
flutter test test/perf/
```

Each test prints a `PERF chat_scroll {…}` or `PERF chat_list {…}` line with
every number it checks.

The frame-timing test needs a desktop or a device, in profile mode:

```sh
cd apps/weft
flutter drive --profile -d macos \
  --driver test_driver/perf_driver.dart \
  --target integration_test/perf/scroll_budget_test.dart \
  --dart-define=WEFT_DEMO=true
```

Use `-d linux` under `xvfb-run` on Linux, as the workflow does. It prints one
`PERF {…}` line per scenario and writes `build/perf_response_data.json`. To
run it on GitHub, use **Actions → Frame budgets → Run workflow**.

## When a budget fails

1. Read the `PERF` line and the failing `reason`. It names the count that
   grew and by how much.
2. If the change made the scroll do more work per item than it needs to, fix
   the change. Typical causes are a bubble that rebuilds its neighbours, a
   provider watched too broadly, or something parsed or compiled per build
   instead of once.
3. If the growth is honest (a new chip on every bubble, say), raise the
   budget. Each test keeps its budgets in a `_budget` record at the bottom of
   the file, with the date and the values measured. Set the new budget to
   about one and a half times the new measurement, update the "Measured on"
   comment, and say in the PR why the work grew.

For the frame-timing test, the budgets are `int.fromEnvironment` constants at
the bottom of `scroll_budget_test.dart`. Raise one for a single run with
`--dart-define`, e.g. `--dart-define=PERF_BUILD_P90_MS=24`. Change the
default only after several nightly runs agree.

## Adding a hot call

Wrap anything a bubble or row does synchronously, and that costs more than a
field read, in `HotPath.measure('area.call', () => …)`. Examples: parsing,
decoding JSON, querying the database, compiling a pattern. Then add a
per-item count and a µs budget for it to the scroll test.
