import Foundation

/// A value shared between threads, reached only while holding its lock. (Apple's OSAllocatedUnfairLock does the
/// same, but only on Apple's systems.)
package final class Locked<State>: @unchecked Sendable {
    private var state: State
    private let lock = NSLock()
    package init(initialState: State) { state = initialState }
    package func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&state)
    }
}
