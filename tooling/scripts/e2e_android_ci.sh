#!/usr/bin/env bash
# The Android rows of .github/workflows/e2e.yaml, inside the emulator action.
#
# A file rather than the action's `script:` block because
# reactivecircus/android-emulator-runner runs that block one line at a time,
# each in its own `sh -c`: a multi-line `if` is a syntax error there, and a
# variable set on one line is gone on the next.
#
# E2E_TARGET: one test file, relative to apps/weft, or empty for the subset.
set -uo pipefail

args=(--device emulator-5554 --keep)
if [ -n "${E2E_TARGET:-}" ]; then
  args+=(--target "$E2E_TARGET")
else
  args+=(--subset android)
fi

# e2e.sh does the rest: generates the Synapse config on a fresh clone, opens
# registration, raises rc_login and rc_registration, waits on the container's
# healthcheck, seeds @alice and @bob, clears Weft's data and previously
# answered permissions, pushes a photo into MediaStore, resolves the
# emulator's 10.0.2.2 address, and runs `patrol test`. `--keep` leaves the
# homeserver up for the workflow's log step.
./tooling/scripts/e2e.sh "${args[@]}"
status=$?

# Collected here because adb only exists while the action holds the emulator.
# The screenshot is the device's screen as the run ended — Patrol takes none
# of its own, so this is the closest honest thing to "Patrol's screenshots".
adb logcat -d > e2e-logcat.txt 2>&1 || true
adb exec-out screencap -p > e2e-screen.png 2>/dev/null || true
exit $status
