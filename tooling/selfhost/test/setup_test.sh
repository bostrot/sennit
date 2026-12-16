#!/usr/bin/env bash
# Tests for setup.sh: how it reads .env and the defaults it renders. Runs
# setup.sh on throwaway copies of this folder; needs only bash, and docker
# for the last check (skipped without it).
#
#   tooling/selfhost/test/setup_test.sh
set -euo pipefail

SRC=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
failures=0

fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
pass() { echo "ok: $*"; }

# A fresh copy of the self-host folder with $1 as the settings part of .env.
fresh() {
  local dir=$WORK/$1
  mkdir -p "$dir"
  cp -R "$SRC/setup.sh" "$SRC/templates" "$SRC/.env.example" "$dir/"
  printf '%s\n' "$2" >"$dir/.env"
  echo "$dir"
}

# The value of $2 in $1/.env as setup.sh wrote it.
env_value() { awk -F= -v k="$2" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$1/.env"; }

BASE='MATRIX_HOST=matrix.example.org
TURN_EXTERNAL_IP=203.0.113.7
BRIDGES=whatsapp'

# --- nothing in .env runs as a command ------------------------------------

dir=$(fresh noexec "$BASE
ACME_EMAIL=\$(touch $WORK/ran-dollar)
TELEGRAM_API_HASH=\`touch $WORK/ran-backtick\`
ADMIN_USER=@you:matrix.example.org; touch $WORK/ran-semicolon")
if (cd "$dir" && ./setup.sh >/dev/null 2>&1); then
  if [[ -e $WORK/ran-dollar || -e $WORK/ran-backtick || -e $WORK/ran-semicolon ]]; then
    fail "a command in .env was run"
  else
    pass "commands in .env are not run"
  fi
  grep -q 'email $(touch' "$dir/generated/Caddyfile" &&
    pass "a value is taken literally" || fail "ACME_EMAIL was not taken literally"
else
  # setup.sh may refuse the odd ADMIN_USER, but must still not run anything.
  if [[ -e $WORK/ran-dollar || -e $WORK/ran-backtick || -e $WORK/ran-semicolon ]]; then
    fail "a command in .env was run"
  else
    pass "commands in .env are not run"
  fi
fi

# --- quoting, comments and references, as docker compose reads them ----------

dir=$(fresh quoting 'MATRIX_HOST="matrix.example.org"   # quoted, with a comment
TURN_EXTERNAL_IP=203.0.113.7 # bare, with a comment
BRIDGES="whatsapp, signal"
export ACME_EMAIL='"'"'ops+$HOME@example.org'"'"'
ADMIN_USER=@admin:${MATRIX_HOST}
TELEGRAM_API_ID= # empty')
if (cd "$dir" && ./setup.sh >/dev/null); then
  [[ -f "$dir/generated/bridges/whatsapp/config.yaml" && -f "$dir/generated/bridges/signal/config.yaml" ]] &&
    pass "double quotes keep a list together" || fail "BRIDGES in double quotes"
  grep -q 'matrix.example.org {' "$dir/generated/Caddyfile" &&
    pass "quotes and comments are stripped" || fail "MATRIX_HOST quoting"
  grep -q 'email ops+$HOME@example.org' "$dir/generated/Caddyfile" &&
    pass "single quotes are literal" || fail "single-quoted ACME_EMAIL"
  grep -q '"@admin:matrix.example.org": admin' "$dir/generated/bridges/whatsapp/config.yaml" &&
    pass "\${NAME} refers to an earlier setting" || fail "ADMIN_USER reference"
else
  fail "setup.sh refused the quoting .env"
fi

dir=$(fresh reserved "$BASE
GEN=/")
if (cd "$dir" && ./setup.sh >/dev/null 2>&1); then
  fail "a setting named GEN was accepted"
else
  pass "settings cannot overwrite setup.sh's own names"
fi

# --- defaults ------------------------------------------------------------------

dir=$(fresh defaults "$BASE")
(cd "$dir" && ./setup.sh >/dev/null)
[[ "$(env_value "$dir" SENNIT_URL_PREVIEW_DOMAINS)" == '[]' ]] &&
  pass "link previews are off by default" || fail "link previews default: $(env_value "$dir" SENNIT_URL_PREVIEW_DOMAINS)"
[[ "$(env_value "$dir" SENNIT_TURN_TTL)" == 14400 ]] &&
  pass "TURN credentials last four hours by default" || fail "TURN TTL default: $(env_value "$dir" SENNIT_TURN_TTL)"
[[ -z "$(env_value "$dir" DOUBLEPUPPET_AS_TOKEN | tr -d '0-9a-f')" ]] ||
  fail "generated secrets are not hex"

dir=$(fresh previews "$BASE
URL_PREVIEW_DOMAINS=Wikipedia.org, github.com")
(cd "$dir" && ./setup.sh >/dev/null)
[[ "$(env_value "$dir" SENNIT_URL_PREVIEW_DOMAINS)" == '["wikipedia.org","github.com"]' ]] &&
  pass "URL_PREVIEW_DOMAINS becomes the allowlist" || fail "allowlist: $(env_value "$dir" SENNIT_URL_PREVIEW_DOMAINS)"

dir=$(fresh previews-all "$BASE
URL_PREVIEW_DOMAINS=*")
(cd "$dir" && ./setup.sh >/dev/null)
[[ "$(env_value "$dir" SENNIT_URL_PREVIEW_DOMAINS)" == '["*"]' ]] &&
  pass "URL_PREVIEW_DOMAINS=* allows every host" || fail "wildcard: $(env_value "$dir" SENNIT_URL_PREVIEW_DOMAINS)"

for bad in 'URL_PREVIEW_DOMAINS=http://example.org' 'URL_PREVIEW_DOMAINS=localhost' 'TURN_TTL=0' 'TURN_TTL=1d'; do
  dir=$(fresh "bad-${bad%%=*}-$RANDOM" "$BASE
$bad")
  if (cd "$dir" && ./setup.sh >/dev/null 2>&1); then
    fail "accepted $bad"
  else
    pass "refuses $bad"
  fi
done

# --- compose renders the values ---------------------------------------------

if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
  dir=$(fresh compose "$BASE
URL_PREVIEW_DOMAINS=wikipedia.org
TURN_TTL=3600")
  cp "$SRC/compose.yaml" "$SRC/bridge-entrypoint.sh" "$dir/"
  (cd "$dir" && ./setup.sh >/dev/null)
  config=$(cd "$dir" && docker compose config --format json)
  value() { python3 -c 'import json,sys; print(json.load(sys.stdin)["services"]["tuwunel"]["environment"][sys.argv[1]])' "$1" <<<"$config"; }
  [[ "$(value TUWUNEL_URL_PREVIEW_DOMAIN_EXPLICIT_ALLOWLIST)" == '["wikipedia.org"]' ]] &&
    pass "compose passes the allowlist" || fail "compose allowlist: $(value TUWUNEL_URL_PREVIEW_DOMAIN_EXPLICIT_ALLOWLIST)"
  [[ "$(value TUWUNEL_TURN_TTL)" == 3600 ]] &&
    pass "compose passes the TURN TTL" || fail "compose TURN TTL: $(value TUWUNEL_TURN_TTL)"
  if grep -q URL_PREVIEW_DOMAIN_CONTAINS_ALLOWLIST "$SRC/compose.yaml"; then
    fail "compose.yaml still sets a containment allowlist"
  fi
else
  echo "skip: docker compose not available"
fi

if [[ $failures -gt 0 ]]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all passed"
