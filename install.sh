#!/bin/zsh
# Installs (or updates to) the newest Reel release in /Applications, or in your own Applications folder
# (~/Applications) if this account can't change /Applications. No administrator password either way.
#   curl -fsSL https://raw.githubusercontent.com/kaioker/reel/main/install.sh | zsh
#
# Nothing already installed is touched until the download has passed every check: it must carry a valid signature
# from Reel's release key (checked with macOS's own openssl against the key below), be Reel, and pass macOS's code
# signature check. The new copy is then put in beside the old one and swapped in; if anything fails, the old one
# goes back.
set -e
setopt pipefail
REPO="https://github.com/kaioker/reel/releases/latest/download"
fail() { print -r -- "Reel wasn't installed: $1"; exit 1; }

# Can Reel run here at all? (sysctl, not uname: a Terminal running under Rosetta calls an M-series Mac Intel)
[[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" == 1 ]] || fail "this Mac has an Intel processor, and Reel needs Apple Silicon (M1 or later)."
autoload -Uz is-at-least
MACOS=$(sw_vers -productVersion)
is-at-least 13.0 "$MACOS" || fail "this Mac has macOS $MACOS, and Reel needs macOS 13 or later."

APPS=${REEL_INSTALL_DIR:-/Applications}          # (REEL_INSTALL_DIR: somewhere else, e.g. to try this out)
# An account that isn't an administrator can't change /Applications: use its own folder, unless there's already a
# Reel in /Applications (a second copy beside it would only confuse things).
if [[ -z "$REEL_INSTALL_DIR" && ! -w "$APPS" && ! -e "$APPS/Reel.app" ]]; then
  APPS="$HOME/Applications"
  mkdir -p "$APPS"
fi
TARGET="$APPS/Reel.app" STAGED="$APPS/.Reel.app.install" PREVIOUS="$APPS/.Reel.app.previous"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"; rm -rf "$STAGED"' EXIT

# Reel's release key (P-256; derived from the key that signs Reel's own updates). scripts/release-signing.swift.
cat > "$TMP/release-key.pem" <<'KEY'
-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE3GgHeg+bMXpgWcUMbb8YI+PJNgOb
BEnFAxOYlOnEFPbLBymBcYHGzDkDeo/6boB4FLhjrj+nXl3Omt/QOI00jQ==
-----END PUBLIC KEY-----
KEY

echo "Downloading Reel…"
curl -fL --progress-bar -o "$TMP/Reel.zip" "${REEL_INSTALL_ZIP_URL:-$REPO/Reel.zip}" || fail "the download didn't finish."
curl -fsSL -o "$TMP/Reel.zip.p256.sig" "${REEL_INSTALL_SIG_URL:-$REPO/Reel.zip.p256.sig}" || fail "the release has no signature."
base64 -D -i "$TMP/Reel.zip.p256.sig" -o "$TMP/sig.der" 2>/dev/null || fail "the signature is unreadable."
/usr/bin/openssl dgst -sha256 -verify "$TMP/release-key.pem" -signature "$TMP/sig.der" "$TMP/Reel.zip" >/dev/null 2>&1 \
  || fail "the download isn't signed with Reel's release key, so it may not be genuine."

ditto -x -k "$TMP/Reel.zip" "$TMP/new" || fail "the download couldn't be unpacked."
NEW="$TMP/new/Reel.app"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$NEW/Contents/Info.plist" 2>/dev/null)" == app.reel.player ]] \
  || fail "the download isn't Reel."
/usr/bin/codesign --verify --deep --strict "$NEW" 2>/dev/null || fail "the downloaded app is damaged."
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$NEW/Contents/Info.plist")

[[ -w "$APPS" ]] || fail "you can't write to $APPS (an administrator account can)."
# Copied in beside the installed one (same disk), so the swap is two renames
rm -rf "$STAGED"
ditto "$NEW" "$STAGED" || fail "it couldn't be copied to $APPS."
/usr/bin/codesign --verify --deep --strict "$STAGED" 2>/dev/null || fail "the copy in $APPS is damaged."

# The copy being replaced, if it's running, is asked to quit (it saves first); it's never forced.
running() { for p in $(pgrep -x Reel); do ps -o comm= -p $p; done | grep -qF "$TARGET/Contents/MacOS/" }
if running; then
  echo "Asking Reel to quit…"
  osascript -e 'tell application id "app.reel.player" to quit' >/dev/null 2>&1 || true
  for i in {1..50}; do running || break; sleep 0.2; done
  running && fail "Reel is still running. Quit it and run this again."
fi

rm -rf "$PREVIOUS"
if [[ -e "$TARGET" ]]; then mv "$TARGET" "$PREVIOUS" || fail "the installed Reel couldn't be moved aside."; fi
if mv "$STAGED" "$TARGET" && /usr/bin/codesign --verify --deep --strict "$TARGET" 2>/dev/null; then
  rm -rf "$PREVIOUS"
else
  rm -rf "$TARGET"
  [[ -e "$PREVIOUS" ]] && mv "$PREVIOUS" "$TARGET"
  fail "the new copy didn't check out once in place, so the previous one was put back."
fi
xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true   # (curl adds no mark, so there's nothing to ask about)
echo "Installed Reel v$VERSION in $APPS"
[[ -n "$REEL_INSTALL_NOOPEN" ]] || open "$TARGET"
