import VersaillesPlatform
import VersaillesRuntime

/// Hold the shortcut to talk, tap it to type. The rule is the Mac's (`ShortcutHold`), and the microphone and the bar follow it as on
/// Windows (`WindowsHoldToTalk`, `WindowsInvocation`): here only the keys arrive, from the extension.
final class LinuxHoldToTalk: Sendable {
    private struct Queue {
        var down = false, delivering = false
        var waiting: [(ShortcutPhase, @Sendable () -> Void)] = []
        var work: [@Sendable () async -> Void] = []
        var running = false
        /// A request is in the way of the hold that opens, and since when none is.
        var isInLine = false, since = ContinuousClock.now
        /// The hold that opens takes another press by itself.
        var takesAPress: @Sendable () -> Bool = { false }
    }
    private let queue = OSAllocatedUnfairLock(initialState: Queue())
    /// How long the next press waits for one work: more than an opening may take (`LinuxVoiceSession.opens`), which says itself that it
    /// did not open. What takes longer is left behind.
    private let limit: Duration
    init(limit: Duration = .seconds(15)) { self.limit = limit }

    var isPressed: Bool { queue.withLock { $0.down } }
    /// Down, or pressed while what the keys did before still ends.
    var pressWaits: Bool { queue.withLock { $0.down || $0.waiting.contains { $0.0 == .pressed } } }
    func isHeard() { queue.withLock { $0.down = false } }

    /// Keep the original capture time even when the previous tap is still closing.
    func keys(_ phase: ShortcutPhase, at time: UInt64, for host: WindowsUIHost,
              follows: @escaping @Sendable () -> Bool = { true }) {
        queue.withLock { queue in
            queue.waiting.append((phase, { [self] in
                guard follows() else { return }
                self.queue.withLock { $0.down = phase == .pressed }
                host.onShortcut?(phase, time)
            }))
        }
        deliver()
    }

    /// `takesAPress`: what still opens is for the next press too (`ShortcutHold.Action.reopen` and `follow`).
    func takesAPress(when takes: @escaping @Sendable () -> Bool) { queue.withLock { $0.takesAPress = takes } }

    /// The request before may take any time to end: meanwhile the work of the hold is not left behind, and the next press stops that request.
    func inLine(_ wait: () async -> Bool) async -> Bool {
        queue.withLock { $0.isInLine = true }
        // One may be here already.
        deliver()
        defer { queue.withLock { ($0.isInLine, $0.since) = (false, .now) } }
        return await wait()
    }

    /// What is left of the time of a work that began at `start`. Nil: it is over.
    private func left(since start: ContinuousClock.Instant) -> Duration? {
        let left = queue.withLock { $0.isInLine ? limit : limit - max(start, $0.since).duration(to: .now) }
        return left > .zero ? left : nil
    }

    /// A release or cancellation belongs to the opening in progress. A new press does too while what was said or tapped before it is only
    /// waiting to be opened. Otherwise it waits for the work to finish: over a microphone that closes, it would be heard by nobody.
    private func deliver() {
        guard queue.withLock({ if $0.delivering { return false }; $0.delivering = true; return true }) else { return }
        while let send = queue.withLock({ queue -> (@Sendable () -> Void)? in
            guard let next = queue.waiting.first, next.0 != .pressed || !queue.running || queue.isInLine || queue.takesAPress() else {
                queue.delivering = false
                return nil
            }
            return queue.waiting.removeFirst().1
        }) { send() }
    }

    func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        let start = queue.withLock {
            $0.work.append(operation)
            guard !$0.running else { return false }
            $0.running = true
            return true
        }
        guard start else { return }
        Task {
            while let next = queue.withLock({ queue -> (@Sendable () async -> Void)? in
                guard !queue.work.isEmpty else { queue.running = false; return nil }
                return queue.work.removeFirst()
            }) {
                let start = ContinuousClock.now
                _ = await isDone(while: { self.left(since: start) }) { await next(); return true }
            }
            deliver()
        }
    }
}

/// What `work` answers, or nil when it is not done `within` the limit: it is cancelled then, and nobody waits for it any more. What
/// goes on by itself has to ask `Task.isCancelled` before it touches the microphone, which may be of the next press.
func isDone(within limit: Duration, _ work: @escaping @Sendable () async -> Bool) async -> Bool? {
    let end = ContinuousClock.now + limit
    return await isDone(while: { ContinuousClock.now < end ? ContinuousClock.now.duration(to: end) : nil }, work)
}

/// The same, with a limit that may move: `left` says how long there still is, and nil once it is over.
func isDone(while left: @escaping @Sendable () -> Duration?, _ work: @escaping @Sendable () async -> Bool) async -> Bool? {
    let (answers, answer) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let working = Task { answer.yield(await work()) }
    let waiting = Task {
        while !Task.isCancelled, let time = left() { try? await Task.sleep(for: time) }
        answer.finish()
    }
    defer { working.cancel(); waiting.cancel() }
    return await answers.first { _ in true }
}
