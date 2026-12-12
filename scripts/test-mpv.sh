#!/bin/zsh
# Tests reel-mpv (Reel for Linux and Windows) on this Mac with a real mpv: the backend commands its script uses,
# then mpv itself, driven through a control socket — Reel's keys, the playlist panel, paste, drop, switching
# playlists, and reopening where you left off. Uses its own test playlists, never yours. About 30 seconds.
#
#   scripts/test-mpv.sh            needs mpv (brew install mpv) and Homebrew's ffmpeg for the test clips
#
# An mpv window opens at the bottom right while it runs (muted).
setopt null_glob
cd "$(dirname "$0")/.."
command -v mpv >/dev/null || { echo "mpv isn't installed (brew install mpv)"; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg isn't installed (brew install ffmpeg)"; exit 1; }

W="${TMPDIR:-/tmp}/reel-mpv-tests"
rm -rf "$W"; mkdir -p "$W/clips"
REEL_TESTING=1 swift build -c release --build-path .build/testing --product reel-mpv 2>&1 | tail -1
B=$PWD/.build/testing/release/reel-mpv
for n in alpha bravo charlie; do
  ffmpeg -loglevel error -y -f lavfi -i testsrc=size=320x180:rate=30:duration=30 -f lavfi -i anullsrc=r=44100:cl=stereo -t 30 -c:v libx264 -c:a aac "$W/clips/$n.mp4"
done
# a 16:9 picture stored in a 4:3 frame: black bars above and below, part of the picture
ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=320x180:rate=30:duration=20 -f lavfi -i anullsrc=r=44100:cl=stereo -t 20 -vf "pad=320:240:0:30:black" -c:v libx264 -c:a aac "$W/clips/letterbox.mp4"
ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=320x180:rate=10:duration=700 -f lavfi -i anullsrc=r=44100:cl=stereo -t 700 -c:v libx264 -b:v 50k -c:a aac "$W/clips/long.mp4"

export REEL_LIBRARY=$W/lib REEL_STATE=$W/state.json
export REEL_MPV_EXTRA="--input-ipc-server=$W/mpv.sock
--msg-level=all=warn,reel=info
--mute=yes"
FAILS=0
check() {   # name, got, want
  if [[ "$2" == "$3" ]]; then print -P "  %F{green}✓%f $1"; else print -P "  %F{red}✗%f $1: got “$2”, want “$3”"; FAILS=$((FAILS + 1)); fi
}
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
# mpv's control socket: each argument is a JSON command, or sleep:SECONDS; prints each reply's data
ctl() {
  python3 - "$W/mpv.sock" "$@" <<'EOF'
import json, socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.settimeout(5); buf = b""
for i, a in enumerate(sys.argv[2:]):
    if a.startswith("sleep:"): time.sleep(float(a[6:])); continue
    s.sendall(json.dumps({"command": json.loads(a), "request_id": i}).encode() + b"\n")
    while True:
        while b"\n" not in buf: buf += s.recv(65536)
        line, buf = buf.split(b"\n", 1); m = json.loads(line)
        if m.get("request_id") == i:
            d = m.get("data")
            if d is not None: print(d if isinstance(d, str) else json.dumps(d))
            break
EOF
}
start() { rm -f "$W/mpv.sock"; ("$B" "$@" > "$W/mpv.log" 2>&1 &); for i in {1..50}; do [[ -S $W/mpv.sock ]] && break; sleep 0.1; done; sleep 1; }
state() { ctl '["script-message-to","reel","reel-state"]' sleep:0.3; grep REEL-STATE "$W/mpv.log" | tail -1 | sed 's/.*REEL-STATE //'; }
titles() { "$B" --json playlist "$P" | json '" | ".join(t["title"] for t in d["tracks"])'; }

print -P "%BBackend%b"
P=$("$B" --json playlists | json 'd["playlists"][0]["id"]')
check "the first playlist keeps its id between runs" "$("$B" --json playlists | json 'd["playlists"][0]["id"]')" "$P"
"$B" --json add "$P" -1 "$W/clips/alpha.mp4
$W/clips/bravo.mp4" >/dev/null
"$B" --json add "$P" 1 "$W/clips/charlie.mp4" >/dev/null
"$B" --json add "$P" -1 "$W/clips/long.mp4" >/dev/null
check "add, in order and at a position" "$(titles)" "alpha | charlie | bravo | long"
id() { "$B" --json playlist "$P" | json "{t['title']: t['id'] for t in d['tracks']}['$1']"; }
A=$(id alpha); L=$(id long)
"$B" --json edit "{\"op\":\"loop\",\"track\":\"$A\",\"value\":true}" >/dev/null
"$B" --json edit "{\"op\":\"level\",\"track\":\"$A\",\"level\":-6}" >/dev/null
"$B" --json edit "{\"op\":\"rename-track\",\"track\":\"$A\",\"name\":\"Alpha\"}" >/dev/null
check "loop, level and name saved" "$("$B" --json playlist "$P" | json 'd["tracks"][0]["title"], d["tracks"][0]["loop"], d["tracks"][0]["level"]')" "Alpha True -6"
LS=$("$B" --json playlist "$P" | json 'd["tracks"][3]["source"]')
"$B" --json record "{\"playlist\":\"$P\",\"track\":\"$L\",\"source\":\"$LS\",\"time\":123.4,\"duration\":700}" >/dev/null
check "a long video's place and length" "$("$B" --json playlist "$P" | json 'd["tracks"][3]["resume"], d["tracks"][3]["duration"]')" "123.4 700"
"$B" --json edit '{"op":"new-playlist","name":"Second"}' >/dev/null
check "new playlist" "$("$B" --json playlists | json '[p["name"] for p in d["playlists"]]')" "['Playlist 1', 'Second']"

print -P "\n%Bmpv%b"
start
check "reopens where you left off, paused" "$(ctl '["get_property","media-title"]' '["get_property","time-pos"]' '["get_property","pause"]' | tr '\n' ' ')" "long 123.4 true "
ctl '["keypress","SPACE"]' '["keypress","RIGHT"]' sleep:0.5 >/dev/null
pos=$(ctl '["get_property","pause"]' '["get_property","time-pos"]' | tr '\n' ' ')
# exactly 10 s on from 123.4, plus the moment it kept playing before this read
check "Space plays, → skips exactly 10 s" "$(python3 -c "p, t = '$pos'.split(); print(p, 133.4 <= float(t) < 135)")" "false True"
ctl '["keypress","Ctrl+RIGHT"]' sleep:1 >/dev/null
check "Ctrl+→ next track, round to the first" "$(ctl '["get_property","media-title"]')" "Alpha"
check "its own volume and loop" "$(ctl '["get_property","af"]' '["get_property","loop-file"]' | tr '\n' ' ')" '[{"name": "lavfi", "enabled": true, "params": {"graph": "volume=-6.00dB"}}] inf '
ctl '["keypress","DOWN"]' sleep:1 >/dev/null
check "↓ next track" "$(ctl '["get_property","media-title"]')" "charlie"
ctl '["keypress","l"]' sleep:0.5 >/dev/null
check "L loops it, and it's saved" "$("$B" --json playlist "$P" | json 'd["tracks"][1]["loop"]')" "True"
ctl '["keypress","]"]' sleep:0.3 >/dev/null; check "] faster" "$(ctl '["get_property","speed"]')" "1.25"
ctl '["keypress","="]' sleep:0.3 >/dev/null; check "= normal speed" "$(ctl '["get_property","speed"]')" "1.0"
ctl '["keypress","TAB"]' '["keypress","Shift+DOWN"]' sleep:0.8 >/dev/null
check "panel: Shift+↓ moves the track, and it's saved" "$(titles)" "Alpha | bravo | charlie | long"
ctl '["keypress","UP"]' '["keypress","DEL"]' sleep:0.8 >/dev/null
check "panel: Del removes, and it's saved" "$(titles)" "Alpha | charlie | long"
printf '%s' "$W/clips/bravo.mp4" | pbcopy
ctl '["keypress","Ctrl+v"]' sleep:1.5 >/dev/null
check "Ctrl+V pastes into the playlist" "$(titles)" "Alpha | charlie | long | bravo"
ctl "[\"loadfile\",\"$W/clips/alpha.mp4\",\"append\"]" sleep:1.5 >/dev/null
check "a drop is read by Reel and saved" "$(titles)" "Alpha | charlie | long | bravo | alpha"
check "mpv's list matches" "$(ctl '["get_property","playlist-count"]')" "5"
ctl '["keypress","Ctrl+DOWN"]' sleep:1.2 >/dev/null
check "Ctrl+↓ next playlist" "$(state | sed 's/ tracks=.*//')" "playlist=Second"
ctl '["keypress","Ctrl+UP"]' sleep:1.2 >/dev/null
check "Ctrl+↑ back" "$(state | sed 's/ shuffled=.*//')" "playlist=Playlist 1 tracks=*Alpha | charlie | long | bravo | alpha"
ctl '["keypress","ESC"]' '["keypress","Ctrl+RIGHT"]' '["keypress","Ctrl+RIGHT"]' sleep:1.2 '["seek",300,"absolute"]' sleep:0.5 '["keypress","q"]' >/dev/null 2>&1; sleep 1.5
check "quitting saves the spot" "$(json 'round(d["resume"]["time"])' < "$W/state.json")" "300"
start
check "and reopens there" "$(ctl '["get_property","media-title"]' '["get_property","time-pos"]' | tr '\n' ' ' | sed -E 's/ ([0-9]+)\.[0-9]+ / \1 /')" "long 300 "
ctl '["keypress","q"]' >/dev/null 2>&1; sleep 1

print -P "\n%BPlaylist tools%b"
# types text into mpv's prompt (mp.input), a key at a time
typekeys() { local a=(); for ((i = 1; i <= ${#1}; i++)); do c=${1[i]}; [[ $c == " " ]] && c=SPACE; a+=("[\"keypress\",\"$c\"]"); done; ctl "${a[@]}" >/dev/null; }
count() { ctl '["get_property","playlist-count"]'; }
start
ctl '["keypress","TAB"]' '["keypress","UP"]' '["keypress","UP"]' '["keypress","k"]' sleep:0.8 >/dev/null
check "K skips the selected track, and it's saved" "$("$B" --json playlist "$P" | json 'd["tracks"][0]["skip"]') $(count)" "True 4"
ctl '["keypress","k"]' sleep:0.8 >/dev/null
check "K again plays it in turn again" "$("$B" --json playlist "$P" | json 'd["tracks"][0]["skip"]') $(count)" "False 5"
ctl '["keypress","ESC"]' '["keypress","Ctrl+Alt+UP"]' '["keypress","Ctrl+Alt+UP"]' sleep:0.8 >/dev/null
check "Ctrl+Alt+↑ turns this track up, and it's saved" "$("$B" --json playlist "$P" | json 'd["tracks"][2]["level"]') $(ctl '["get_property","af"]' | json 'd[0]["params"]["graph"]')" "2 volume=2.00dB"
ctl '["keypress","Ctrl+Alt+0"]' sleep:0.8 >/dev/null
check "Ctrl+Alt+0 puts it back" "$("$B" --json playlist "$P" | json 'd["tracks"][2]["level"]') $(ctl '["get_property","af"]')" "0 []"
ctl '["keypress","TAB"]' '["keypress","UP"]' '["keypress","UP"]' '["keypress","DEL"]' sleep:0.8 >/dev/null
check "(removed one)" "$(titles)" "charlie | long | bravo | alpha"
ctl '["keypress","Ctrl+z"]' sleep:1 >/dev/null
check "Ctrl+Z brings it back, still playing" "$(titles) $(count) $(ctl '["get_property","media-title"]')" "Alpha | charlie | long | bravo | alpha 5 long"
ctl '["keypress","Ctrl+S"]' sleep:0.5 '["keypress","ENTER"]' sleep:1 >/dev/null
check "Ctrl+Shift+S sorts (by title)" "$(titles | tr 'A-Z' 'a-z') $(count) $(ctl '["get_property","media-title"]')" "alpha | alpha | bravo | charlie | long 5 long"
ctl '["keypress","Ctrl+z"]' sleep:1 >/dev/null
check "and Ctrl+Z undoes the sort" "$(titles)" "Alpha | charlie | long | bravo | alpha"
ctl '["keypress","Ctrl+f"]' sleep:0.4 >/dev/null; typekeys "char"; sleep 0.3
check "Ctrl+F shows only matches" "$(state | sed 's/.*panel=//')" "true view=tracks shown=1"
ctl '["keypress","ENTER"]' sleep:1 >/dev/null
check "Return plays the first match" "$(ctl '["get_property","media-title"]')" "charlie"
ctl '["keypress","Shift+TAB"]' sleep:0.5 >/dev/null
check "Shift+Tab shows your playlists" "$(state | sed 's/.*view=//; s/ shown.*//')" "playlists"
ctl '["keypress","DOWN"]' '["keypress","ENTER"]' sleep:1.2 >/dev/null
check "Return opens one" "$(state | sed 's/ tracks=.*//; s/.*playlist=/playlist=/') $(state | sed 's/.*view=//; s/ shown.*//')" "playlist=Second tracks"
ctl '["keypress","Ctrl+O"]' sleep:0.4 >/dev/null; typekeys "$W/clips/alpha.mp4"; ctl '["keypress","ENTER"]' sleep:1.5 >/dev/null
check "Ctrl+Shift+O opens a typed link or path, into the playlist" "$("$B" --json playlist "$(state >/dev/null; "$B" --json playlists | json '[p["id"] for p in d["playlists"] if p["name"] == "Second"][0]')" | json '[t["title"] for t in d["tracks"]]')" "['alpha']"
# right-drag: a sideways drag to the middle of the window seeks to the middle of the video; up turns it up
ctl '["mouse",40,100]' '["keydown","MBTN_RIGHT"]' '["mouse",120,100]' sleep:0.2 '["mouse",160,100]' sleep:0.3 '["keyup","MBTN_RIGHT"]' sleep:0.5 >/dev/null
mid=$(ctl '["get_property","osd-dimensions/w"]' '["get_property","percent-pos"]' | tr '\n' ' ')
check "right-drag sideways seeks (the window is the bar)" "$(python3 -c "w, p = map(float, '$mid'.split()); print(abs(p - 100 * 160 / w) < 2)")" "True"
ctl '["set_property","volume",50]' '["mouse",100,100]' '["keydown","MBTN_RIGHT"]' '["mouse",100,80]' sleep:0.2 '["mouse",100,60]' sleep:0.3 '["keyup","MBTN_RIGHT"]' sleep:0.3 >/dev/null
check "right-drag up turns it up" "$(ctl '["get_property","volume"]')" "70.0"
ctl '["set_property","volume",55]' '["keypress","s"]' sleep:1.6 >/dev/null
check "volume and shuffle remembered" "$(json 'd["volume"], d["shuffle"]' < "$W/state.json")" "55 True"
ctl '["keypress","q"]' >/dev/null 2>&1; sleep 1
start
check "and back as you left them" "$(ctl '["get_property","volume"]') $(state | sed 's/.*shuffled=//; s/ panel.*//')" "55.0 true"
ctl '["keypress","s"]' '["set_property","volume",100]' sleep:1.6 '["keypress","q"]' >/dev/null 2>&1; sleep 1
"$B" --json edit "{\"op\":\"export\",\"path\":\"$W/shared\",\"playlist\":\"$P\"}" >/dev/null
check "export writes a .reel to share" "$(json 'd["name"], len(d["tracks"]), "id" in d' < "$W/shared.reel")" "Playlist 1 5 False"
check "export suggests a free name" "$("$B" --json edit '{"op":"export-path","name":"a/b"}' | json 'd["path"].endswith("a-b.reel")')" "True"

print -P "\n%BBlack bars%b"
S2=$("$B" --json playlists | json '[p["id"] for p in d["playlists"] if p["name"] == "Second"][0]')
"$B" --json add "$S2" 0 "$W/clips/letterbox.mp4" >/dev/null
start --playlist Second
ctl sleep:4 >/dev/null
win=$(ctl '["get_property","osd-dimensions/w"]' '["get_property","osd-dimensions/h"]' | tr '\n' ' ')
check "bars in the picture are cut, the window takes its shape" "$(ctl '["get_property","video-crop"]') $(python3 -c "w, h = map(int, '$win'.split()); print(abs(w / h - 16 / 9) < 0.03)")" "320x180+0+30 True"
check "and the track remembers them" "$("$B" --json playlist "$S2" | json 'd["tracks"][0]["crop"]')" "[0, 0.125, 1, 0.75]"
ctl '["keypress","Ctrl+B"]' sleep:0.8 >/dev/null
check "Ctrl+Shift+B shows them again, remembered" "$(ctl '["get_property","video-crop"]')|$(json 'd["cutBars"]' < "$W/state.json")" "|False"
ctl '["keypress","Ctrl+B"]' sleep:2.5 >/dev/null
check "and cuts them again" "$(ctl '["get_property","video-crop"]') $(json 'd["cutBars"]' < "$W/state.json")" "320x180+0+30 True"
ctl '["keypress","q"]' >/dev/null 2>&1; sleep 1

print -P "\n%BOpening files while Reel is open%b"
start --playlist Second
open=$(python3 -c "import json, sys; print(json.dumps(json.dumps(sys.argv[1:])))" "$W/clips/charlie.mp4" "$W/clips/bravo.mp4")
ctl "[\"script-message-to\",\"reel\",\"open\",$open]" sleep:0.1 >/dev/null
open=$(python3 -c "import json, sys; print(json.dumps(json.dumps(sys.argv[1:])))" "$W/clips/alpha.mp4")
ctl "[\"script-message-to\",\"reel\",\"open\",$open]" sleep:2 >/dev/null
check "files handed over close together play as one list of their own" \
  "$(ctl '["script-message-to","reel","reel-state"]' sleep:0.5 >/dev/null; grep REEL-STATE "$W/mpv.log" | tail -1 | grep -o 'playlist=[^ ]*') $(ctl '["get_property","playlist-count"]') $(ctl '["get_property","filename"]')" \
  "playlist=- 3 charlie.mp4"
ctl '["keypress","q"]' >/dev/null 2>&1; sleep 1

print -P "\n%BUpdates%b"
if swift scripts/release-signing.swift public >/dev/null 2>&1; then
  U="$W/upd"; rm -rf "$U"; mkdir -p "$U/current"
  arch=$([[ $(uname -m) == arm64 ]] && echo aarch64 || echo x86_64)
  new="$U/Reel-linux-$arch.AppImage"
  printf '#!/bin/sh\necho "new $*" > "%s/relaunched"\n' "$U" > "$new"; chmod +x "$new"
  swift scripts/release-signing.swift sign "$new" >/dev/null
  port=8791
  printf '{"tag_name":"v99.1.1","html_url":"https://example.invalid/r","assets":[{"name":"Reel-linux-%s.AppImage","browser_download_url":"http://127.0.0.1:%s/Reel-linux-%s.AppImage"},{"name":"Reel-linux-%s.AppImage.sig","browser_download_url":"http://127.0.0.1:%s/Reel-linux-%s.AppImage.sig"}]}' $arch $port $arch $arch $port $arch > "$U/latest.json"
  (cd "$U" && python3 -m http.server $port --bind 127.0.0.1 >/dev/null 2>&1 &); sleep 1
  echo old > "$U/current/Reel.AppImage"; chmod +x "$U/current/Reel.AppImage"
  export REEL_VERSION=26.1.1 REEL_UPDATE_URL="http://127.0.0.1:$port/latest.json" REEL_UPDATE_APPIMAGE="$U/current/Reel.AppImage"
  check "a newer release is found" "$("$B" --json update-check now | json 'd["tag"] + " " + d["kind"]')" "v99.1.1 install"
  check "the same version isn't offered" "$(REEL_VERSION=99.1.1 "$B" --json update-check now | json 'd.get("tag")')" "None"
  cp "$new.sig" "$U/good.sig"; echo "AAAA$(cat "$new.sig" | cut -c5-)" > "$new.sig"
  check "a download that isn't signed by Reel's key is refused" "$("$B" --json update-install | json 'd.get("error", "")[:40]') $(cat "$U/current/Reel.AppImage")" "the download isn't signed with Reel's re old"
  cp "$U/good.sig" "$new.sig"
  start --playlist Second
  ctl '["keypress","Ctrl+u"]' sleep:2 '["keypress","Ctrl+u"]' sleep:4 >/dev/null 2>&1
  check "Ctrl+U installs it and Reel opens again" "$(head -c 30 "$U/current/Reel.AppImage" | head -1) | $(cat "$U/relaunched" 2>/dev/null)" "#!/bin/sh | new "
  unset REEL_VERSION REEL_UPDATE_URL REEL_UPDATE_APPIMAGE
  pkill -f "http.server $port" 2>/dev/null
else
  print "  (skipped: this Mac doesn't have Reel's release key)"
fi

print -P "\n%BOpened on their own%b"
before=$(md5 -q "$W/lib/Playlist 1.reel")
start "$W/clips/bravo.mp4" "$W/clips/charlie.mp4"
printf '%s' "$W/clips/alpha.mp4" | pbcopy
ctl '["keypress","Ctrl+v"]' sleep:1.5 >/dev/null
check "play through once, pasting adds to this run only" "$(ctl '["get_property","loop-playlist"]'; state | sed 's/ shuffled=.*//')" "false
playlist=- tracks=*bravo | charlie | alpha"
ctl '["keypress","q"]' >/dev/null 2>&1; sleep 1
check "your playlists untouched" "$(md5 -q "$W/lib/Playlist 1.reel")" "$before"
start "$W/clips/bravo.mp4" "$W/clips/charlie.mp4"
ctl '["keypress","Ctrl+s"]' sleep:0.4 >/dev/null; typekeys "Kept"; ctl '["keypress","ENTER"]' sleep:1.2 >/dev/null
check "Ctrl+S keeps them as a playlist" "$(state | sed 's/ shuffled=.*//') $(ctl '["get_property","loop-playlist"]')" "playlist=Kept tracks=*bravo | charlie inf"
check "(saved with your playlists)" "$("$B" --json playlists | json '[(p["name"], p["count"]) for p in d["playlists"] if p["name"] == "Kept"]')" "[('Kept', 2)]"
ctl '["keypress","q"]' >/dev/null 2>&1; sleep 1

echo
[[ $FAILS == 0 ]] && print -P "%F{green}all reel-mpv checks pass%f" || { print -P "%F{red}$FAILS failed%f (mpv's log: $W/mpv.log)"; exit 1; }
