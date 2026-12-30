#!/bin/sh
# Starts a finished Linux tarball once on clean systems, in Docker.
#
#   tooling/install/start_linux_bundle.sh <tarball> [image]
#
# Without an image it runs on the oldest Ubuntu the build supports, on the
# Ubuntu it is built on and on Fedora, at the same time. Each container gets
# the packages README.md lists and a virtual screen, and nothing else. The app
# passes when its window opens, which it does with the first frame it draws,
# and it is still running a few seconds later. Ubuntu 26.04 has the FFmpeg
# version of the build, so there the video thumbnail plugin has to load too.
set -eu

[ $# -ge 1 ] || { sed -n '2,12p' "$0" >&2; exit 2; }
dir=$(cd "$(dirname "$1")" && pwd)
file=$(basename "$1")

if [ $# -lt 2 ]; then
  logs=$(mktemp -d)
  trap 'rm -rf "$logs"' EXIT
  failed=0
  pids=
  for image in ubuntu:24.04 ubuntu:26.04 fedora:45; do
    "$0" "$1" "$image" >"$logs/$image" 2>&1 &
    pids="$pids $image=$!"
  done
  for entry in $pids; do
    image=${entry%=*}
    if wait "${entry##*=}"; then
      tail -n 1 "$logs/$image"
    else
      failed=1
      echo "--- $image"
      cat "$logs/$image"
    fi
  done
  exit "$failed"
fi

image=$2
thumbnails=
[ "$image" != ubuntu:26.04 ] || thumbnails=1

docker run --rm -i -v "$dir/$file:/sennit.tar.gz:ro" \
  -e THUMBNAILS="$thumbnails" "$image" sh -s <<'IN_CONTAINER'
set -eu
if command -v apt-get >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  { apt-get update && apt-get install -y --no-install-recommends \
      libgtk-3-0 libgles2 libsecret-1-0 libsqlite3-0 libmpv2 \
      xvfb xauth x11-utils dbus; } >/tmp/packages 2>&1 ||
    { tail -n 20 /tmp/packages; exit 1; }
else
  dnf install -y --setopt=install_weak_deps=False \
    gtk3 libglvnd-gles libsecret sqlite-libs mpv-libs \
    xorg-x11-server-Xvfb xauth xwininfo dbus-daemon tar gzip >/tmp/packages 2>&1 ||
    { tail -n 20 /tmp/packages; exit 1; }
fi

mkdir /sennit
tar -xzf /sennit.tar.gz -C /sennit
cat > /start <<'START'
/sennit/weft >/tmp/app.log 2>&1 &
app=$!
opened=
for _ in $(seq 60); do
  kill -0 "$app" 2>/dev/null || break
  if xwininfo -root -tree | grep -q '"weft"'; then opened=1; break; fi
  sleep 1
done
sleep 5
if ! kill -0 "$app" 2>/dev/null; then
  code=0; wait "$app" || code=$?
  echo "Sennit stopped with exit code $code"; exit 1
fi
[ -n "$opened" ] || { echo "Sennit runs but opened no window"; exit 1; }
kill "$app"
START
result=0
env -u LD_LIBRARY_PATH dbus-run-session -- xvfb-run -a sh /start || result=$?
[ "$result" = 0 ] || { cat /tmp/app.log; exit "$result"; }
if [ -n "$THUMBNAILS" ] && grep 'Video thumbnails are off' /tmp/app.log; then exit 1; fi
. /etc/os-release
echo "Sennit starts on $PRETTY_NAME"
IN_CONTAINER
