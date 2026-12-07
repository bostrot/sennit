#!/usr/bin/env bash
# Starts Synapse behind MAS from scratch and creates the test account, for
# `apps/weft/integration_test/oauth_mas_test.dart`:
#
#   ./tooling/docker/mas/setup.sh
#   cd apps/weft && flutter test integration_test/oauth_mas_test.dart \
#       -d macos --dart-define=WEFT_MAS_HOMESERVER=localhost:8018
#
# Every run throws the last stack away. `./tooling/docker/mas/setup.sh down`
# only stops it.
set -euo pipefail

cd "$(dirname "$0")"
PASSWORD="${WEFT_TEST_PASSWORD:-weft-test-password}"
MAS_IMAGE=ghcr.io/element-hq/matrix-authentication-service:latest
SYNAPSE_IMAGE=matrixdotorg/synapse:latest

docker compose down --volumes --remove-orphans >/dev/null 2>&1 || true
# Synapse writes its tree as a user that is nobody on the host.
docker run --rm -v "$PWD:/w" alpine rm -rf /w/data
[ "${1:-}" = down ] && exit 0
mkdir -p data/mas data/synapse

secret="$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')"

# MAS writes fresh signing keys and an encryption secret; the rest is pointed
# at this stack. Tokens live 90 seconds so the test sees one renewed, a little
# over the minute's margin the SDK renews with.
docker run --rm "$MAS_IMAGE" config generate 2>/dev/null | python3 -c '
import sys
secret = sys.argv[1]
s = sys.stdin.read()
s = s.replace("public_base: http://[::]:8080/", "public_base: http://localhost:8088/")
s = s.replace("issuer: http://[::]:8080/", "issuer: http://localhost:8088/")
s = s.replace("uri: postgresql://", "uri: postgresql://mas:mas@postgres/mas")
head, matrix = s.split("\nmatrix:\n")
matrix = "\n".join(
    "  homeserver: localhost" if l.startswith("  homeserver:")
    else f"  secret: {secret}" if l.startswith("  secret:")
    else "  endpoint: http://synapse:8008/" if l.startswith("  endpoint:")
    else l
    for l in matrix.splitlines()
)
print(head + "\nmatrix:\n" + matrix)
print("account:\n  password_registration_enabled: true\n  password_registration_email_required: false")
print("experimental:\n  access_token_ttl: 90")
' "$secret" > data/mas/config.yaml

docker run --rm -v "$PWD/data/synapse:/data" \
  -e SYNAPSE_SERVER_NAME=localhost -e SYNAPSE_REPORT_STATS=no \
  "$SYNAPSE_IMAGE" generate >/dev/null
docker run --rm -v "$PWD/data/synapse:/data" alpine sh -c "cat >> /data/homeserver.yaml <<YAML

public_baseurl: http://localhost:8018/
matrix_authentication_service:
  enabled: true
  endpoint: http://mas:8080/
  secret: \"$secret\"
YAML"

docker compose up -d --wait synapse postgres
docker compose up -d mas
for _ in $(seq 60); do
  curl -fsS http://localhost:8088/.well-known/openid-configuration >/dev/null 2>&1 && break
  sleep 1
done

docker compose exec -T mas mas-cli manage register-user --config /data/config.yaml \
  --yes --password "$PASSWORD" --email tester@localhost tester >/dev/null
echo "Synapse on http://localhost:8018 behind MAS on http://localhost:8088."
echo "Sign in as tester / $PASSWORD."
