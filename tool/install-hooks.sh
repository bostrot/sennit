#!/usr/bin/env bash
# Points git at tooling/githooks: commit-msg (no AI attribution) and pre-push
# (tool/ci_local.sh before every push). The setting lives in the shared git
# config, so every worktree of this clone gets it; orca.yaml runs this for
# each new Orca worktree.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
git -C "$root" config core.hooksPath tooling/githooks
chmod +x "$root"/tooling/githooks/*
echo "Git hooks installed: $(ls "$root/tooling/githooks" | tr '\n' ' ')"
