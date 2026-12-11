import Foundation

/// A "stop now" flag shared between the main thread (which sets it) and work running elsewhere (which checks it).
package final class CancelToken: @unchecked Sendable {
    package init() {}
    private let flag = Locked(initialState: false)
    package func cancel() { flag.withLock { $0 = true } }
    package var isCancelled: Bool { flag.withLock { $0 } }
}

/// Running another program (ffmpeg, yt-dlp, gh, ditto, codesign) with limits: it's stopped when it runs past its
/// deadline, goes quiet for too long, or is no longer wanted — SIGTERM first, SIGKILL if it ignores that.
/// Blocks, so call it off the main thread.
package enum Subprocess {
    /// Everything started here and still running, so quitting Reel can stop it (a child process doesn't end with
    /// its parent; a conversion would carry on in the background).
    private static let running = Locked(initialState: [Int32: Process]())

    /// When Reel quits: stop them all.
    package static func terminateAll() {
        for p in running.withLock({ Array($0.values) }) where p.isRunning { p.terminate() }
    }

    package enum Ending: Equatable { case finished, timedOut, wentQuiet, cancelled, couldntStart }
    package struct Result {
        package var status: Int32
        /// Standard output, when no `stdout` handler was given.
        package var output: Data
        package var ending: Ending
        package var ok: Bool { ending == .finished && status == 0 }
    }

    /// - timeout: the most it may take.
    /// - quietLimit: stop it if it prints nothing (either stream) for this long — a stuck process.
    /// - shouldStop: checked every few tenths of a second (e.g. "has the user moved on?").
    /// - stdout / stderr: handlers for output as it arrives (called on a background thread).
    @discardableResult
    package static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval, quietLimit: TimeInterval? = nil,
                    shouldStop: (@Sendable () -> Bool)? = nil,
                    stdout onOut: (@Sendable (Data) -> Void)? = nil, stderr onErr: (@Sendable (Data) -> Void)? = nil) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        let state = Locked(initialState: (collected: Data(), lastActivity: Date()))
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            state.withLock { $0.lastActivity = Date(); if onOut == nil { $0.collected.append(d) } }
            onOut?(d)
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            state.withLock { $0.lastActivity = Date() }
            onErr?(d)
        }
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch {
            out.fileHandleForReading.readabilityHandler = nil; err.fileHandleForReading.readabilityHandler = nil
            return Result(status: -1, output: Data(), ending: .couldntStart)
        }
        let pid = p.processIdentifier
        running.withLock { $0[pid] = p }
        defer { running.withLock { $0[pid] = nil } }
        let started = Date()
        var ending = Ending.finished
        while exited.wait(timeout: .now() + 0.2) == .timedOut {
            if shouldStop?() == true { ending = .cancelled }
            else if Date().timeIntervalSince(started) > timeout { ending = .timedOut }
            else if let q = quietLimit, Date().timeIntervalSince(state.withLock { $0.lastActivity }) > q { ending = .wentQuiet }
            else { continue }
            p.terminate()                                                    // SIGTERM: a chance to tidy up
            #if os(Windows)
            exited.wait()                                                    // (on Windows that's already final)
            #else
            if exited.wait(timeout: .now() + 3) == .timedOut {
                kill(p.processIdentifier, SIGKILL)                           // …and if it ignores that
                exited.wait()
            }
            #endif
            break
        }
        // Output still on its way arrives through the handlers; wait until it stops (a moment, a second at most)
        // rather than reading to the end, which would wait for anything the program left running that still
        // holds the pipe open.
        let drainUntil = Date().addingTimeInterval(1)
        while Date() < drainUntil, Date().timeIntervalSince(state.withLock { $0.lastActivity }) < 0.1 { Thread.sleep(forTimeInterval: 0.02) }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        return Result(status: p.terminationStatus, output: state.withLock { $0.collected }, ending: ending)
    }
}
