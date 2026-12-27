import Foundation

/// Runs `work`, which blocks, on a thread of its own. Swift runs the tests on only as many threads as the computer has
/// processors: with all of them held in a wait or in the disk, no other test goes on, and those with a time limit fall.
func onItsOwnThread<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { done in
        Thread.detachNewThread { done.resume(returning: work()) }
    }
}
