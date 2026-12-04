# FFmpeg's source: the version both builds use, its SHA-256, and fetching it (sourced by build-ffmpeg.sh and
# build-ffmpeg-libs.sh). The tarball is checked every time it's used, not only when downloaded; anything that
# doesn't match is refused. The checksum matches the one Homebrew's formula pinned for the same file.
FFMPEG_VER=9.0.2
FFMPEG_SHA256=8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e

# fetch_ffmpeg <folder>: makes sure <folder>/ffmpeg-$FFMPEG_VER.tar.xz is the genuine tarball.
fetch_ffmpeg() {
  local tar="$1/ffmpeg-$FFMPEG_VER.tar.xz"
  if [[ ! -f "$tar" || "$(shasum -a 256 "$tar" | cut -d' ' -f1)" != "$FFMPEG_SHA256" ]]; then
    echo "Downloading FFmpeg $FFMPEG_VER source from ffmpeg.org…"
    curl -fL --progress-bar -o "$tar" "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VER.tar.xz"
  fi
  [[ "$(shasum -a 256 "$tar" | cut -d' ' -f1)" == "$FFMPEG_SHA256" ]] || { echo "The FFmpeg download doesn't match its checksum — not using it."; rm -f "$tar"; exit 1; }
}
