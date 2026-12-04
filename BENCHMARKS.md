# Reel benchmarks

How hard Reel works while it plays, measured by `scripts/benchmark.sh` on 2026-12-04:
Macmini9,1, Apple M1, macOS 27.2.1, Reel at
`08c2392`. Each clip loops in a small window with the sound off; numbers are averages
over 15 seconds after 5 seconds to settle. CPU is the share of one core (100% = one core busy); energy impact
is the figure Activity Monitor shows (lower is better; it's what macOS uses for battery estimates).

| Playing | How | CPU % | Peak memory (MB) | Energy impact |
|---|---|---|---|---|
| Nothing playing | — | 0 | 95 | 0.0 |
| 720p H.264 | macOS's player | 1 | 111 | 0.0 |
| 4K H.264 (25 Mbit/s) | macOS's player | 4 | 112 | 2.6 |
| 1080p HEVC (.mkv) | Reel's decoder, media engine | 5 | 110 | 5.2 |
| Transparent VP9 (.webm) | Reel's decoder, software (libvpx) | 6 | 119 | 6.4 |
| H.264 + 2 audio tracks (.mkv) | Reel's decoder, media engine | 5 | 97 | 4.7 |

**Memory over a long loop:** 1080p HEVC looping in Reel's decoder used 117 MB after 10 seconds and 118 MB
after 2 minutes.

Run it again after changes to playback: `scripts/benchmark.sh` (it overwrites this file).
