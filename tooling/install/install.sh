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

# Whether the system has a library the app opens by name while it runs, which
# ldd does not list. Without ldconfig there is no telling, so it says yes.
has_library() {
  known=$(PATH="$PATH:/sbin:/usr/sbin" ldconfig -p 2>/dev/null) || return 0
  printf '%s\n' "$known" | grep -qF "$1"
}

# Says which system libraries the installed app does not find. The app is in
# place by then, so this only reports: installing them later is enough.
check_linux_libraries() {
  if ! command -v ldd >/dev/null 2>&1; then
    say "Could not check the system libraries (no ldd). Sennit needs GTK 3, OpenGL ES and libsecret, and libmpv to play voice messages."
    return 0
  fi
  needs=$(LC_ALL=C ldd "$2" 2>&1) || true
  missing=$(printf '%s\n' "$needs" | awk '/=> not found/ { print $1 }' | sort -u)
  has_library libGLESv2.so.2 || missing="${missing:+$missing
}libGLESv2.so.2"
  old=$(printf '%s\n' "$needs" | sed -n "s/.*version \`\([A-Z]*_[0-9.]*\)' not found.*/\1/p" | sort -u)

  if [ -n "$old" ]; then
    say ""
    say "Sennit will not start here: this system is older than the build allows (missing $(printf '%s' "$old" | tr '\n' ' ' | sed 's/ $//'))."
    say "It needs Ubuntu 24.04, Debian 13, Fedora 40 or newer."
  fi
  if [ -n "$missing" ]; then
    say ""
    say "Sennit will not start yet. These libraries are missing on this system:"
    printf '%s\n' "$missing" | sed 's/^/  /'
  fi

  mpv=yes
  has_library libmpv.so || mpv=
  [ -n "$mpv" ] || { say ""; say "libmpv is missing: Sennit starts without it but cannot play voice messages."; }

  if [ -n "$missing" ] || [ -z "$mpv" ]; then
    if command -v apt-get >/dev/null 2>&1; then
      say "Install what is missing with:  sudo apt install libgtk-3-0 libgles2 libsecret-1-0 libsqlite3-0 libmpv2"
    elif command -v dnf >/dev/null 2>&1; then
      say "Install what is missing with:  sudo dnf install gtk3 libglvnd-gles libsecret sqlite-libs mpv-libs"
    else
      say "Install GTK 3, OpenGL ES (libGLESv2), libsecret, SQLite and libmpv with your package manager."
    fi
  fi

  thumbnails="$1/lib/libfc_native_video_thumbnail_plugin.so"
  if [ -f "$thumbnails" ] &&
    LC_ALL=C ldd "$thumbnails" 2>/dev/null | grep -Eq '^[[:space:]]*lib(av|sw)[a-z]*\.so.* => not found'; then
    say ""
    say "Optional: FFmpeg 8 is not installed, so videos have no preview picture. Everything else works."
  fi
}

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
  check_linux_libraries "$dest" "$bin"
fi
