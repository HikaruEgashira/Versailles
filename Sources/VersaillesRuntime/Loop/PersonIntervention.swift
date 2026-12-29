import Foundation
import VersaillesCore
import VersaillesPlatform

/// Tracks real user input (clicks, keys, scrolls) while stop-on-input is off so the active
/// request waits until the person is still, drops decisions made before the input, and
/// continues from the screen the person left.
final class PersonIntervention: @unchecked Sendable {
    /// Quiet period after the person's last click, key or scroll before reading the screen again.
    static let settleDuration: Duration = .milliseconds(700)
    /// Brief window after a typed request starts in which its single submit key or click is ignored.
    static let typedSubmissionGrace: Duration = .milliseconds(250)
    /// Maximum time a request waits while the person keeps acting before ending with a notice.
    static let waitCeiling: Duration = .seconds(60)
    /// Single runtime line telling the planner to continue from the screen the person left.
    static let plannerNote = "The person changed the screen by hand; what they did stays. Continue the original request from the screen as it is now."

    enum SettleOutcome: Equatable, Sendable {
        case settled(revision: UInt64)
        case ceilingReached
        case turnDeadlineReached
    }

    enum InterruptibleResult<Value: Sendable>: Sendable {
        case completed(Value)
        case intervened
    }

    private struct State {
        var revision: UInt64 = 0
        var firstEventAt: ContinuousClock.Instant?
        var lastEventAt: ContinuousClock.Instant?
        var turnStartedAt: ContinuousClock.Instant?
        var typedSubmissionGracePending = false
        var activeCancels: [UUID: @Sendable () -> Void] = [:]
    }

    private let lock = NSLock()
    private var state = State()

    /// Clicks, keys and scrolls start or extend an intervention; mouse movement and Esc do not.
    static func isIntervention(_ event: UserInputEvent) -> Bool {
        switch event {
        case .mouseClicked, .keyPressed, .scrollWheel: true
        case .mouseMoved, .escapePressed: false
        }
    }

