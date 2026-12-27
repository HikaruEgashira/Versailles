import AppKit
import CoreGraphics
import os
import VersaillesCore
import VersaillesRuntime

/// The windows whose place was asked of a menu, each looked at until it stops (`WindowPlace.check`). One for the whole app: the session that asked is over
/// by then, and the next one may be placing the same window somewhere else.
public final class WindowsOnTheirWay: Sendable {
    public static let shared = WindowsOnTheirWay()

    private struct State {
        var looks: [pid_t: Task<Void, Never>] = [:]
        var requests: [pid_t: Request] = [:]
        var notPlaced: (@Sendable (WindowPlace, _ isBehindAQuestion: Bool) -> Void)?
    }
    /// When the window of an application was asked for, and what the person did to it since.
    struct Request: Sendable {
        let since = ContinuousClock.now
        let hands = Hands()
        /// The one that got to its place by itself. Another may be in front by the time it is looked at again.
        let moved = OSAllocatedUnfairLock<AXMovableWindow?>(initialState: nil)
        var passed: Double { since.duration(to: ContinuousClock.now) / .seconds(1) }
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {}

    /// Told of a window that did not get there in any way, after the request that asked for it.
    public func whenNotPlaced(_ tell: @escaping @Sendable (WindowPlace, _ isBehindAQuestion: Bool) -> Void) { state.withLock { $0.notPlaced = tell } }

    /// A new request for the window of `pid`, in the place of any earlier one.
    func begin(_ pid: pid_t) {
        forget(pid)
        state.withLock { $0.requests[pid] = Request() }
    }

    /// The one that is going on, or one that begins now.
    func request(_ pid: pid_t) -> Request {
        state.withLock { state in
            let request = state.requests[pid] ?? Request()
            state.requests[pid] = request
            return request
        }
    }

    /// `keep`: what is still looked at once it got there, and only then.
    func watch(_ app: AppRef, goingTo place: WindowPlace, by menu: any MenuCommandPressing, thenKeep keep: @escaping @Sendable () async -> Bool = { true }) {
        look(at: app.pid, place) {
            guard let isThere = await place.check(app, by: menu) else { return true }
            return isThere && !Task.isCancelled ? await keep() : isThere
        }
    }

    /// Looks at the window of `pid` behind the request, in the place of any earlier look. `isThere`: false when it did not get to `place` in any way.
    func look(at pid: pid_t, _ place: WindowPlace, _ isThere: @escaping @Sendable () async -> Bool) {
        state.withLock { state in
            let tell = state.notPlaced
            state.looks[pid]?.cancel()
            state.looks[pid] = Task.detached(priority: .userInitiated) {
                let isThere = await isThere()
                if !isThere, !Task.isCancelled { tell?(place, SystemQuestion.forbidsMoving(AppRef(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, name: "", pid: pid))) }
            }
        }
    }

    func forget(_ pid: pid_t) { state.withLock { $0.looks.removeValue(forKey: pid) }?.cancel() }

    func forgetAll() {
        state.withLock { state in
            for look in state.looks.values { look.cancel() }
            state.looks = [:]
        }
    }

    /// For the tests.
    func settled(_ pid: pid_t) async { await state.withLock { $0.looks[pid] }?.value }
    var looks: [Task<Void, Never>] { state.withLock { Array($0.looks.values) } }
}

/// A window of the system that asks for a password or a permission. It is for the person alone.
enum SystemQuestion {
    struct Window {
        var pid: pid_t
        var owner: AppRef
        var size: CGSize
    }

    /// Whether one stands before the first window of `pid`. No menu is pressed behind it.
    static func isInFront(of pid: pid_t) -> Bool { isInFront(of: pid, windows: windows()) }

    /// Whether the window of `app` may not even be moved by itself, which presses nothing and answers no question: when it is the window of one, when
    /// one in front asks for a password or has the keyboard, and with the screen locked. One about a permission, left open somewhere, is no reason:
    /// a window that moves does not come over it.
    static func forbidsMoving(_ app: AppRef) -> Bool {
        SessionPresence.Facts.current().locked
            || forbidsMoving(app, windows: windows(), keyboard: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    /// `keyboard`: the application that has it.
    static func forbidsMoving(_ app: AppRef, windows: some Sequence<Window>, keyboard: pid_t?) -> Bool {
        asks(app) || isInFront(of: app.pid, windows: windows) { !onlyAsksForPermission($0) || $0.pid == keyboard }
    }

    private static func windows() -> some Sequence<Window> {
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return listed.lazy.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Window(pid: owner, owner: AppRef(bundleID: NSRunningApplication(processIdentifier: owner)?.bundleIdentifier,
                                                    name: window[kCGWindowOwnerName as String] as? String ?? "", pid: owner), size: frame.size)
        }
    }

    /// `windows`: from the front to the back.
    static func isInFront(of pid: pid_t, windows: some Sequence<Window>, where counts: (AppRef) -> Bool = { _ in true }) -> Bool {
        for window in windows {
            // None is smaller than this.
            if window.size.width >= 100, window.size.height >= 60, asks(window.owner), counts(window.owner) { return true }
            if window.pid == pid { return false }
        }
        return false
    }

    /// Any other one is taken to ask for a password.
    private static func onlyAsksForPermission(_ owner: AppRef) -> Bool {
        ["com.apple.usernotificationcenter", "com.apple.accessibility.universalaccessauthwarn", "com.apple.coreservices.uiagent"].contains(owner.bundleID?.lowercased())
    }

    /// The application of the passwords only keeps them.
    private static func asks(_ owner: AppRef) -> Bool {
        owner.bundleID == "com.apple.accessibility.universalAccessAuthWarn"
            || SurfaceClassifier.isSystemSecurityDialog(owner: owner) && !KnownApplications.isPasswordManager(owner.bundleID, name: owner.name)
    }
}
