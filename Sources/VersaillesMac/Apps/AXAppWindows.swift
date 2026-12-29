import AppKit
import ApplicationServices
import CoreFoundation
import Foundation
import VersaillesCore
import VersaillesRuntime
import Carbon

/// Bringing back the window of an application that is running with none: the same Apple event a click on its Dock icon sends (`rapp`), and
/// only when no window comes, its own "New Window" item. The window is waited for by the notification that it was created, never by a pause.
///
/// An application that lives only in the menu bar (`LSUIElement`) has no window to show and never answers with one: the wait ends at its
/// ceiling, and the person is told so in a sentence.
enum AXAppWindows {
    /// What an application shows: none, some in sight, or only ones minimized or in the Dock.
    typealias Windows = AppWindowsState
    /// The window the person sees of `pid`, read through Accessibility, bounded so a busy program does not hold the caller.
    /// Without the permission to read it, or when the read fails, the answer is `.unknown`: an application that may have its window is never
    /// reopened or asked for another.
    static func state(of pid: pid_t) -> Windows {
        guard pid > 0, AXIsProcessTrusted() else { return .unknown }
        // Menu-bar apps (Raycast, CleanShot, 1Password) have no normal window to wait for.
        if let policy = NSRunningApplication(processIdentifier: pid)?.activationPolicy, policy != .regular { return .unknown }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
        guard status == .success, let windows = value as? [AXUIElement] else { return .unknown }
        let minimizedFlags = windows.map { window -> Bool in
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
            return (minimized as? Bool) == true
        }
        return interpret(axStatus: status, minimizedFlags: minimizedFlags) {
            hasRealWindow(for: pid, in: WindowList.allSpaces())
        }
    }

    static func interpret(axStatus: AXError, minimizedFlags: [Bool]?, otherSpaceWindow: () -> Bool? = { false }) -> Windows {
        guard axStatus == .success, let minimizedFlags else { return .unknown }
        guard !minimizedFlags.isEmpty else {
            return switch otherSpaceWindow() {
            case true: .shown
            case false: .none
            case nil: .unknown
            }
        }
        return minimizedFlags.contains(false) ? .shown : .minimized
    }

