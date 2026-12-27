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
        var notPlaced: (@Sendable (WindowPlace) -> Void)?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {}

    /// Told of a window that did not get there in any way, after the request that asked for it.
    public func whenNotPlaced(_ tell: @escaping @Sendable (WindowPlace) -> Void) { state.withLock { $0.notPlaced = tell } }

    func watch(_ app: AppRef, goingTo place: WindowPlace, by menu: any MenuCommandPressing) {
        state.withLock { state in
            let tell = state.notPlaced
            state.looks[app.pid]?.cancel()
            state.looks[app.pid] = Task.detached(priority: .userInitiated) {
                let isThere = await place.check(app, by: menu)
                if !isThere, !Task.isCancelled { tell?(place) }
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

    /// Whether one stands before the first window of `pid`.
    static func isInFront(of pid: pid_t) -> Bool {
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return isInFront(of: pid, windows: listed.lazy.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Window(pid: owner, owner: AppRef(bundleID: NSRunningApplication(processIdentifier: owner)?.bundleIdentifier,
                                                    name: window[kCGWindowOwnerName as String] as? String ?? "", pid: owner), size: frame.size)
        })
    }

    /// `windows`: from the front to the back.
    static func isInFront(of pid: pid_t, windows: some Sequence<Window>) -> Bool {
        for window in windows {
            // None is smaller than this.
            if window.size.width >= 100, window.size.height >= 60, asks(window.owner) { return true }
            if window.pid == pid { return false }
        }
        return false
    }

    /// The application of the passwords only keeps them.
    private static func asks(_ owner: AppRef) -> Bool {
        owner.bundleID == "com.apple.accessibility.universalAccessAuthWarn"
            || SurfaceClassifier.isSystemSecurityDialog(owner: owner) && !KnownApplications.isPasswordManager(owner.bundleID, name: owner.name)
    }
}
