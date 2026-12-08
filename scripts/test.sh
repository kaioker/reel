#!/bin/zsh
# Runs Reel's tests: the unit tests (swift test), then the built-in scenarios that drive the real app
# (TestHooks.swift), checking each one prints what it must. Offline; about two minutes.
#
#   scripts/test.sh                 everything
#   scripts/test.sh level savefail  just these scenarios (names below)
#   scripts/test.sh --tsan          also the stress scenario under Thread Sanitizer (slower)
#   scripts/test.sh --online        also the scenarios that need the internet (posts on X)
#
# Windows open on the display named by REEL_SCREEN (default "HP"), with no sound. The scenarios run from a
# renamed copy of the app ("ReelTest"), so they get their own settings instead of a developer's.
# Needs Homebrew's ffmpeg to make the test clips (scripts/make-test-media.sh).
setopt null_glob
cd "$(dirname "$0")/.."
ROOT=$PWD
TSAN=0; ONLINE=0; ONLY=()
for a in "$@"; do case $a in --tsan) TSAN=1;; --online) ONLINE=1;; *) ONLY+=$a;; esac; done

W="${TMPDIR:-/tmp}/reel-tests"
mkdir -p "$W/logs"
export REEL_SCREEN=${REEL_SCREEN:-HP} REEL_TEST_MUTE=1

print -P "%BUnit tests%b"
swift test > "$W/logs/unit.log" 2>&1; UNIT=$?
grep -E "✘|Test run with" "$W/logs/unit.log" | sed 's/^/  /'
[[ $UNIT == 0 ]] || echo "  (output: $W/logs/unit.log)"

print -P "\n%BBuilding%b (a test build: the scenarios and test switches are only in these)"
REEL_TESTING=1 swift build -c release --build-path .build/testing 2>&1 | tail -1 | sed 's/^/  /'
[[ $pipestatus[1] == 0 ]] || { echo "  build failed"; exit 1; }
scripts/make-test-media.sh "$W" | sed 's/^/  /'
# A renamed copy: macOS keeps its settings apart ("ReelTest"), started fresh each run.
# (removed first: copying over a binary that has already run, in place, leaves macOS's cached signature for the
# old one, and the new one is killed the moment it starts)
rm -f "$W/ReelTest"; cp .build/testing/release/Reel "$W/ReelTest"
defaults delete ReelTest >/dev/null 2>&1

