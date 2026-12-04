#!/bin/zsh
# Measures how hard Reel works while it plays: CPU, memory and macOS's energy impact for each way it plays video,
# plus whether memory creeps up over a long loop. Writes the results to BENCHMARKS.md.
#   scripts/benchmark.sh            (about 4 minutes; windows on REEL_SCREEN, default "HP"; no sound)
setopt null_glob
cd "$(dirname "$0")/.."
W="${TMPDIR:-/tmp}/reel-bench"
mkdir -p "$W"
export REEL_SCREEN=${REEL_SCREEN:-HP} REEL_TEST_MUTE=1
echo "Building a test build…"
REEL_TESTING=1 swift build -c release --build-path .build/testing 2>&1 | tail -1
scripts/make-test-media.sh "$W" >/dev/null
rm -f "$W/ReelBench"; cp .build/testing/release/Reel "$W/ReelBench"     # (a fresh file: see scripts/test.sh)
defaults delete ReelBench >/dev/null 2>&1
PID=""
trap '[[ -n $PID ]] && kill $PID 2>/dev/null' EXIT

play() {   # file → starts Reel looping it, sets PID
  local lib="$W/lib.json"
  print -r -- "[{\"name\":\"Bench\",\"id\":\"$(uuidgen)\",\"tracks\":[{\"kind\":\"local\",\"source\":\"file://${1// /%20}\",\"autoTitle\":\"bench\",\"loop\":true,\"id\":\"$(uuidgen)\"}]}]" > "$lib"
  REEL_LIBRARY="$lib" REEL_PLAY=first "$W/ReelBench" > /dev/null 2>&1 &
  PID=$!
}
idle() {
  mkdir -p "$W/empty"; REEL_LIBRARY="$W/empty" "$W/ReelBench" > /dev/null 2>&1 &
  PID=$!
}
# samples once a second for $1 seconds → "avg CPU %|peak MB|energy impact"
sample() {
  local n=0 cpu=0 peak=0 c r
  for i in {1..$1}; do
    read c r <<< "$(ps -o %cpu=,rss= -p $PID)"
    cpu=$(( cpu + c )); n=$(( n + 1 )); (( r > peak )) && peak=$r
    sleep 1
  done
  local power=$(top -l 2 -s 3 -pid $PID -stats power | tail -1 | tr -d ' ')
  printf "%.0f|%d|%s" $(( cpu / n )) $(( peak / 1024 )) "$power"
}
measure() {   # label, how it plays, file ("" = idle)
  if [[ -z $3 ]]; then idle; else play "$3"; fi
  sleep 5                                     # past start-up
  local r=$(sample 15)
  kill $PID 2>/dev/null; wait $PID 2>/dev/null; PID=""
  ROWS+="| $1 | $2 | ${r//|/ | } |"$'\n'
  echo "  $1: CPU ${r%%|*}%"
}

ROWS=""
echo "Measuring (15 s each, after 5 s to settle)…"
measure "Nothing playing" "—" ""
measure "720p H.264" "macOS's player" "$W/demo/Aurora.mp4"
measure "4K H.264 (25 Mbit/s)" "macOS's player" "$W/extras/4K.mp4"
measure "1080p HEVC (.mkv)" "Reel's decoder, media engine" "$W/extras/HEVC 1080p.mkv"
measure "Transparent VP9 (.webm)" "Reel's decoder, software (libvpx)" "$W/extras/alpha.webm"
measure "H.264 + 2 audio tracks (.mkv)" "Reel's decoder, media engine" "$W/extras/Two languages.mkv"

echo "Long loop (memory over 2 minutes)…"
play "$W/extras/HEVC 1080p.mkv"
sleep 10; m1=$(( $(ps -o rss= -p $PID) / 1024 ))
sleep 110; m2=$(( $(ps -o rss= -p $PID) / 1024 ))
kill $PID 2>/dev/null; wait $PID 2>/dev/null; PID=""
echo "  HEVC looping: ${m1} MB after 10 s, ${m2} MB after 2 min"
defaults delete ReelBench >/dev/null 2>&1

cat > BENCHMARKS.md <<MD
# Reel benchmarks

How hard Reel works while it plays, measured by \`scripts/benchmark.sh\` on $(date +%Y-%m-%d):
$(sysctl -n hw.model), $(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion), Reel at
\`$(git rev-parse --short HEAD)\`. Each clip loops in a small window with the sound off; numbers are averages
over 15 seconds after 5 seconds to settle. CPU is the share of one core (100% = one core busy); energy impact
is the figure Activity Monitor shows (lower is better; it's what macOS uses for battery estimates).

| Playing | How | CPU % | Peak memory (MB) | Energy impact |
|---|---|---|---|---|
${ROWS}
**Memory over a long loop:** 1080p HEVC looping in Reel's decoder used ${m1} MB after 10 seconds and ${m2} MB
after 2 minutes.

Run it again after changes to playback: \`scripts/benchmark.sh\` (it overwrites this file).
MD
echo "Wrote BENCHMARKS.md"
