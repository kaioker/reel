#!/bin/zsh
# Makes the Mac installer from a finished Reel.app.
#   scripts/build-mac-installer.sh <Reel.app> <out.pkg>        release.sh runs this
# It isn't signed by Apple's rules (Reel has no Developer ID), so a downloaded copy needs "Open Anyway" once, like
# Reel.zip did. What it adds: it refuses unsupported Macs with a reason, puts Reel in the right folder, and can
# install for one person without an administrator. Reel itself then opens with no warning.
set -euo pipefail
APP=${1:?usage: scripts/build-mac-installer.sh <Reel.app> <out.pkg>}
OUT=${2:?usage: scripts/build-mac-installer.sh <Reel.app> <out.pkg>}
SRC="${0:A:h}/../packaging/mac"

codesign --verify --deep --strict "$APP" || { echo "$APP doesn't verify"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
TMP=$(mktemp -d)
trap 'rm -rf "${TMP:?}"' EXIT

mkdir -p "$TMP/root" "$TMP/resources"
ditto "$APP" "$TMP/root/Reel.app"
# A downloaded mark inside the package would be installed with it, and macOS would warn about Reel after all
xattr -dr com.apple.quarantine "$TMP/root/Reel.app"
if xattr -lr "$TMP/root/Reel.app" | grep -q com.apple.quarantine; then echo "Reel.app still carries a quarantine mark"; exit 1; fi
# Always into Applications: left to itself, Installer "updates" any other copy of Reel it finds, wherever that is.
# And reinstalling, or going back a version, is allowed.
pkgbuild --analyze --root "$TMP/root" "$TMP/components.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$TMP/components.plist"
plutil -replace 0.BundleIsVersionChecked -bool NO "$TMP/components.plist"
pkgbuild --root "$TMP/root" --component-plist "$TMP/components.plist" --identifier app.reel.player.pkg \
  --version "$VERSION" --install-location /Applications --scripts "$SRC/scripts" --min-os-version 13.0 \
  "$TMP/Reel.pkg" >/dev/null

sed "s/@VERSION@/$VERSION/g" "$SRC/distribution.xml" > "$TMP/distribution.xml"
for f in welcome conclusion; do sed "s/@VERSION@/$VERSION/g" "$SRC/resources/$f.html" > "$TMP/resources/$f.html"; done
productbuild --distribution "$TMP/distribution.xml" --resources "$TMP/resources" --package-path "$TMP" "$OUT" >/dev/null
echo "Made $OUT (Reel v$VERSION)"
