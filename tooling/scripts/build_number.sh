#!/usr/bin/env bash
# Prints the build number of a commit — Android's versionCode and iOS's
# CFBundleVersion, on both stores — for HEAD, or the ref given:
#
#   tooling/scripts/build_number.sh [ref]
#
# It is the commit count plus BUILD_OFFSET. The count rises with every commit
# on main, so the number needs no bump. The offset moved main past 555, a
# number a branch build had taken from main's future on both stores; since
# then only main uploads (see deploy_internal.yml), so it happens once.
# tooling/store/promote.py turns the number back into the commit and holds
# the same offset. Needs the full history: a shallow clone counts one commit.

set -euo pipefail

BUILD_OFFSET=1000

echo $(( $(git rev-list --count "${1:-HEAD}") + BUILD_OFFSET ))
