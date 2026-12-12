// swift-tools-version:5.9
import PackageDescription
import Foundation

// FFmpeg's decoding libraries (in-app decoder) — built by scripts/build-ffmpeg-libs.sh into .deps/.
// At runtime they're found in Reel.app/Contents/Frameworks (or in .deps/ when running a dev build).
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let ffmpeg = root + "/.deps/ffmpeg-shared"
// Test builds (REEL_TESTING=1, as scripts/test.sh makes them, in their own build folder) include the test
// scenarios and read the REEL_… test switches; the app build.sh / release.sh make does neither.
let testing: [SwiftSetting] = ProcessInfo.processInfo.environment["REEL_TESTING"] != nil ? [.define("REEL_TESTING")] : []
// With only the Command Line Tools, `swift test` sometimes builds without Swift Testing's macro plugin (it sits in
// its own folder, which the build doesn't always pass along). Naming the folder makes it dependable; with Xcode's
// toolchain the folder isn't there and nothing changes.
let cltTestingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testingPluginFlags = FileManager.default.fileExists(atPath: cltTestingPlugins) ? ["-plugin-path", cltTestingPlugins] : []

let package = Package(
    name: "Reel",
    platforms: [.macOS(.v13)],
    dependencies: [
        // Checking update signatures on Linux and Windows (the Mac uses Apple's CryptoKit, which this matches)
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "6.0.0"),
    ],
    targets: [
        .systemLibrary(name: "CFFmpeg", path: "Sources/CFFmpeg"),
        // What every version of Reel shares — playlists and the .reel format, links (YouTube, X, Bilibili, streams,
        // lists), black bars, track levels, running other programs — written for Foundation alone, so it builds on
        // Linux and Windows as well as macOS. The Mac app below is AppKit and AVFoundation on top of it.
        .target(name: "ReelCore", path: "Sources/ReelCore", swiftSettings: testing),
        // Swaps the installed app for the update in one step (shipped in Reel.app/Contents/Helpers)
        .executableTarget(name: "reel-swap", path: "Sources/ReelSwap"),
        .executableTarget(
            name: "Reel",
            dependencies: ["CFFmpeg", "ReelCore"],
            path: "Sources/Reel",
            swiftSettings: [.unsafeFlags(["-Xcc", "-I" + ffmpeg + "/include"])] + testing,
            linkerSettings: [.unsafeFlags([
                "-L" + ffmpeg + "/lib",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                "-Xlinker", "-rpath", "-Xlinker", ffmpeg + "/lib",
            ])]
        ),
        // Reel for Linux and Windows, first version: ReelCore with mpv doing the playing (see Sources/ReelMPV).
        // reel.lua, the script that runs inside mpv, is built into the program (no files to keep beside it).
        .executableTarget(name: "reel-mpv",
                          dependencies: ["ReelCore", .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux, .windows]))],
                          path: "Sources/ReelMPV",
                          resources: [.embedInCode("reel.lua")], swiftSettings: testing),
        // Unit tests for the pure logic (scripts/test.sh also runs the app's built-in scenarios)
        .testTarget(
            name: "ReelTests",
            dependencies: ["Reel", "ReelCore"],
            path: "Tests/ReelTests",
            swiftSettings: [.unsafeFlags(["-Xcc", "-I" + ffmpeg + "/include"] + testingPluginFlags)],
            linkerSettings: [.unsafeFlags(["-L" + ffmpeg + "/lib", "-Xlinker", "-rpath", "-Xlinker", ffmpeg + "/lib"])]
        ),
    ]
)
