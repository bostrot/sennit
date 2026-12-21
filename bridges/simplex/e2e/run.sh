#!/usr/bin/env bash
# Runs the SimpleX bridge end to end on this machine: local SimpleX relays, a
# homeserver, the bridge (built from this folder) and a second simplex-chat
# that plays the other person. Needs Docker. Everything is thrown away
# afterwards; pass --keep to leave the stack running for a look around, or
# --up to start it without running the test (the homeserver and the bridge
# are then published on localhost; the ports are printed).
#
#   bridges/simplex/e2e/run.sh [--keep | --up]
set -euo pipefail

cd "$(dirname "$0")"
HERE=$PWD
TPL=$HERE/../../../tooling/selfhost/templates
GEN=$HERE/generated
keep=false
up_only=false
case "${1:-}" in
  --keep) keep=true ;;
  --up) keep=true up_only=true ;;
esac

# One project per checkout: runs in different worktrees on the same machine
# (tool/ci_local.sh in each) would otherwise share containers, networks and
# volumes, and each would tear down the other's stack. The bridge image is
# tagged per checkout too, so one worktree's build is not another's peer.
id=$(printf '%s' "$HERE" | cksum | cut -d' ' -f1)
export SX_E2E_PROJECT="sennit-simplex-e2e-$id"
export SX_E2E_IMAGE="sennit/mautrix-simplex:e2e-$id"
compose() { docker compose -p "$SX_E2E_PROJECT" -f "$HERE/compose.yaml" "$@"; }
cleanup() {
  status=$?
  if [[ $status -ne 0 ]]; then
    echo "--- bridge log (last 80 lines) ---" >&2
    compose logs --no-color --tail 80 mautrix-simplex >&2 || true
  fi
  if ! $keep; then
    compose --profile look down -v --remove-orphans >/dev/null 2>&1 || true
    rm -rf "$GEN"
  fi
  exit $status
}
trap cleanup EXIT

compose --profile look down -v --remove-orphans >/dev/null 2>&1 || true
rm -rf "$GEN"
mkdir -p "$GEN/appservices" "$GEN/bridge"
# The peer's env file, filled in below; newer Compose versions want it to
# exist for every command on this project, before the relays have keys.
: >"$GEN/servers.env"

# The relays make their keys on first start; their addresses carry the
# key fingerprints.
compose up -d smp xftp
fingerprint() {
  local service=$1 file=$2
  local fp out
  # Key generation can take a while on a slow runner.
  for _ in $(seq 180); do
    if out=$(compose exec -T "$service" cat "$file" 2>&1) && [[ -n "$out" ]]; then
      fp=$out
      printf '%s' "$fp"
      return
    fi
    sleep 1
  done
  {
    echo "run.sh: $service did not create its keys; last answer: $out"
    compose ps -a "$service"
    compose logs --no-color --tail 40 "$service"
  } >&2
  return 1
}
SMP="smp://$(fingerprint smp /etc/opt/simplex/fingerprint)@smp.test:5223"
XFTP="xftp://$(fingerprint xftp /etc/opt/simplex-xftp/fingerprint)@xftp.test:443"
printf 'SMP=%s\nXFTP=%s\n' "$SMP" "$XFTP" >"$GEN/servers.env"

# The bridge's config comes from the self-hosting templates, so this test
# covers them too.
secret() { od -An -tx1 -N 24 /dev/urandom | tr -d ' \n'; }
render() {
  local template=$1 out=$2 content
  shift 2
  content=$(<"$template")
  for pair in "$@"; do
    content=${content//@@${pair%%=*}@@/${pair#*=}}
  done
  if [[ "$content" =~ @@[A-Z_]+@@ ]]; then
    echo "run.sh: $template: no value for ${BASH_REMATCH[0]}" >&2
    exit 1
  fi
  printf '%s\n' "$content" >"$out"
}
DP_AS=$(secret)
vars=(
  NAME=simplex ID=simplex BOT=simplexbot PREFIX='!sx' LABEL=SimpleX PORT=29347
  SERVER_NAME=e2e.test 'SERVER_NAME_REGEX=e2e\.test'
  AS_TOKEN="$(secret)" HS_TOKEN="$(secret)" PICKLE_KEY="$(secret)"
  PROVISIONING_SECRET="$(secret)" DOUBLEPUPPET_AS_TOKEN="$DP_AS"
  ADMIN_PERMISSION=''
  SIMPLEX_SMP_SERVERS="[\"$SMP\"]" SIMPLEX_XFTP_SERVERS="[\"$XFTP\"]"
)
render "$TPL/bridgev2.yaml" "$GEN/bridge/config.yaml" "${vars[@]}"
render "$TPL/network/simplex.yaml" "$GEN/bridge/network.yaml" "${vars[@]}"
cat "$GEN/bridge/network.yaml" >>"$GEN/bridge/config.yaml"
rm "$GEN/bridge/network.yaml"
render "$TPL/registration.yaml" "$GEN/appservices/simplex.yaml" "${vars[@]}"
render "$TPL/doublepuppet.yaml" "$GEN/appservices/doublepuppet.yaml" \
  DOUBLEPUPPET_AS_TOKEN="$DP_AS" DOUBLEPUPPET_HS_TOKEN="$(secret)" \
  DOUBLEPUPPET_LOCALPART=doublepuppet_e2e 'SERVER_NAME_REGEX=e2e\.test'
# The test client does not do Matrix encryption; everything else is as on a
# self-hosted server.
sed -i.bak -e 's/^  default: true$/  default: false/' \
  -e "s/^  min_level: info$/  min_level: ${SX_E2E_LOG_LEVEL:-info}/" "$GEN/bridge/config.yaml"
rm -f "$GEN/bridge/config.yaml.bak"
chmod -R a+rX "$GEN"

compose build mautrix-simplex
compose up -d tuwunel mautrix-simplex peer
if $up_only; then
  compose --profile look up -d peer-api
  echo "peer (simplex-chat API): ws://$(compose port peer 5226)"
  echo "homeserver: http://$(compose port tuwunel 6167)  (server name e2e.test, registration token e2e-registration-token)"
  echo "bridge provisioning: http://$(compose port mautrix-simplex 29347)/_matrix/provision"
  echo "stop with: docker compose -p $SX_E2E_PROJECT -f $HERE/compose.yaml --profile look down -v"
  exit 0
fi
compose run --rm driver