    /// Whether `list` (from `WindowList.allSpaces()`) holds a real layer-0 window of `pid` on any Space (e.g. full screen
    /// on another Space, which Accessibility omits). Ignores off-screen AppKit placeholder windows (`500x500` / `<=64x64` at `x=0`)
    /// that Terminal, TextEdit, Notes, and Safari keep alive with zero windows open. Nil when `list` could not be read.
    static func hasRealWindow(for pid: pid_t, in list: [[String: Any]]?) -> Bool? {
        guard let list else { return nil }
        return list.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width >= 50 && rect.height >= 50 else { return false }
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) == true
            if isOnscreen { return true }
            let isAppKitPlaceholder = rect.origin.x == 0
                && ((rect.width == 500 && rect.height == 500) || (rect.width <= 64 && rect.height <= 64))
            return !isAppKitPlaceholder
        }
    }

    /// One window back from the Dock, matching the Dock icon: the main minimized window, or the first minimized one in order.
    static func unminimize(_ pid: pid_t) -> Bool {
        guard pid > 0, AXIsProcessTrusted() else { return false }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return false }
        let candidates = windows.map { window -> (isMinimized: Bool, isMain: Bool) in
            var minimized: CFTypeRef?
            let isMin = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success
                && (minimized as? Bool) == true
            var main: CFTypeRef?
            let isMain = isMin && AXUIElementCopyAttributeValue(window, kAXMainAttribute as CFString, &main) == .success
                && (main as? Bool) == true
            return (isMin, isMain)
        }
        guard let index = windowToUnminimize(from: candidates) else { return false }
        return AXUIElementSetAttributeValue(windows[index], kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
    }

    static func windowToUnminimize(from windows: [(isMinimized: Bool, isMain: Bool)]) -> Int? {
        windows.firstIndex { $0.isMinimized && $0.isMain } ?? windows.firstIndex { $0.isMinimized }
    }

    /// Sends the reopen Apple event (`rapp`, `aevt`) to the running process, as a click on its Dock icon does. False when the event could not be
    /// formed or sent. The event is not waited on: the window is waited for by its own notification (`waitForWindow`).
    static func reopen(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                           targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        do {
            try event.sendEvent(options: .noReply, timeout: 0.5)
            return true
        } catch {
            return false
        }
    }

    /// Waits until `pid` shows a window, by the AX notification that one was created and by the window already there when it comes back from
    /// the Dock: never by a fixed pause. `timeout` is only the ceiling. True when a window is shown by then.
    static func waitForWindow(of pid: pid_t, timeout: Duration = .milliseconds(1_500)) async -> Bool {
        if state(of: pid) == .shown { return true }
        let (signals, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(4))
        let observation = observeWindowCreated(pid: pid, notify: { continuation.yield() })
        defer { observation?.stop() }
        // A window may have come between the first look and the observer being installed.
        if state(of: pid) == .shown { continuation.finish(); return true }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in signals where state(of: pid) == .shown { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            // The stream is ended before the waiting task is cancelled: one waiting on it never wakes otherwise, and the group would wait for it.
            continuation.finish()
            group.cancelAll()
            guard !Task.isCancelled else { return false }
            return first || state(of: pid) == .shown
        }
    }

    /// Installs an `AXObserver` on `pid` for window creation and unminimizing, asking `notify` on its own run loop.
    /// Nil when it could not be installed: the caller still has the ceiling.
    private static func observeWindowCreated(pid: pid_t, notify: @escaping @Sendable () -> Void) -> Observation? {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, AXIsProcessTrusted() else { return nil }
        var observer: AXObserver?
        guard AXObserverCreate(pid, windowCreatedCallback, &observer) == .success, let observer else { return nil }
        let context = WindowObservationContext(notify: notify)
        let pointer = Unmanaged.passRetained(context).toOpaque()
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        let notifications = [kAXWindowCreatedNotification, kAXWindowDeminiaturizedNotification]
        let added = notifications.filter { notification in
            let status = AXObserverAddNotification(observer, application, notification as CFString, pointer)
            return status == .success || status == .notificationAlreadyRegistered
        }
        guard !added.isEmpty else {
            Unmanaged<WindowObservationContext>.fromOpaque(pointer).release()
            return nil
        }
        let target = ObservedTarget(observer: observer, application: application)
        let refcon = ObservedPointer(pointer)
        return Observation(
            source: AXObserverGetRunLoopSource(observer),
            cleanup: {
                for notification in added {
                    AXObserverRemoveNotification(target.observer, target.application, notification as CFString)
                }
            },
            release: { Unmanaged<WindowObservationContext>.fromOpaque(refcon.raw).release() }
        )
    }

    private final class ObservedTarget: @unchecked Sendable {
        let observer: AXObserver
        let application: AXUIElement
        init(observer: AXObserver, application: AXUIElement) {
            self.observer = observer
            self.application = application
        }
    }

    private final class ObservedPointer: @unchecked Sendable {
        let raw: UnsafeMutableRawPointer
        init(_ raw: UnsafeMutableRawPointer) { self.raw = raw }
    }

    /// A run loop of its own for one observer, so the caller's thread is never the one that has to pump it.
    final class Observation: @unchecked Sendable {
        private struct LoopState {
            var runLoop: CFRunLoop?
            var stopped = false
            var didStop = false
        }
        private final class State: @unchecked Sendable {
            let source: CFRunLoopSource
            let loop = MacLockedState(LoopState())
            let ready = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            init(source: CFRunLoopSource) { self.source = source }
        }
        private let state: State
        private let release: @Sendable () -> Void
        private let thread: Thread

        init(source: CFRunLoopSource, cleanup: @escaping @Sendable () -> Void = {}, release: @escaping @Sendable () -> Void = {}) {
            let state = State(source: source)
            self.state = state
            self.release = release
            let thread = Thread {
                let runLoop = CFRunLoopGetCurrent()
                state.loop.withValue { $0.runLoop = runLoop }
                CFRunLoopAddSource(runLoop, state.source, .defaultMode)
                state.ready.signal()
                while !state.loop.read({ $0.stopped }) {
                    CFRunLoopRunInMode(.defaultMode, 1.0, false)
                }
                CFRunLoopRemoveSource(runLoop, state.source, .defaultMode)
                cleanup()
                state.loop.withValue { $0.runLoop = nil }
                state.finished.signal()
            }
            self.thread = thread
            thread.name = "Versailles window reopen observer"
            thread.qualityOfService = .userInitiated
            thread.start()
        }

        deinit { stop() }

        func stop() {
            let shouldStop = state.loop.withValue { loop -> Bool in
                guard !loop.didStop else { return false }
                loop.didStop = true
                loop.stopped = true
                return true
            }
            guard shouldStop else { return }
            // Waits for the run loop to be installed before queuing the stop block, so stopping before entry still wakes it immediately.
            state.ready.wait()
            if let runLoop = state.loop.read({ $0.runLoop }) {
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                    CFRunLoopStop(runLoop)
                }
                CFRunLoopStop(runLoop)
                CFRunLoopWakeUp(runLoop)
            }
            state.finished.wait()
            withExtendedLifetime(state) {}
            release()
        }
    }

    private final class WindowObservationContext: @unchecked Sendable {
        let notify: @Sendable () -> Void
        init(notify: @escaping @Sendable () -> Void) { self.notify = notify }
    }

    private static let windowCreatedCallback: AXObserverCallback = { _, _, _, refcon in
        guard let refcon else { return }
        Unmanaged<WindowObservationContext>.fromOpaque(refcon).takeUnretainedValue().notify()
    }
}