# Playlists for the scenarios (old single-file format: a JSON list, as REEL_LIBRARY accepts)
track() { print -rn -- "{\"kind\":\"local\",\"source\":\"file://${2// /%20}\",\"autoTitle\":\"$1\",\"loop\":${3:-false},\"id\":\"$(uuidgen)\"}" }
library() {   # file, playlist name, tracks…
  local f=$1 name=$2; shift 2
  print -r -- "[{\"name\":\"$name\",\"id\":\"$(uuidgen)\",\"tracks\":[${(j:,:)@}]}]" > "$f"
}
D="$W/demo" E="$W/extras"
fresh() {     # writes the playlists again before each scenario (scenarios change them)
  library "$W/album.json" Album "$(track Aurora "$D/Aurora.mp4" true)" "$(track 'Two languages' "$E/Two languages.mkv" true)"
  library "$W/decoder.json" Decoder "$(track 'Two languages' "$E/Two languages.mkv" true)" "$(track HEVC "$E/HEVC 1080p.mkv" true)" "$(track alpha "$E/alpha.webm" true)"
  library "$W/subs.json" Subs "$(track 'Two languages' "$E/Two languages.mkv")" "$(track Sidecar "$E/Sidecar.mp4")" "$(track Aurora "$D/Aurora.mp4")"
  library "$W/bars.json" Bars "$(track Letterboxed "$E/Letterboxed.mp4" true)" "$(track Pillarboxed "$E/Pillarboxed.mkv" true)" "$(track 'Bars then full' "$E/Bars then full.mp4")" "$(track Aurora "$D/Aurora.mp4" true)"
  library "$W/demo.json" Demo "$(track Aurora "$D/Aurora.mp4")" "$(track 'Fractal dive' "$D/Fractal dive.mp4")" "$(track 'Deep sea' "$D/Deep sea.mp4")" "$(track 'Neon drift' "$D/Neon drift.mp4")"
  # playlist files Reel can't read: one damaged, one nobody may open
  [[ -d "$W/unreadable" ]] && chmod -R u+rw "$W/unreadable"
  rm -rf "${W:?}/unreadable"; mkdir -p "$W/unreadable"
  print -rn -- '{"format":"reel-playlist","version":2,"name":"Alpha","tracks":[]}' > "$W/unreadable/Alpha.reel"
  print -rn -- 'not a playlist' > "$W/unreadable/Broken.reel"
  print -rn -- '{"format":"reel-playlist","version":2,"name":"Locked","tracks":[]}' > "$W/unreadable/Locked.reel"
  chmod 000 "$W/unreadable/Locked.reel"
  # a big folder (5,000 empty files with video names) and an empty playlists folder for it
  # (counted, not just looked for: macOS clears old files out of the temporary folder and leaves the folder)
  local have=("$W"/large/files/*.mp4(N))
  if (( ${#have} != 5000 )); then mkdir -p "$W/large/files"; (cd "$W/large/files" && for i in {1..5000}; do : > "clip $i.mp4"; done); fi
  rm -rf "${W:?}/large/lib"; mkdir -p "$W/large/lib"
  rm -rf "${W:?}/folder"; mkdir -p "$W/folder"
  for n in Alpha Beta; do
    print -r -- "{\"format\":\"reel-playlist\",\"version\":2,\"name\":\"$n\",\"tracks\":[{\"name\":\"Aurora\",\"source\":\"file://${D// /%20}/Aurora.mp4\",\"loop\":false,\"skip\":false}]}" > "$W/folder/$n.reel"
  done
}

PASS=0 FAILED=()
# scenario name, library, env (K=V, several separated by "|"), then the lines its output must contain (grep -E patterns;
# a pattern starting with "!" must NOT appear)
scenario() {
  local name=$1 lib=$2 envs=$3; shift 3
  (( ${#ONLY} )) && (( ! ${ONLY[(Ie)$name]} )) && return
  fresh
  local log="$W/logs/$name.log"
  printf "  %-10s " "$name"
  env REEL_LIBRARY="$lib" "${(@s:|:)envs}" "$W/ReelTest" > "$log" 2>&1
  local bad=()
  for p in "$@"; do
    if [[ $p == !* ]]; then grep -Eq -- "${p#!}" "$log" && bad+="unexpected: ${p#!}"
    else grep -Eq -- "$p" "$log" || bad+="missing: $p"; fi
  done
  if (( ${#bad} )); then print -P "%F{red}FAIL%f"; printf '      %s\n' $bad; echo "      (output: $log)"; FAILED+=$name
  else print -P "%F{green}pass%f"; (( PASS++ )); fi
}

print -P "\n%BScenarios%b"
scenario listparse "$W/demo.json" "REEL_LISTPARSE_TEST=1" \
  "remote live 'Cam' rtsp://cam.local/stream1" "'Example FM' http://radio.example:8000/stream" \
  "remote 'Cdn live' https://cdn.example/live/index.m3u8" "udp://@:1234 → true" "notalink → false" "UDP port 1234"
scenario level "$W/album.json" "REEL_LEVEL_TEST=$W" \
  "level −6 dB: player volume 0.501" "boost ×2.00, tap peak 0\.[1-9]" "\(×(1\.9|2\.0)" \
  "clamped to −24 dB" "Two languages −24 dB" 'limiter: 0.5 ×4 → \["1.000", "-1.000", "0.800"\]'
scenario loopaudio "$W/album.json" "REEL_LOOPAUDIO_TEST=1" "16 s: t=" "longest quiet stretch: [01] s"
scenario seekfail "$W/decoder.json" "REEL_SEEKFAIL_TEST=1" "playing yes, toast 'Can't jump there in this video'"
scenario hardware "$W/decoder.json" "REEL_HW_TEST=1" "engine: FFBackend, hardware decoding: true"
scenario subtitles "$W/subs.json" "REEL_SUBPREF_TEST=1" \
  '2\. MKV, first time: choices \["English", "French"\], showing: off' \
  '4\. back to the MKV: choices \["English", "French"\], showing: French' "No subtitles for this video"
scenario dropaste "$W/demo.json" "REEL_LOOSE_TEST=$W|REEL_DROP_FILES=$D/Golden hour.mp4:$D/Neon drift.mp4:$D/Deep sea.mp4" \
  "dropped on video → playing: LOOSE Golden hour, playlist unchanged: true" "added at the end: true" "offers Add: true"
scenario savefail "$W/folder" "REEL_SAVEFAIL_TEST=1" \
  "1\. folder read-only, renamed Alpha: Alpha\.reel .* reported: yes" "reported 1 time\(s\)" \
  "2\. folder writable again: Alpha renamed\.reel" "4\. fixed: Alpha renamed\.reel" "!\(0 bytes\)"
scenario gestures "$W/demo.json" "REEL_GESTURE_TEST=1|REEL_PLAY=first" \
  "quick drag: window move calls=1" "right-drag to 75%: t=4\.[4-9] of 6\.0" "wheel 3 notches up from 50%: vol=0\.65" \
  "click toggled play: true -> false"
scenario volume "$W/demo.json" "REEL_VOLUME_TEST=1|REEL_PLAY=first" \
  "old saved gain 0\.50 -> shows 87%, plays at gain 0\.5000" "playing at level 65%: player gain 0\.163" "10 notches down: level 15%"
scenario unreadable "$W/unreadable" "REEL_UNREADABLE_TEST=1" \
  "unreadable: \[\"Broken.reel\", \"Locked.reel\"\]" "toast: 'Couldn't read" \
  "after: .*Broken 2\.reel.*Broken\.reel \[14 bytes, mode 644\].*Locked 2\.reel.*Locked\.reel \[66 bytes, mode 0\]"
# FFmpeg's protocol whitelist: HLS over local HTTP, once with normal segments and once with file:// ones
mkdir -p "$W/www/hls"; cp "$E/hls/"* "$W/www/hls/"
sed "s|^seg|file://$E/hls/seg|" "$E/hls/good.m3u8" > "$W/www/hls/evil.m3u8"
PORT=8791
python3 -I -c 'import http.server,socketserver,sys,os
os.chdir(sys.argv[1])
class S(http.server.ThreadingHTTPServer):
    def server_bind(self): socketserver.TCPServer.server_bind(self); self.server_name, self.server_port = "127.0.0.1", self.server_address[1]
class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
S(("127.0.0.1", int(sys.argv[2])), H).serve_forever()' "$W/www" $PORT &
SERVER=$!
sleep 0.5
scenario whitelist "$W/demo.json" "REEL_WHITELIST_TEST=good=http://127.0.0.1:$PORT/hls/good.m3u8,evil=http://127.0.0.1:$PORT/hls/evil.m3u8" \
  "good: [1-9][0-9]* packets read" "evil: 0 packets read"
kill $SERVER 2>/dev/null
scenario access "$W/demo.json" "REEL_A11Y_TEST=1|REEL_PLAY=first" "controls without a name: 0" "Tab reaches: .*TrackTable" "MenuIconButton says"
scenario hoverfix "$W/demo.json" "REEL_HOVERFIX_TEST=1" "at launch → lostToUpdate" \
  "sheet says Switch hotkeys while hovering back on\? · buttons \[\"Leave Off\", \"Open Settings\"\]" \
  "after Leave Off → setting off, menu unticked, hook stopped, toast 'Hotkeys while hovering: off'"
scenario letterbox "$W/bars.json" "REEL_LETTERBOX_TEST=1" \
  "1\. .*shows x 0\.000–1\.000 y 0\.12[78]–0\.87[2-4], window 2\.3[89]:1, .*remembered \[0\.0, 0\.12[78]+, 1\.0, 0\.74[0-9]+\], macOS's player" \
  "2\. .*shows x 0\.125–0\.875 y 0\.000–1\.000, window 1\.33:1, .*Reel's decoder" \
  "3\. .*y 0\.12[78]–0\.87[2-4], window 2\.3[89]:1" "4\. .*shows x 0\.000–1\.000 y 0\.000–1\.000, window 1\.78:1, .*remembered none" \
  "5\. .*y 0\.000–1\.000, window 1\.78:1, .*remembered none" "6\. .*y 0\.12[78]–0\.87[2-4], window 2\.3[89]:1" \
  "7\. .*y 0\.000–1\.000, window 1\.78:1, .*toast 'Black bars: shown'" "8\. .*y 0\.12[78]–0\.87[2-4], window 2\.3[89]:1, .*toast 'Black bars: cut'"
scenario large "$W/large/lib" "REEL_LARGE_TEST=$W/large/files" "→ 10000 tracks" "→ 20000 tracks" "all within limits" "!TOO SLOW"
scenario stress "$W/decoder.json" "REEL_STRESS_TEST=1" "stress: 120 actions"
if (( ONLINE )); then   # real posts: one with a picture and a 30-second video (played), a short video, and X's short link to it
  scenario xposts "$W/demo.json" "REEL_X_TEST=twitter.com/oshtru/status/1577855540407197696 https://x.com/CaptainAmerica/status/719944021058060289 https://t.co/GpgYi9xMJI" \
    "x: 3 track\(s\) from 3 link\(s\)" "X · @CaptainAmerica · 719944021058060289\|0\|CaptainAmerica · 3\.2 s" \
    "X · @oshtru · 1577855540407197696\|0\|oshtru · 30\.0 s · https://x.com/oshtru/status/1577855540407197696" \
    "x: playing “gm .* at [0-9]\.[0-9] s, 720×900, macOS's player" "!at 0\.0 s"
fi

if (( TSAN )); then
  print -P "\n%BThread Sanitizer%b (stress scenario)"
  REEL_TESTING=1 swift build -c debug --sanitize=thread --build-path .build/testing-tsan 2>&1 | tail -1 | sed 's/^/  /'
  fresh
  TSAN_OPTIONS=halt_on_error=0 REEL_LIBRARY="$W/decoder.json" REEL_STRESS_TEST=1 .build/testing-tsan/debug/Reel > "$W/logs/tsan.log" 2>&1
  n=$(grep -c "WARNING: ThreadSanitizer" "$W/logs/tsan.log")
  if [[ $n == 0 ]] && grep -q "stress: 120 actions" "$W/logs/tsan.log"; then print -P "  %F{green}no data races%f"; (( PASS++ ))
  else print -P "  %F{red}$n data race report(s)%f (output: $W/logs/tsan.log)"; FAILED+=tsan; fi
fi

defaults delete ReelTest >/dev/null 2>&1
[[ -d "$W/unreadable" ]] && chmod -R u+rw "$W/unreadable"
echo
if [[ $UNIT != 0 ]]; then FAILED=(unit-tests $FAILED); fi
if (( ${#FAILED} )); then print -P "%F{red}%B${#FAILED} failed:%b $FAILED%f ($PASS passed)"; exit 1; fi
print -P "%F{green}%BAll $PASS scenarios passed%b%f, and the unit tests."
