#!/bin/zsh
# Builds reel-mpv (Reel for Linux, playing through mpv) on this Mac, for 64-bit Intel/AMD and ARM Linux.
# The binaries are static: they run on any Linux distribution with nothing else installed except mpv itself.
#
# Needs two things from swift.org, once (Apple's own Swift can't build for Linux):
#   - the Swift toolchain matching Apple's version, installed for this user:
#       installer -pkg swift-<version>-RELEASE-osx.pkg -target CurrentUserHomeDirectory
#   - the matching static Linux SDK:
#       swift sdk install <static-linux artifactbundle URL> --checksum <checksum>
# (both listed at https://www.swift.org/install/macos/)
#
# Output: dist/linux/reel-mpv-x86_64 and dist/linux/reel-mpv-aarch64
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(swift --version 2>&1 | sed -n 's/.*Swift version \([0-9.]*\).*/\1/p' | head -1)
toolchain="$HOME/Library/Developer/Toolchains/swift-$version-RELEASE.xctoolchain"
[[ -x "$toolchain/usr/bin/swift" ]] || { echo "Needs swift.org's Swift $version toolchain in $toolchain (see the top of this script)."; exit 1; }
swift="$toolchain/usr/bin/swift"
sdk=$(swift sdk list 2>/dev/null | grep "^swift-$version-RELEASE_static-linux" | head -1)
[[ -n "$sdk" ]] || { echo "Needs Swift $version's static Linux SDK (see the top of this script)."; exit 1; }

mkdir -p dist/linux
for arch in x86_64 aarch64; do
  echo "Building reel-mpv for $arch Linux…"
  "$swift" build -c release --swift-sdk "$arch-swift-linux-musl" --product reel-mpv --build-path .build/linux \
    -Xswiftc -gnone -Xlinker -s 2>&1 | grep -E "error|warning:|Build complete" || true
  built=$("$swift" build -c release --swift-sdk "$arch-swift-linux-musl" --product reel-mpv --build-path .build/linux --show-bin-path)/reel-mpv
  [[ -x "$built" ]] || { echo "Build for $arch failed."; exit 1; }
  cp "$built" "dist/linux/reel-mpv-$arch"
done
ls -lh dist/linux
