#!/usr/bin/env python3
"""Rejects AI attribution lines in commit messages and pull request bodies.

    attribution_check.py --commit-msg FILE   # the commit-msg hook
    attribution_check.py --range A..B        # every commit in a range (CI)
    attribution_check.py --body              # a pull request body on stdin

Commits here carry no AI co-author or "generated with" trailer: no
"Co-Authored-By: Claude …", no "noreply@anthropic.com", no
"Generated with Claude Code". The history was rewritten once to drop them
(December 2026), so this keeps them from coming back. Exits 1 and names each
offending line.
"""

import re
import subprocess
import sys

PATTERN = re.compile(
    r"co-authored-by:.*\b(claude|anthropic)\b"
    r"|noreply@anthropic\.com"
    r"|generated with \[?claude code",
    re.IGNORECASE,
)


def offending(text):
    return [line.strip() for line in text.splitlines() if PATTERN.search(line)]


def check_range(rev_range):
    shas = subprocess.run(
        ["git", "rev-list", rev_range],
        check=True, capture_output=True, text=True,
    ).stdout.split()
    found = []
    for sha in shas:
        message = subprocess.run(
            ["git", "log", "-1", "--format=%B", sha],
            check=True, capture_output=True, text=True,
        ).stdout
        found += [f"{sha[:8]}: {line}" for line in offending(message)]
    return found


def main(argv):
    if len(argv) == 3 and argv[1] == "--commit-msg":
        with open(argv[2], encoding="utf-8") as f:
            # Lines git strips itself (comments) never reach the commit.
            text = "\n".join(l for l in f.read().splitlines() if not l.startswith("#"))
        found, where = offending(text), "this commit message"
    elif len(argv) == 3 and argv[1] == "--range":
        found, where = check_range(argv[2]), f"commits {argv[2]}"
    elif len(argv) == 2 and argv[1] == "--body":
        found, where = offending(sys.stdin.read()), "the pull request body"
    else:
        print(__doc__, file=sys.stderr)
        return 2
    if not found:
        return 0
    print(f"AI attribution lines in {where}; remove them:", file=sys.stderr)
    for line in found:
        print(f"  {line}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
