#!/bin/zsh
# Builds a new version of Reel and publishes it as the latest GitHub release.
#   ./release.sh            → builds vYY.WW.NN, commits VERSION, tags, pushes, uploads Reel.zip and the installer
# Source changes must be committed first (only VERSION may be uncommitted).
set -e
cd "$(dirname "$0")"
GH=$(command -v gh || echo /opt/homebrew/bin/gh)

if [[ -n "$(git status --porcelain | grep -v ' VERSION$')" ]]; then
  echo "Commit your changes first (git status shows uncommitted files)."; exit 1
fi

# Updates are signed with Reel's release key (Keychain); without it Reel wouldn't install the release, so stop now.
swift scripts/release-signing.swift public >/dev/null || {
  echo "This Mac doesn't have Reel's release key. On the Mac that has it: swift scripts/release-signing.swift export <file>"
  echo "then here: swift scripts/release-signing.swift import <file>"; exit 1; }

# Every test has to pass first: unit tests and the scenarios that drive the app (a few minutes).
echo "Running the tests — a release needs them all to pass…"
scripts/test.sh || { echo "Tests failed, so nothing was released."; exit 1; }

./build.sh
VER=$(cat VERSION)
TAG="v$VER"

OUT=".build/release-zip"
rm -rf "$OUT" && mkdir -p "$OUT"
ditto -c -k --keepParent Reel.app "$OUT/Reel.zip"
swift scripts/release-signing.swift sign "$OUT/Reel.zip"          # → Reel.zip.sig (Reel checks it), Reel.zip.p256.sig (install.sh)
swift scripts/release-signing.swift verify "$OUT/Reel.zip"
scripts/build-mac-installer.sh Reel.app "$OUT/Reel-Installer.pkg"   # for people; Reel.zip is what updates and install.sh use
rm -rf Reel.app   # the zip and installer are what ship; don't leave a second copy of Reel lying around

git add VERSION
git commit -q -m "Release $TAG" -m "Reel was designed and directed by kaioker and built by Claude, Anthropic's AI."
git tag "$TAG"
git push -q
git push -q origin "$TAG"

"$GH" release create "$TAG" "$OUT/Reel.zip" "$OUT/Reel.zip.sig" "$OUT/Reel.zip.p256.sig" "$OUT/Reel-Installer.pkg" --title "Reel $TAG" --latest \
  --notes "Mac: open Reel-Installer.pkg ([how to](https://github.com/kaioker/reel#install)). Windows: Reel-Setup-windows-x86_64.exe. Linux: the AppImage. Windows and Linux files appear about 20 minutes after the release."
echo "Published Reel $TAG"

# the Linux and Windows downloads are built by GitHub now; sign their update files when they're up
scripts/sign-other-platforms.sh "$TAG" || echo "Run scripts/sign-other-platforms.sh $TAG later: until then Linux and Windows copies are pointed at the release page instead of updating themselves."
