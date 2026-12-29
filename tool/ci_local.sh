#!/usr/bin/env bash
# Runs here what CI runs on a pull request, with CI's Flutter. Run it before
# every push; the pre-push hook (tool/install-hooks.sh) does.
#
#   tool/ci_local.sh                    # every job a pull request runs
#   tool/ci_local.sh --job analyze      # one job, or a comma-separated list
#   tool/ci_local.sh --docker           # only the widget and golden jobs
#   tool/ci_local.sh --update-goldens   # re-render the goldens as CI does
#   tool/ci_local.sh --list             # what runs here, what stays in CI
#   tool/ci_local.sh --fail-fast        # stop at the first failing job
#
# The steps come out of .github/workflows (tooling/scripts/ci_local.dart).
# The widget and golden jobs run in CI's Linux container, through Docker, so
# Docker or OrbStack has to be running. Up to three container jobs run at
# once across all worktrees, each limited to 6 CPUs and 5 GB; set
# SENNIT_CI_LOCAL_SLOTS, SENNIT_CI_LOCAL_CPUS and SENNIT_CI_LOCAL_MEMORY to
# change that. A step still running after 90 minutes counts as hung and fails
# (SENNIT_CI_LOCAL_STEP_MINUTES).
#
# A run that is stopped (SIGTERM, SIGINT, SIGHUP) fails and removes its
# container. After `kill -9` the next run with a container job removes it.
set -euo pipefail

# Inside a git hook these point at the repository being pushed from, and
# Flutter reads its own version from its own git checkout.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

want=$(tr -d '[:space:]' < .flutter-version)
version_of() {
  "$1" --version --machine 2>/dev/null |
    sed -n 's/.*"frameworkVersion": *"\([^"]*\)".*/\1/p'
}

# CI's Flutter, where .github/actions/setup-flutter keeps it on a runner.
have=$(command -v flutter >/dev/null && version_of flutter || true)
if [ "$have" != "$want" ]; then
  sdk="$HOME/.cache/flutter-sdks/$want"
  if [ ! -x "$sdk/bin/flutter" ]; then
    echo "ci_local: CI uses Flutter $want and this machine has ${have:-none}; cloning $want into $sdk." >&2
    rm -rf "$sdk"
    git clone --depth 1 --branch "$want" https://github.com/flutter/flutter.git "$sdk"
  fi
  export PATH="$sdk/bin:$PATH"
  have=$(version_of flutter)
  if [ "$have" != "$want" ]; then
    echo "ci_local: $sdk reports Flutter ${have:-nothing}, not $want. Delete it and run again." >&2
    exit 2
  fi
  echo "ci_local: using Flutter $want from $sdk (yours is a different version)."
fi

flutter pub get >/dev/null 2>&1 || flutter pub get
# Dart takes over this process, so a signal sent to the script reaches the
# run itself. It stops, removes its container and fails; only a run that got
# through every job on a clean tree records the commit for the pre-push hook.
exec dart run tooling/scripts/ci_local.dart "$@"
