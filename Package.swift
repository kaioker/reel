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
    targets: [
        .systemLibrary(name: "CFFmpeg", path: "Sources/CFFmpeg"),
        // Swaps the installed app for the update in one step (shipped in Reel.app/Contents/Helpers)
        .executableTarget(name: "reel-swap", path: "Sources/ReelSwap"),
        .executableTarget(
            name: "Reel",
            dependencies: ["CFFmpeg"],
            path: "Sources/Reel",
            swiftSettings: [.unsafeFlags(["-Xcc", "-I" + ffmpeg + "/include"])] + testing,
            linkerSettings: [.unsafeFlags([
                "-L" + ffmpeg + "/lib",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                "-Xlinker", "-rpath", "-Xlinker", ffmpeg + "/lib",
            ])]
        ),
        // Unit tests for the pure logic (scripts/test.sh also runs the app's built-in scenarios)
        .testTarget(
            name: "ReelTests",
            dependencies: ["Reel"],
            path: "Tests/ReelTests",
            swiftSettings: [.unsafeFlags(["-Xcc", "-I" + ffmpeg + "/include"] + testingPluginFlags)],
            linkerSettings: [.unsafeFlags(["-L" + ffmpeg + "/lib", "-Xlinker", "-rpath", "-Xlinker", ffmpeg + "/lib"])]
        ),
    ]
)
