import ApplicationServices
import CoreFoundation
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore

/// What happens when an application that was already running has no window in sight: the Dock click's reopen event first, the "New Window"
/// item only when no window comes, the one kept minimized back from the Dock, and one sentence when it has no window after all.
@Suite("The window of an application already running")
struct AppWindowReturningTests {
    private final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String] = []
        var states: [AppWindowsState]
        var waits: [Bool]
        init(states: [AppWindowsState], waits: [Bool]) { (self.states, self.waits) = (states, waits) }
        func note(_ call: String) { lock.withLock { calls.append(call) } }
        var seen: [String] { lock.withLock { calls } }
        func nextState() -> AppWindowsState {
            lock.withLock { states.count > 1 ? states.removeFirst() : states[0] }
        }
        func nextWait() -> Bool { lock.withLock { waits.removeFirst() } }
    }

    private static func returning(_ record: Record) -> AppWindowReturning {
        AppWindowReturning(
            state: { _ in record.nextState() },
            reopen: { _ in record.note("reopen"); return true },
            unminimize: { _ in record.note("unminimize"); return true },
            waitForWindow: { _ in record.nextWait() },
            newWindow: { _ in record.note("newWindow"); return true }
        )
    }

    private static let app = AppRef(bundleID: "dev.example.terminal", name: "Terminal", pid: 42)

    @Test("A window in sight is left exactly as it is")
    func shownIsLeftAlone() async throws {
        let record = Record(states: [.shown], waits: [])
        try await Self.returning(record).ensureWindow(of: Self.app, named: "Terminal")
        #expect(record.seen.isEmpty)
    }

    @Test("A minimized window comes back without a reopen event neither a new window")
    func minimizedComesBack() async throws {
        let record = Record(states: [.minimized], waits: [true])
        try await Self.returning(record).ensureWindow(of: Self.app, named: "Terminal")
        #expect(record.seen == ["unminimize"])
    }

    @Test("A window that comes from the reopen event is not doubled by a new window")
    func reopenBringsIt() async throws {
        let record = Record(states: [.none], waits: [true])
        try await Self.returning(record).ensureWindow(of: Self.app, named: "Terminal")
        #expect(record.seen == ["reopen"])
    }

    @Test("Only when no window comes from the reopen event is the New Window item pressed")
    func newWindowAsReserve() async throws {
        let record = Record(states: [.none], waits: [false, true])
        try await Self.returning(record).ensureWindow(of: Self.app, named: "Terminal")
        #expect(record.seen == ["reopen", "newWindow"])
    }

    @Test("An application with no window at all is told in one sentence, on every system")
    func noWindowAtAll() async {
        let record = Record(states: [.none], waits: [false, false])
        await #expect(throws: VersaillesError.providerUnavailable(ApplicationOpenFailure.noWindowReason("Terminal"))) {
            try await Self.returning(record).ensureWindow(of: Self.app, named: "Terminal")
        }
        #expect(record.seen == ["reopen", "newWindow"])
        #expect(ApplicationOpenFailure.userMessage(appName: "Terminal", reason: ApplicationOpenFailure.noWindowReason("Terminal"), preferredLanguages: ["pt-BR"])
            == "O Terminal está aberto, mas não abriu uma janela.")
        #expect(ApplicationOpenFailure.userMessage(appName: "Terminal", reason: ApplicationOpenFailure.noWindowReason("Terminal"), preferredLanguages: ["en-US"])
            == "Terminal is open, but it didn't open a window.")
    }

    @Test("Cancelling while waiting for a window stops before pressing New Window")
    func cancelledWaitStopsBeforeNewWindow() async {
        let record = Record(states: [.none], waits: [false, false])
        let task = Task {
            try await Self.returning(record).ensureWindow(of: Self.app, named: "Terminal")
        }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(!record.seen.contains("newWindow"))
    }

    private final class LeakProbe: @unchecked Sendable {}

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private static func makeDummySource() throws -> CFRunLoopSource {
        var context = CFRunLoopSourceContext()
        return try #require(CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context))
    }

    @Test("The observer releases its context and cleans up on stop, even when stopped immediately after starting")
    func observerStopsCleanlyUnderImmediateStop() throws {
        let source = try Self.makeDummySource()
        for _ in 0..<50 {
            let cleanups = Counter(), releases = Counter()
            weak var leaked: LeakProbe?
            do {
                let probe = LeakProbe()
                leaked = probe
                let observation = AXAppWindows.Observation(
                    source: source,
                    cleanup: { cleanups.increment() },
                    release: {
                        withExtendedLifetime(probe) {}
                        releases.increment()
                    }
                )
                observation.stop()
                // Stopping a second time is a no-op and never double-releases.
                observation.stop()
            }
            #expect(cleanups.value == 1)
            #expect(releases.value == 1)
            #expect(leaked == nil)
        }
    }

    @Test("Dropping an observer without calling stop still cleans up and releases its context")
    func observerDeinitStopsAndReleases() throws {
        let source = try Self.makeDummySource()
        let events = Record(states: [], waits: [])
        weak var leaked: LeakProbe?
        do {
            let probe = LeakProbe()
            leaked = probe
            let observation = AXAppWindows.Observation(
                source: source,
                cleanup: { events.note("cleanup") },
                release: {
                    withExtendedLifetime(probe) {}
                    events.note("release")
                }
            )
            _ = observation
        }
        #expect(events.seen == ["cleanup", "release"])
        #expect(leaked == nil)
    }

    @Test("The observer keeps its context alive until after cleanup completes")
    func observerReleasesAfterCleanup() throws {
        let source = try Self.makeDummySource()
        let events = Record(states: [], waits: [])
        let observation = AXAppWindows.Observation(
            source: source,
            cleanup: { events.note("cleanup") },
            release: { events.note("release") }
        )
        observation.stop()
        #expect(events.seen == ["cleanup", "release"])
    }

    @Test("An unreadable AX window list is unknown, never none, and leaves the running app alone")
    func axFailureIsUnknownAndLeftAlone() async throws {
        #expect(AXAppWindows.interpret(axStatus: .cannotComplete, minimizedFlags: nil) == .unknown)
        #expect(AXAppWindows.interpret(axStatus: .apiDisabled, minimizedFlags: []) == .unknown)
        #expect(AXAppWindows.interpret(axStatus: .noValue, minimizedFlags: []) == .unknown)
        #expect(AXAppWindows.interpret(axStatus: .success, minimizedFlags: []) == .none)
        #expect(AXAppWindows.interpret(axStatus: .success, minimizedFlags: [true, true]) == .minimized)
        #expect(AXAppWindows.interpret(axStatus: .success, minimizedFlags: [true, false]) == .shown)
        let record = Record(states: [.unknown], waits: [])
        try await Self.returning(record).ensureWindow(of: Self.app, named: "Terminal")
        #expect(record.seen.isEmpty)
    }

    @Test("A real window on another Space prevents treating an empty AX list as no window")
    func windowOnAnotherSpaceCountsAsShown() {
        let otherSpace: [[String: Any]] = [[
            kCGWindowOwnerPID as String: pid_t(42),
            kCGWindowLayer as String: 0,
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1280, "Height": 800],
        ]]
        let ignored: [[String: Any]] = [
            [kCGWindowOwnerPID as String: pid_t(42), kCGWindowLayer as String: 25, kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 200, "Height": 24]],
            [kCGWindowOwnerPID as String: pid_t(42), kCGWindowLayer as String: 0, kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 10, "Height": 10]],
            // AppKit keeps an off-screen 500x500 (or 64x64) layer-0 placeholder window at x=0 even when an app has zero windows.
            [kCGWindowOwnerPID as String: pid_t(42), kCGWindowLayer as String: 0, kCGWindowBounds as String: ["X": 0, "Y": 760, "Width": 500, "Height": 500]],
            [kCGWindowOwnerPID as String: pid_t(42), kCGWindowLayer as String: 0, kCGWindowBounds as String: ["X": 0, "Y": 760, "Width": 64, "Height": 64]],
            [kCGWindowOwnerPID as String: pid_t(99), kCGWindowLayer as String: 0, kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1280, "Height": 800]],
        ]
        #expect(AXAppWindows.interpret(axStatus: .success, minimizedFlags: [], otherSpaceWindow: {
            AXAppWindows.hasRealWindow(for: 42, in: otherSpace)
        }) == .shown)
        #expect(AXAppWindows.interpret(axStatus: .success, minimizedFlags: [], otherSpaceWindow: {
            AXAppWindows.hasRealWindow(for: 42, in: ignored)
        }) == .none)
        #expect(AXAppWindows.interpret(axStatus: .success, minimizedFlags: [], otherSpaceWindow: {
            AXAppWindows.hasRealWindow(for: 42, in: nil)
        }) == .unknown)
    }

    @Test("An application that is still launching is not treated as already running with no window")
    func stillLaunchingIsNotAlreadyRunning() {
        #expect(!WorkspaceApplicationController.isAlreadyRunning([]))
        #expect(!WorkspaceApplicationController.isAlreadyRunning([(isTerminated: false, isFinishedLaunching: false)]))
        #expect(!WorkspaceApplicationController.isAlreadyRunning([(isTerminated: true, isFinishedLaunching: true)]))
        #expect(WorkspaceApplicationController.isAlreadyRunning([(isTerminated: false, isFinishedLaunching: true)]))
    }

    @Test("Menu-bar apps skip waiting for a window, pressing New Window, or failing with no window")
    func menuBarAppsSkipWindowEnsure() {
        #expect(WorkspaceApplicationController.shouldEnsureWindow(wasRunning: true, activationPolicy: .regular))
        #expect(!WorkspaceApplicationController.shouldEnsureWindow(wasRunning: false, activationPolicy: .regular))
        #expect(!WorkspaceApplicationController.shouldEnsureWindow(wasRunning: true, activationPolicy: .accessory))
        #expect(!WorkspaceApplicationController.shouldEnsureWindow(wasRunning: true, activationPolicy: .prohibited))
    }

    @Test("Turning unknown during any wait stops without pressing New Window or failing")
    func unknownMidWaitStopsCleanly() async throws {
        let afterOpen = Record(states: [.none, .unknown], waits: [])
        try await Self.returning(afterOpen).ensureWindow(of: Self.app, named: "Terminal")
        #expect(afterOpen.seen.isEmpty)

        let afterReopen = Record(states: [.none, .none, .unknown], waits: [false])
        try await Self.returning(afterReopen).ensureWindow(of: Self.app, named: "Terminal")
        #expect(afterReopen.seen == ["reopen"])

        let afterNewWindow = Record(states: [.none, .none, .none, .unknown], waits: [false, false])
        try await Self.returning(afterNewWindow).ensureWindow(of: Self.app, named: "Terminal")
        #expect(afterNewWindow.seen == ["reopen", "newWindow"])

        let afterUnminimize = Record(states: [.minimized, .unknown], waits: [false])
        try await Self.returning(afterUnminimize).ensureWindow(of: Self.app, named: "Terminal")
        #expect(afterUnminimize.seen == ["unminimize"])
    }

    @Test("A window already opened by openApplication is not reopened a second time")
    func openApplicationWindowSkipsExtraReopen() async throws {
        let record = Record(states: [.none], waits: [])
        let returning = AppWindowReturning(
            state: { _ in record.nextState() },
            reopen: { _ in record.note("reopen"); return true },
            unminimize: { _ in record.note("unminimize"); return true },
            waitForOpen: { _ in record.note("waitForOpen"); return true },
            waitForWindow: { _ in record.nextWait() },
            newWindow: { _ in record.note("newWindow"); return true }
        )
        try await returning.ensureWindow(of: Self.app, named: "Terminal")
        #expect(record.seen == ["waitForOpen"])
    }

    @Test("Unminimizing picks only one minimized window, preferring the main one")
    func unminimizePicksOneWindow() {
        #expect(AXAppWindows.windowToUnminimize(from: [
            (isMinimized: true, isMain: false),
            (isMinimized: false, isMain: true),
            (isMinimized: true, isMain: true),
        ]) == 2)
        #expect(AXAppWindows.windowToUnminimize(from: [
            (isMinimized: false, isMain: false),
            (isMinimized: true, isMain: false),
            (isMinimized: true, isMain: false),
        ]) == 1)
        #expect(AXAppWindows.windowToUnminimize(from: [(isMinimized: false, isMain: true)]) == nil)
    }
}
