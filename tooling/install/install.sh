#!/bin/sh
# Install the latest desktop release on macOS or Linux.
#
#   curl -fsSL https://raw.githubusercontent.com/bostrot/sennit/main/tooling/install/install.sh | sh
#
# macOS: the .app goes to /Applications (or ~/Applications when that is not
# writable). Linux: the bundle goes to ~/.local/share/<app>, a launcher to
# ~/.local/bin and a desktop entry to ~/.local/share/applications.
#
# Pin a version with VERSION=1.0.6, pick the install root with PREFIX=… .

set -eu

REPO="bostrot/sennit"
# Apple team that signs the macOS releases.
TEAM_ID="D4U2L824A5"
VERSION="${VERSION:-}"

say() { printf '%s\n' "$*"; }
die() { printf 'install: %s\n' "$*" >&2; exit 1; }

command -v curl >/dev/null 2>&1 || die "curl is required"

case "$(uname -s)" in
  Darwin) os=macos; pattern='-macos\.zip$' ;;
  Linux)
    os=linux
    case "$(uname -m)" in
      x86_64|amd64) arch=x64 ;;
      aarch64|arm64) arch=arm64 ;;
      *) die "unsupported architecture $(uname -m)" ;;
    esac
    pattern="-linux-$arch\\.tar\\.gz\$"
    ;;
  *) die "unsupported OS $(uname -s) — on Windows use install.ps1" ;;
esac

if [ -n "$VERSION" ]; then
  api="https://api.github.com/repos/$REPO/releases/tags/v${VERSION#v}"
else
  api="https://api.github.com/repos/$REPO/releases/latest"
fi

# Release assets are named <App>-<version>-<platform>.<ext>; matching on the
# suffix keeps this working across renames of the app. Each asset's SHA-256 comes from the same API answer (GitHub computes it on upload); it is
# the digest listed just before the asset's download URL.
pick=$(curl -fsSL "$api" \
  | grep -oE '"(digest|browser_download_url)": *"[^"]*"' \
  | sed -E 's/^"([a-z_]+)": *"(.*)"$/\1 \2/' \
  | PATTERN=$pattern awk '
      $1 == "digest" { digest = $2; next }
      $1 == "browser_download_url" {
        if ($2 ~ /^https:\/\// && $2 ~ ENVIRON["PATTERN"]) { print digest, $2; exit }
        digest = ""
      }') || true
want=${pick%% *}
url=${pick#* }
[ -n "$pick" ] && [ "$url" != "$pick" ] || die "no $os${arch:+ $arch} build in ${VERSION:-the latest} release of $REPO"
case "$want" in
  sha256:*) want=${want#sha256:} ;;
  *) die "the release lists no SHA-256 for $(basename "$url"); not installing it" ;;
esac
printf '%s' "$want" | grep -Eq '^[0-9a-f]{64}$' || die "the release lists a malformed SHA-256 for $(basename "$url")"

file=$(basename "$url")
name=${file%%-*}
lower=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

say "Downloading $file"
curl -fL --progress-bar -o "$tmp/$file" "$url"

if command -v sha256sum >/dev/null 2>&1; then
  got=$(sha256sum "$tmp/$file" | cut -d' ' -f1)
elif command -v shasum >/dev/null 2>&1; then
  got=$(shasum -a 256 "$tmp/$file" | cut -d' ' -f1)
else
  die "sha256sum or shasum is required to check the download"
fi
[ "$got" = "$want" ] || die "$file does not match the release's SHA-256 ($got, expected $want); not installing it"

if [ "$os" = macos ]; then
  ditto -x -k "$tmp/$file" "$tmp/x"
  app=$(find "$tmp/x" -maxdepth 1 -name '*.app' | head -n 1)
  [ -n "$app" ] || die "no .app inside $file"
  # Release builds are signed with the project's Developer ID and notarized;
  # anything else is not installed, and only then is the quarantine flag
  # dropped below.
  codesign --verify --deep --strict \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$TEAM_ID\"" "$app" \
    || die "$(basename "$app") is not signed by the Sennit developer ID; not installing it"
  dest="${PREFIX:-/Applications}"
  [ -w "$dest" ] || dest="$HOME/Applications"
  mkdir -p "$dest"
  target="$dest/$(basename "$app")"
  rm -rf "$target"
  ditto "$app" "$target"
  xattr -dr com.apple.quarantine "$target" 2>/dev/null || true
  say "Installed $target"
  say "Open it with:  open \"$target\""
else
  prefix="${PREFIX:-$HOME/.local}"
  dest="$prefix/share/$lower"
  rm -rf "$dest"
  mkdir -p "$dest" "$prefix/bin" "$prefix/share/applications" \
    "$prefix/share/icons/hicolor/256x256/apps"
  tar -xzf "$tmp/$file" -C "$dest"
  bin=$(find "$dest" -maxdepth 1 -type f -perm -u+x | head -n 1)
  [ -n "$bin" ] || die "no executable inside $file"
  ln -sf "$bin" "$prefix/bin/$lower"
  curl -fsSL -o "$prefix/share/icons/hicolor/256x256/apps/$lower.png" \
    "https://raw.githubusercontent.com/$REPO/main/docs/images/sennit-icon.png" || true
  cat > "$prefix/share/applications/$lower.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$name
Comment=Every conversation, one thread
Exec=$bin
Icon=$lower
Categories=Network;InstantMessaging;Chat;
Terminal=false
EOF
  say "Installed to $dest"
  case ":$PATH:" in
    *":$prefix/bin:"*) say "Run it with:  $lower" ;;
    *) say "Run it with:  $prefix/bin/$lower  (add $prefix/bin to PATH for '$lower')" ;;
  esac
  say "Needs GTK 3, libsecret, SQLite and libmpv (for audio) — e.g. sudo apt install libgtk-3-0 libsecret-1-0 libsqlite3-0 libmpv2"
fi
