#!/bin/zsh
# Makes the short clips Reel's tests play, from FFmpeg's built-in generators (no real videos involved).
#   scripts/make-test-media.sh <folder>        (skips clips that are already there)
# <folder>/demo:   Aurora, Deep sea, Fractal dive, Golden hour, Neon drift — 6 s, 1280×720, H.264 + AAC (.mp4)
# <folder>/extras: Two languages.mkv (two audio tracks, English + French subtitles), HEVC 1080p.mkv,
#                  alpha.webm (transparent VP9), Sidecar.mp4 + Sidecar.srt, Long lecture.mp4 (12 min, tiny),
#                  hls/ (a short HLS copy of Aurora), 4K.mp4 (8 s, 3840×2160 H.264),
#                  Letterboxed.mp4, Pillarboxed.mkv, Bars then full.mp4 (black bars in the picture)
# Needs an ffmpeg with libx264, libx265 and libvpx (Homebrew's: brew install ffmpeg).
set -e
OUT=${1:?usage: make-test-media.sh <folder>}
F=$(command -v ffmpeg || echo /opt/homebrew/bin/ffmpeg)
mkdir -p "$OUT/demo" "$OUT/extras"
run() { "$F" -hide_banner -loglevel error -y "$@"; }
H264=(-c:v libx264 -preset veryfast -pix_fmt yuv420p -g 30)
AAC=(-c:a aac -b:a 128k)

clip() {   # name, video source, tone frequency
  [[ -f "$OUT/demo/$1.mp4" ]] && return
  run -f lavfi -i "$2" -f lavfi -i "sine=frequency=$3:sample_rate=48000" -t 6 $H264 $AAC -shortest "$OUT/demo/$1.mp4"
}
clip "Aurora"       "gradients=s=1280x720:c0=0x0b1d4a:c1=0x14b89b:speed=0.03:r=30" 330
clip "Deep sea"     "gradients=s=1280x720:c0=0x001a33:c1=0x3fb6e0:speed=0.02:r=30" 220
clip "Fractal dive" "mandelbrot=s=1280x720:r=30" 440
clip "Golden hour"  "gradients=s=1280x720:c0=0xff9a3c:c1=0x2b1650:speed=0.025:r=30" 520
clip "Neon drift"   "gradients=s=1280x720:c0=0x00e5ff:c1=0xff2bd6:speed=0.04:r=30" 600

E="$OUT/extras"
[[ -f "$E/Two languages.mkv" ]] || {
  printf '1\n00:00:00,500 --> 00:00:05,000\nHello from the English track\n' > "$E/en.srt"
  printf '1\n00:00:00,500 --> 00:00:05,000\nBonjour depuis la piste française\n' > "$E/fr.srt"
  run -f lavfi -i "testsrc2=s=1280x720:r=30" -f lavfi -i "sine=frequency=300:sample_rate=48000" \
      -f lavfi -i "sine=frequency=700:sample_rate=48000" -i "$E/en.srt" -i "$E/fr.srt" -t 6 \
      -map 0:v -map 1:a -map 2:a -map 3 -map 4 $H264 $AAC -c:s srt \
      -metadata:s:a:0 language=eng -metadata:s:a:0 title=English -metadata:s:a:1 language=fra -metadata:s:a:1 title=French \
      -metadata:s:s:0 language=eng -metadata:s:s:1 language=fra -shortest "$E/Two languages.mkv"
}
[[ -f "$E/HEVC 1080p.mkv" ]] || run -f lavfi -i "smptehdbars=s=1920x1080:r=30" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
      -t 6 -c:v libx265 -preset ultrafast -x265-params log-level=error -pix_fmt yuv420p $AAC -shortest "$E/HEVC 1080p.mkv"
[[ -f "$E/alpha.webm" ]] || run -f lavfi -i "color=c=0x14b89b@0.0:s=640x360:r=30,format=yuva420p,geq=lum='p(X,Y)':a='if(lt(hypot(X-320-120*sin(T*2),Y-180),110),255,0)':cb='p(X,Y)':cr='p(X,Y)'" \
      -t 6 -c:v libvpx-vp9 -pix_fmt yuva420p -auto-alt-ref 0 -b:v 1M -metadata:s:v:0 alpha_mode=1 "$E/alpha.webm"
[[ -f "$E/Sidecar.mp4" ]] || {
  run -f lavfi -i "testsrc=s=1280x720:r=30" -f lavfi -i "sine=frequency=500:sample_rate=48000" -t 6 $H264 $AAC -shortest "$E/Sidecar.mp4"
  printf '1\n00:00:00,500 --> 00:00:05,500\nA subtitle file next to the video\n' > "$E/Sidecar.srt"
}
[[ -f "$E/Long lecture.mp4" ]] || run -f lavfi -i "color=c=0x22123b:s=320x180:r=5" -f lavfi -i "sine=frequency=200:sample_rate=22050" \
      -t 720 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 50 -c:a aac -b:a 32k -shortest "$E/Long lecture.mp4"
[[ -f "$E/4K.mp4" ]] || run -f lavfi -i "testsrc2=s=3840x2160:r=30" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
      -t 8 $H264 -b:v 25M $AAC -shortest "$E/4K.mp4"      # (for scripts/benchmark.sh)
# Black bars in the picture: a wide film in a 16:9 frame (macOS's player), a 4:3 one with bars down the sides
# (.mkv: Reel's decoder), and one whose bars go away half-way through
[[ -f "$E/Letterboxed.mp4" ]] || run -f lavfi -i "testsrc2=s=1280x536:r=30,pad=1280:720:0:92:black" -f lavfi -i "sine=frequency=350:sample_rate=48000" \
      -t 8 $H264 $AAC -shortest "$E/Letterboxed.mp4"
[[ -f "$E/Pillarboxed.mkv" ]] || run -f lavfi -i "testsrc2=s=960x720:r=30,pad=1280:720:160:0:black" -f lavfi -i "sine=frequency=450:sample_rate=48000" \
      -t 8 $H264 $AAC -shortest "$E/Pillarboxed.mkv"
[[ -f "$E/Bars then full.mp4" ]] || run -f lavfi -i "testsrc2=s=1280x720:r=30,drawbox=x=0:y=0:w=1280:h=92:color=black:t=fill:enable='lt(t,5)',drawbox=x=0:y=628:w=1280:h=92:color=black:t=fill:enable='lt(t,5)'" \
      -f lavfi -i "sine=frequency=550:sample_rate=48000" -t 10 $H264 $AAC -shortest "$E/Bars then full.mp4"
[[ -f "$E/hls/good.m3u8" ]] || {   # a short HLS copy of a clip (scripts/test.sh serves it over local HTTP)
  mkdir -p "$E/hls"
  run -i "$OUT/demo/Aurora.mp4" -c copy -f hls -hls_time 2 -hls_list_size 0 -hls_segment_filename "$E/hls/seg%d.ts" "$E/hls/good.m3u8"
}
echo "test media in $OUT: $(ls "$OUT/demo" | wc -l | tr -d ' ') demo clips, $(ls "$E" | wc -l | tr -d ' ') extras"
