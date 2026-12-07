#!/bin/sh
# Starts one bridge from the config setup.sh rendered (mounted read-only at
# /config). The config is copied into the bridge's own volume, so the bridge
# never needs write access to the host, and the bridge drops root where its
# image can (su-exec).
set -eu

: "${BRIDGE_BIN:?BRIDGE_BIN not set}"

if [ ! -f /config/config.yaml ]; then
  echo "No /config/config.yaml: add this bridge to BRIDGES in .env and run setup.sh." >&2
  exit 1
fi

install -m 600 /config/config.yaml /data/config.yaml
cd /data

if command -v su-exec >/dev/null 2>&1; then
  chown -R 1337:1337 /data
  exec su-exec 1337:1337 "$BRIDGE_BIN" -c /data/config.yaml --no-update
fi
exec "$BRIDGE_BIN" -c /data/config.yaml --no-update
