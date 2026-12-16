#!/usr/bin/env bash
# Put the PDFium libraries where pdfium_dart's build hook looks before it
# downloads them, so a build never depends on that download.
#
#   tooling/scripts/prefetch_pdfium.sh            # what this runner builds for
#   tooling/scripts/prefetch_pdfium.sh mac-arm64  # or name the targets
#
# The hook (pdfium_dart/hook/build.dart) fetches one GitHub release asset per
# target with a single request and no retry, and fails the whole build when
# that request does. It skips the download when the library is already in
# the hooks' shared output directory, which is where this writes it: with
# retries and backoff, and checked against a hash pinned here. CI keeps that
# directory in the Actions cache (.github/actions/setup-flutter).
#
# Never fatal: whatever this cannot fetch, the hook still tries on its own.
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)

version=$(awk '/^  pdfium_dart:$/{f=1} f&&/version:/{gsub(/"/,"",$2); print $2; exit}' "$root/pubspec.lock")

# The release each pdfium_dart version's hook downloads (its _pdfiumRelease),
# and the sha256 GitHub lists for each asset of that release.
case "$version" in
  0.2.5) release=chromium/7811 ;;
  *)
    echo "::warning::No PDFium release pinned for pdfium_dart $version in $0; the build hook will download it itself."
    exit 0
    ;;
esac

sha_for() {
  case "$release/$1" in
    chromium/7811/android-arm) echo bb9250eefb33343f56f27f7e60c81ab3236d932c40e21557bf02ca4c276eb832 ;;
    chromium/7811/android-arm64) echo f51539cadeb5135534305b8bdf8685ce2fbe9991dbbc5b35f553108411b9ed14 ;;
    chromium/7811/android-x64) echo 23faaf6f993a39524d9dc7fafbb760e295f8bd5e9ffa46139bad2299fb5c80f3 ;;
    chromium/7811/linux-arm64) echo 1682079aae24d73fcfb4f1ae115dd7b661780ad31ad43c8804da2d518dc546e8 ;;
    chromium/7811/linux-x64) echo e76e0a37aefb843d56f04657475ce612157021b1ebc53d801f2fbfcc537ccf64 ;;
    chromium/7811/mac-arm64) echo f9bbf1ebdc459e5f5ff25b2d457cc21db55ebfc0cf3d89fc1b90ce5445dac394 ;;
    chromium/7811/mac-x64) echo b31565aacda1f84393cd98438b06b49f21124888785e7dd1ddf015fa4406bd80 ;;
    chromium/7811/win-x64) echo 2e7af12674ac3716cb0e20369bb9fb269ceadfa2f0b0597097a520e6834175a0 ;;
  esac
}

# The file inside the archive, and its name in the hook's output.
library_for() {
  case "$1" in
    mac-*) echo lib/libpdfium.dylib ;;
    win-*) echo bin/pdfium.dll ;;
    *) echo lib/libpdfium.so ;;
  esac
}

if [ $# -gt 0 ]; then
  targets=("$@")
else
  # What a job on this runner builds: the host for tests and desktop, both
  # Mac architectures for a universal app, Android's ABIs on Linux.
  case "$(uname -s)/$(uname -m)" in
    Darwin/*) targets=(mac-arm64 mac-x64) ;;
    Linux/aarch64 | Linux/arm64) targets=(linux-arm64 android-arm android-arm64 android-x64) ;;
    Linux/*) targets=(linux-x64 android-arm android-arm64 android-x64) ;;
    MINGW* | MSYS* | CYGWIN*) targets=(win-x64) ;;
    *) targets=() ;;
  esac
fi

out="$root/.dart_tool/hooks_runner/shared/pdfium_dart/build/${release//\//_}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

for target in "${targets[@]}"; do
  library=$(library_for "$target")
  dest="$out/$target/$(basename "$library")"
  if [ -s "$dest" ]; then
    echo "PDFium $release $target: cached"
    continue
  fi
  url="https://github.com/bblanchon/pdfium-binaries/releases/download/${release/\//%2F}/pdfium-$target.tgz"
  archive="$tmp/$target.tgz"
  fetched=
  for attempt in 1 2 3 4 5; do
    if curl -fsSL --connect-timeout 20 --max-time 300 -o "$archive" "$url"; then
      fetched=1
      break
    fi
    echo "PDFium $target: attempt $attempt failed, retrying in $((attempt * 10))s"
    sleep $((attempt * 10))
  done
  if [ -z "$fetched" ]; then
    echo "::warning::Could not fetch $url; the build hook will try again."
    continue
  fi
  want=$(sha_for "$target")
  if [ -z "$want" ]; then
    echo "::warning::No sha256 pinned for PDFium $release $target in $0; not using the download."
    continue
  fi
  if [ "$(sha256 "$archive")" != "$want" ]; then
    echo "::warning::$url does not match its pinned sha256; not using it."
    continue
  fi
  mkdir -p "$tmp/$target" "$(dirname "$dest")"
  if tar -xzf "$archive" -C "$tmp/$target" "$library" && mv "$tmp/$target/$library" "$dest"; then
    echo "PDFium $release $target → $dest"
  else
    echo "::warning::$url has no $library."
  fi
done
exit 0