    static func ceilingReachedMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText(
            "Como você continuou usando o computador, parei o pedido.",
            "Since you kept using the computer, I stopped the request.",
            preferredLanguages: preferredLanguages
        )
    }

    static func localTargetGoneMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.targetChanged(preferredLanguages: preferredLanguages)
    }

    static func stoppedAfterInputMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText(
            "Parei o pedido porque você mexeu na tela.",
            "I stopped the request because you changed the screen.",
            preferredLanguages: preferredLanguages
        )
    }

    var currentRevision: UInt64 {
        lock.withLock { state.revision }
    }

    func hasChanged(since mark: UInt64) -> Bool {
        lock.withLock { state.revision != mark }
    }

    /// Clears pending burst timestamps for a fresh turn.
    func reset() {
        lock.withLock {
            state.firstEventAt = nil
            state.lastEventAt = nil
        }
    }

    /// Marks when a turn began so the single submit key or click of a typed request is ignored.
    func beginTurn(isTyped: Bool, at now: ContinuousClock.Instant) {
        lock.withLock {
            state.firstEventAt = nil
            state.lastEventAt = nil
            state.turnStartedAt = now
            state.typedSubmissionGracePending = isTyped
        }
    }

    /// Returns `true` when an event is the single submit key or click of a typed request within `typedSubmissionGrace`.
    func shouldIgnore(_ event: UserInputEvent, at now: ContinuousClock.Instant) -> Bool {
        lock.withLock {
            guard state.typedSubmissionGracePending else { return false }
            guard let started = state.turnStartedAt,
                  now < started.advanced(by: Self.typedSubmissionGrace) else {
                state.typedSubmissionGracePending = false
                return false
            }
            switch event {
            case .keyPressed, .mouseClicked:
                state.typedSubmissionGracePending = false
                return true
            case .scrollWheel:
                state.typedSubmissionGracePending = false
                return false
            case .mouseMoved, .escapePressed:
                return false
            }
        }
    }

    /// Records a real input event and cancels any in-flight step, route or planner read.
    @discardableResult
    func record(at now: ContinuousClock.Instant) -> UInt64 {
        let (revision, cancels) = lock.withLock { () -> (UInt64, [@Sendable () -> Void]) in
            state.revision &+= 1
            if state.firstEventAt == nil { state.firstEventAt = now }
            state.lastEventAt = now
            let cancels = Array(state.activeCancels.values)
            state.activeCancels.removeAll()
            return (state.revision, cancels)
        }
        for cancel in cancels { cancel() }
        return revision
    }

    /// Registers a cancel hook if `revision` still matches `mark`; cancels immediately otherwise.
    func registerCancel(ifUnchangedSince mark: UInt64, cancel: @escaping @Sendable () -> Void) -> UUID? {
        let id = UUID()
        let accepted = lock.withLock { () -> Bool in
            guard state.revision == mark else { return false }
            state.activeCancels[id] = cancel
            return true
        }
        if !accepted {
            cancel()
            return nil
        }
        return id
    }

    func unregisterCancel(_ id: UUID?) {
        guard let id else { return }
        lock.withLock { _ = state.activeCancels.removeValue(forKey: id) }
    }

    /// Runs a step if no intervention arrived since `mark`, cancelling it if one arrives during execution.
    /// Always awaits the step task so cleanup (releasing mouse buttons, cursor guide, partial typing flags) completes.
    func runStep<T: Sendable>(revision mark: UInt64, _ operation: @escaping @Sendable () async -> T) async -> T? {
        guard !hasChanged(since: mark) else { return nil }
        let task = Task { await operation() }
        let token = registerCancel(ifUnchangedSince: mark) { task.cancel() }
        defer { unregisterCancel(token) }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Runs an async route or planner call, returning `.intervened` if an intervention arrives before it finishes.
    func runInterruptible<T: Sendable>(
        revision mark: UInt64,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> InterruptibleResult<T> {
        guard !hasChanged(since: mark) else { return .intervened }
        let task = Task { try await operation() }
        let token = registerCancel(ifUnchangedSince: mark) { task.cancel() }
        defer { unregisterCancel(token) }
        do {
            let value = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            if Task.isCancelled { throw CancellationError() }
            if hasChanged(since: mark) { return .intervened }
            return .completed(value)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if hasChanged(since: mark) { return .intervened }
            throw error
        }
    }

    /// Wraps a planner stream so an intervention cancels reading and stops emitting steps from the old screen.
    /// Returns a wait hook so turn cancellation still waits for the underlying stream to unwind.
    static func guarded(
        _ stream: AsyncThrowingStream<PlannedStep, Error>,
        by intervention: PersonIntervention,
        revision mark: UInt64
    ) -> (stream: AsyncThrowingStream<PlannedStep, Error>, waitForReader: @Sendable () async -> Void) {
        let readerBox = LockedReader()
        let wrapped = AsyncThrowingStream<PlannedStep, Error> { continuation in
            let reader = Task {
                do {
                    for try await item in stream {
                        if Task.isCancelled || intervention.hasChanged(since: mark) { break }
                        continuation.yield(item)
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled || intervention.hasChanged(since: mark) {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            readerBox.set(reader)
            let token = intervention.registerCancel(ifUnchangedSince: mark) { reader.cancel() }
            continuation.onTermination = { _ in
                intervention.unregisterCancel(token)
                reader.cancel()
            }
        }
        return (wrapped, { await readerBox.cancelAndWait() })
    }

    private final class LockedReader: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        func set(_ task: Task<Void, Never>) {
            lock.withLock { self.task = task }
        }

        func cancelAndWait() async {
            let current = lock.withLock { task }
            current?.cancel()
            await current?.value
        }
    }

    /// Sleeps until no new intervention arrived for `settleDuration`, or until `waitCeiling` / `turnDeadline`.
    func waitUntilSettled(
        clock: TextModelWaitClock,
        turnDeadline: ContinuousClock.Instant
    ) async throws -> SettleOutcome {
        while true {
            try Task.checkCancellation()
            let snapshot = lock.withLock { (state.firstEventAt, state.lastEventAt, state.revision) }
            guard let first = snapshot.0, let last = snapshot.1 else {
                return .settled(revision: snapshot.2)
            }
            let now = clock.now()
            let ceilingAt = first.advanced(by: Self.waitCeiling)
            if now >= ceilingAt {
                lock.withLock {
                    state.firstEventAt = nil
                    state.lastEventAt = nil
                }
                return .ceilingReached
            }
            if now >= turnDeadline {
                lock.withLock {
                    state.firstEventAt = nil
                    state.lastEventAt = nil
                }
                return .turnDeadlineReached
            }
            let settleAt = last.advanced(by: Self.settleDuration)
            if now >= settleAt {
                lock.withLock {
                    state.firstEventAt = nil
                    state.lastEventAt = nil
                }
                return .settled(revision: snapshot.2)
            }
            let wakeAt = min(settleAt, min(ceilingAt, turnDeadline))
            try await clock.sleep(wakeAt)
        }
    }

    /// Rebases remaining local steps onto the screen left by the person. Returns `nil` when any
    /// remaining target or required front app/focus no longer matches.
    static func carryRemainingLocalSteps(
        _ steps: [ActionStep],
        from earlier: AccessibilitySnapshot,
        to now: AccessibilitySnapshot,
        generation: UInt64
    ) -> [ActionStep]? {
        var carried: [ActionStep] = []
        carried.reserveCapacity(steps.count)
        for step in steps {
            if PlannerRoundPolicy.pointsAtEarlierScreen(step.action) {
                guard let rebased = PlannerRoundPolicy.carriedOver(
                    step, plannedOn: earlier, now: now, nowGeneration: generation
                ) else {
                    return nil
                }
                carried.append(rebased)
                continue
            }
            switch step.action {
            case .openApplication, .openURL, .wait:
                carried.append(step)
            case .typeText(_, .focused):
                guard earlier.app.pid == now.app.pid,
                      earlier.focusedElement == now.focusedElement else {
                    return nil
                }
                carried.append(step)
            default:
                guard earlier.app.pid == now.app.pid else {
                    return nil
                }
                carried.append(step)
            }
        }
        return carried
    }
}
