#!/bin/zsh
# Signs a release's Linux and Windows update files with Reel's release key, so reel-mpv will install them
# (Sources/ReelMPV/Updater.swift checks the .sig the same way the Mac app checks Reel.zip.sig).
#   scripts/sign-other-platforms.sh v26.50.01     release.sh runs this; run it again if it was interrupted
# The files are built by GitHub (.github/workflows/other-platforms.yml) when the release is published; this waits
# for that, downloads them, signs them here (the private key never leaves this Mac's Keychain) and uploads the .sig.
set -e
cd "$(dirname "$0")/.."
GH=$(command -v gh || echo /opt/homebrew/bin/gh)
TAG=${1:?usage: scripts/sign-other-platforms.sh <tag>}
FILES=(Reel-linux-x86_64.AppImage Reel-linux-aarch64.AppImage Reel-Setup-windows-x86_64.exe)

echo "Waiting for the Linux and Windows builds of $TAG (about 20 minutes)…"
RUN=""
for i in {1..60}; do
  RUN=$("$GH" run list --workflow other-platforms.yml --event release --limit 10 --json databaseId,headBranch \
        --jq ".[] | select(.headBranch == \"$TAG\") | .databaseId" | head -1)
  [[ -n "$RUN" ]] && break
  sleep 10
done
[[ -n "$RUN" ]] || { echo "No Linux/Windows build started for $TAG."; exit 1; }
"$GH" run watch "$RUN" --exit-status --interval 30 >/dev/null || { echo "The Linux/Windows build of $TAG failed (run $RUN)."; exit 1; }

DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
for f in $FILES; do "$GH" release download "$TAG" --pattern "$f" --dir "$DIR"; done
for f in $FILES; do
  swift scripts/release-signing.swift sign "$DIR/$f" >/dev/null
  swift scripts/release-signing.swift verify "$DIR/$f" >/dev/null
done
SIGS=()
for f in $FILES; do SIGS+=("$DIR/$f.sig"); done
"$GH" release upload "$TAG" "${SIGS[@]}" --clobber
echo "Signed the Linux and Windows updates of $TAG."