/// What an application already running is asked for its window, with fakes for tests.
public enum AppWindowsState: Equatable, Sendable { case none, minimized, shown, unknown }

/// The operations `WorkspaceApplicationController.open` does for an application that was already running, with fakes for tests.
public struct AppWindowReturning: Sendable {
    var state: @Sendable (pid_t) -> AppWindowsState
    var reopen: @Sendable (pid_t) -> Bool
    var unminimize: @Sendable (pid_t) -> Bool
    var waitForOpen: @Sendable (pid_t) async -> Bool
    var waitForWindow: @Sendable (pid_t) async -> Bool
    var newWindow: @Sendable (AppRef) async -> Bool

    public init(
        state: @escaping @Sendable (pid_t) -> AppWindowsState,
        reopen: @escaping @Sendable (pid_t) -> Bool,
        unminimize: @escaping @Sendable (pid_t) -> Bool,
        waitForOpen: @escaping @Sendable (pid_t) async -> Bool = { _ in false },
        waitForWindow: @escaping @Sendable (pid_t) async -> Bool,
        newWindow: @escaping @Sendable (AppRef) async -> Bool
    ) {
        (self.state, self.reopen, self.unminimize, self.waitForOpen, self.waitForWindow, self.newWindow) = (
            state, reopen, unminimize, waitForOpen, waitForWindow, newWindow)
    }

    public static let live = AppWindowReturning(
        state: { AXAppWindows.state(of: $0) },
        reopen: { AXAppWindows.reopen($0) },
        unminimize: { AXAppWindows.unminimize($0) },
        waitForOpen: { await AXAppWindows.waitForWindow(of: $0, timeout: .milliseconds(500)) },
        waitForWindow: { await AXAppWindows.waitForWindow(of: $0) },
        newWindow: { await AXMenuCommand().pressMenuItem(titledAnyOf: ["New Window", "Nova Janela"], in: $0, timeout: .milliseconds(400)) != .notPressed }
    )

    /// Makes sure a running application with no window in sight gets one: the one kept minimized comes back, one with none waits first for
    /// `openApplication`'s own reopen, then sends the reopen event, and finally presses "New Window" when still none comes.
    func ensureWindow(of app: AppRef, named name: String) async throws {
        switch state(app.pid) {
        case .shown, .unknown: return
        case .minimized:
            _ = unminimize(app.pid)
            guard await waitForWindow(app.pid) else {
                try Task.checkCancellation()
                let now = state(app.pid)
                guard now == .none || now == .minimized else { return }
                throw VersaillesError.providerUnavailable(ApplicationOpenFailure.noWindowReason(name))
            }
        case .none:
            // `openApplication` itself reopens Terminal, TextEdit, Notes, and Safari in 55-227 ms; wait for that first to avoid reopening twice.
            if await waitForOpen(app.pid) { return }
            try Task.checkCancellation()
            guard state(app.pid) == .none else { return }
            _ = reopen(app.pid)
            guard await waitForWindow(app.pid) else {
                try Task.checkCancellation()
                guard state(app.pid) == .none else { return }
                _ = await newWindow(app)
                guard await waitForWindow(app.pid) else {
                    try Task.checkCancellation()
                    guard state(app.pid) == .none else { return }
                    throw VersaillesError.providerUnavailable(ApplicationOpenFailure.noWindowReason(name))
                }
                return
            }
        }
    }
}

/// What the Mac tells of a running application's window: in `AppWindowReturning.live`, and by fakes in the tests.
extension AXAppWindows {
    /// A window of the application in sight (not minimized nor in the Dock), one minimized only, or none at all. Nil when Accessibility cannot tell:
    /// for the decision that means the window is taken to be there, and nothing is opened twice.
    static func hasWindow(_ pid: pid_t) -> Bool? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        return switch state(of: pid) {
        case .shown: true
        case .unknown: nil
        case .none, .minimized: false
        }
    }
}
