# Reel benchmarks

How hard Reel works while it plays, measured by `scripts/benchmark.sh` on 2026-12-08:
Macmini9,1, Apple M1, macOS 27.2.1, Reel at
`2f25213`. Each clip loops in a small window with the sound off; numbers are averages
over 15 seconds after 5 seconds to settle. CPU is the share of one core (100% = one core busy); energy impact
is the figure Activity Monitor shows (lower is better; it's what macOS uses for battery estimates).

| Playing | How | CPU % | Peak memory (MB) | Energy impact |
|---|---|---|---|---|
| Nothing playing | — | 1 | 77 | 0.0 |
| 720p H.264 | macOS's player | 2 | 88 | 2.6 |
| 4K H.264 (25 Mbit/s) | macOS's player | 4 | 150 | 3.5 |
| 1080p HEVC (.mkv) | Reel's decoder, media engine | 4 | 133 | 4.6 |
| Transparent VP9 (.webm) | Reel's decoder, software (libvpx) | 4 | 124 | 5.0 |
| H.264 + 2 audio tracks (.mkv) | Reel's decoder, media engine | 5 | 114 | 4.4 |

**Memory over a long loop:** 1080p HEVC looping in Reel's decoder used 135 MB after 10 seconds and 99 MB
after 2 minutes.

Run it again after changes to playback: `scripts/benchmark.sh` (it overwrites this file).
