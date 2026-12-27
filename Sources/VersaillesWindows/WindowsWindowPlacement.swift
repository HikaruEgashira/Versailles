import Foundation
import WinSDK
import VersaillesCore

/// Minimize, maximize, hide and a place on the screen: asked of the window, never typed, and only by the name of the command (`WindowsCommand`). Ctrl+H
/// opens a browser's history, Ctrl+M is not minimize, and F11 is full screen, which is not the same as a maximized window: a key that is
/// asked for stays that key.
enum WindowsWindowPlacement {
    /// Hide is minimize every window of that app: Windows has no other way to put an app aside. False when one of them stays.
    static func minimize(_ windows: [HWND]) async -> Bool {
        let open = windows.filter { !IsIconic($0) }
        for window in open { _ = ShowWindowAsync(window, SW_MINIMIZE) }
        return await settles { open.allSatisfy { IsIconic($0) } }
    }

    /// A window of one size has no such button, and it would only move to a corner.
    static func maximize(_ window: HWND) async -> Bool {
        guard GetWindowLongPtrW(window, GWL_STYLE) & LONG_PTR(WS_MAXIMIZEBOX) != 0 else { return false }
        _ = ShowWindowAsync(window, SW_MAXIMIZE)
        return await settles { IsZoomed(window) }
    }

    /// In its place on the screen it is in, without the taskbar. A window of one size goes to the same edges as it is.
    static func place(_ window: HWND, at place: WindowPlace) async throws -> Bool {
        let isResizable = GetWindowLongPtrW(window, GWL_STYLE) & LONG_PTR(WS_THICKFRAME) != 0
        var frame = frames(of: window)
        if IsIconic(window) || IsZoomed(window) {
            _ = ShowWindowAsync(window, SW_RESTORE)
            guard let restored = await restoredFrame(of: window) else { return false }
            frame = restored
        }
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) else { return false }
        func isAt(_ target: RECT) -> Bool {
            let now = frames(of: window).whole
            return abs(now.left - target.left) <= 2 && abs(now.top - target.top) <= 2
        }
        let target = Self.target(place, in: monitor.rcWork, frame: frame.whole, seen: frame.seen, isResizable: isResizable)
        guard try move(window, to: target, resizing: isResizable), await settles({ isAt(target) }) else { return false }
        let now = frames(of: window)
        guard place.isPossible(for: Rect(now.seen).size, in: Rect(monitor.rcWork)) else { return false }
        guard isResizable else { return true }
        // One that does not get as narrow as that, or as low, stays larger, and leans on the edges it was asked for.
        let own = Self.target(place, in: monitor.rcWork, frame: now.whole, seen: now.seen, isResizable: false)
        guard now.whole.right - now.whole.left > target.right - target.left + 2 || now.whole.bottom - now.whole.top > target.bottom - target.top + 2 else { return true }
        guard try move(window, to: own, resizing: false) else { return false }
        return await settles { isAt(own) }
    }

    /// Every call comes after a wait, for the window to be restored or to get to its place: the screen is looked at here.
    private static func move(_ window: HWND, to target: RECT, resizing: Bool) throws -> Bool {
        try WindowsInputDriver.refuseIfOutOfReach()
        return SetWindowPos(window, nil, target.left, target.top, target.right - target.left, target.bottom - target.top,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS | (resizing ? 0 : SWP_NOSIZE)))
    }

    private static func restoredFrame(of window: HWND) async -> (whole: RECT, seen: RECT)? {
        var previous: (whole: RECT, seen: RECT)?
        for _ in 0..<50 {
            if !IsIconic(window), !IsZoomed(window) {
                let now = frames(of: window), w = now.whole, s = now.seen
                let steady = previous.map {
                    $0.whole.left == w.left && $0.whole.top == w.top && $0.whole.right == w.right && $0.whole.bottom == w.bottom
                        && $0.seen.left == s.left && $0.seen.top == s.top && $0.seen.right == s.right && $0.seen.bottom == s.bottom
                } ?? false
                if steady, w.left > -30_000, w.top > -30_000, w.right > w.left, w.bottom > w.top,
                   (0...32).contains(s.left - w.left), (0...32).contains(s.top - w.top),
                   (0...32).contains(w.right - s.right), (0...32).contains(w.bottom - s.bottom) {
                    return now
                }
                previous = now
            } else {
                previous = nil
            }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return nil }
        }
        return nil
    }

    /// Where the frame goes for what is seen of it to be in its place: there is a border around it that nobody sees.
    static func target(_ place: WindowPlace, in area: RECT, frame: RECT, seen: RECT, isResizable: Bool) -> RECT {
        let free = Rect(area)
        let own = Size(width: Double(seen.right - seen.left), height: Double(seen.bottom - seen.top))
        let shown = isResizable ? place.frame(in: free) : place.frame(in: free, keeping: own)
        return RECT(left: LONG(shown.minX) - (seen.left - frame.left), top: LONG(shown.minY) - (seen.top - frame.top),
                    right: LONG(shown.maxX) + (frame.right - seen.right), bottom: LONG(shown.maxY) + (frame.bottom - seen.bottom))
    }

    private static func frames(of window: HWND) -> (whole: RECT, seen: RECT) {
        var whole = RECT(), seen = RECT()
        _ = GetWindowRect(window, &whole)
        let known = DwmGetWindowAttribute(window, DWORD(DWMWA_EXTENDED_FRAME_BOUNDS.rawValue), &seen, DWORD(MemoryLayout<RECT>.size)) >= 0
        return (whole, known && seen.right > seen.left ? seen : whole)
    }

    /// The program gets to it when it can: up to a second.
    private static func settles(_ isDone: () -> Bool) async -> Bool {
        for _ in 0..<50 {
            if isDone() { return true }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return false }
        }
        return isDone()
    }
}

private extension Rect {
    init(_ area: RECT) { self.init(x: Double(area.left), y: Double(area.top), width: Double(area.right - area.left), height: Double(area.bottom - area.top)) }
}
