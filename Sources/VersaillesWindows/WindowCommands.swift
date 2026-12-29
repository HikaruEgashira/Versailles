import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import WinSDK

/// What Windows has no key for, done to the windows themselves, as by the buttons of their frame and never by the mouse.
extension WindowsApplicationController {
    public func perform(_ command: WindowsCommand, in application: AppRef) async throws {
        try Task.checkCancellation()
        if command == .lockScreen {
            guard LockWorkStation() else { throw VersaillesError.system(operation: "LockWorkStation", code: lastWin32Error()) }
            return
        }
        // Nothing is moved behind a question about a password or a permission, nor what was opened as administrator.
        try WindowsInputDriver.refuseIfOutOfReach()
        if command == .quitApp {
            guard !Self.allWindows(of: application).isEmpty else {
                throw VersaillesError.invalidInput("Application has no window: \(application.name)")
            }
            guard Self.closeAllWindows(of: application) else {
                throw VersaillesError.providerUnavailable("The window of \(application.name) did not do it: \(command.rawValue)")
            }
            return
        }
        let own = Self.windows(of: application)
        // The one in use: windows come from the front to the back, those of the other desktops among them.
        guard let window = Self.inUse(own, isOnTheScreen: \.isOnTheScreen, isElsewhere: { versailles_win_window_is_in_another_desktop($0.handle) != 0 },
                                      isMinimized: { IsIconic($0.handle) })?.handle else {
            throw VersaillesError.invalidInput("Application has no window: \(application.name)")
        }
        let isDone = switch command {
        case .hideApp: await WindowsWindowPlacement.minimize(own.map(\.handle))
        case .minimizeWindow: await WindowsWindowPlacement.minimize([window])
        case .maximizeWindow: await WindowsWindowPlacement.maximize(window)
        case .closeWindow: Self.closeWindow(window)
        case .windowLeft, .windowRight, .windowTop, .windowBottom, .windowTopLeft, .windowTopRight, .windowBottomLeft, .windowBottomRight:
            if let place = WindowPlace(command) { try await WindowsWindowPlacement.place(window, at: place) } else { false }
        case .quitApp, .lockScreen, .printScreen, .showDesktop, .startMenu, .allWindows, .desktopLeft, .desktopRight, .searchWindows, .captureArea,
             .emojiPanel:
            false
        }
        guard isDone else { throw VersaillesError.providerUnavailable("The window of \(application.name) did not do it: \(command.rawValue)") }
    }

    /// As the close button of each of its windows. One that was just launched may have none yet.
    ///
    /// Only windows of the program that was asked for. What came to the front meanwhile may be of another one (`awaitWindow`), with
    /// somebody's work in it: in doubt it stays open.
    public func quit(_ app: AppRef, launchedSince start: Date) async throws {
        guard app.pid > 0, let launched = processBegan(pid: app.pid), launched >= start else {
            throw VersaillesError.invalidInput("Application was running already: \(app.name)")
        }
        guard let asked = resolveApplication(app.name) else { throw VersaillesError.invalidInput("Application is not known: \(app.name)") }
        for _ in 0..<30 {
            let shown = applicationWindows().filter { $0.pid == app.pid }
            if !shown.isEmpty {
                let own = Self.windows(shown, of: asked).map(\.window)
                guard !own.isEmpty else { throw VersaillesError.invalidInput("The window is of another application: \(app.name)") }
                // Asked here, after the wait for a window.
                try WindowsInputDriver.refuseIfOutOfReach()
                guard processBegan(pid: app.pid) == launched, own.allSatisfy({ PostMessageW($0.handle, UINT(WM_CLOSE), 0, 0) }) else {
                    throw VersaillesError.providerUnavailable("Failed to close application: \(app.name)")
                }
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw VersaillesError.invalidInput("Application has no window: \(app.name)")
    }

    /// The person sees one desktop, and one of another (`isElsewhere`) is moved only when there is none here, not even in the taskbar.
    static func inUse<Window>(_ windows: [Window], isOnTheScreen: (Window) -> Bool, isElsewhere: (Window) -> Bool, isMinimized: (Window) -> Bool) -> Window? {
        windows.first(where: isOnTheScreen) ?? windows.first { !isElsewhere($0) } ?? windows.first { !isMinimized($0) } ?? windows.first
    }

    /// Desktop and taskbar windows must never be closed by SC_CLOSE / Alt+F4 (doing so asks to shut down Windows).
    static let shellWindowClasses: Set<String> = ["Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd"]

    /// As clicking the window's own close button: unsaved work keeps its question for the person.
    static func closeWindow(_ window: HWND) -> Bool {
        guard !shellWindowClasses.contains(windowClass(window)) else { return false }
        return PostMessageW(window, UINT(WM_SYSCOMMAND), WPARAM(SC_CLOSE), 0)
    }

    /// Every main window belonging to `application`, across processes when they share the executable path.
    /// Installed web apps (`_crx_`) keep a separate identity from their browser.
    static func allWindows(of application: AppRef) -> [WindowInfo] {
        let bundle = application.bundleID?.lowercased()
        return applicationWindows().filter { window in
            if window.pid == application.pid { return true }
            return bundle != nil && window.appRef.bundleID?.lowercased() == bundle && window.appID?.contains("_crx_") != true
        }
    }

    /// Asks every window in `windows` to close, even if one refuses, so a single stubborn window leaves none behind.
    static func closeAllWindows<Window>(_ windows: [Window], close: (Window) -> Bool) -> Bool {
        guard !windows.isEmpty else { return false }
        var allClosed = true
        for window in windows where !close(window) { allClosed = false }
        return allClosed
    }

    /// Asks every main window of `application` to close. File Explorer never quits: only its window in use closes.
    static func closeAllWindows(of application: AppRef) -> Bool {
        if KnownApplications.isFileManager(application.bundleID) {
            let own = windows(of: application)
            guard let window = inUse(own, isOnTheScreen: \.isOnTheScreen,
                                     isElsewhere: { versailles_win_window_is_in_another_desktop($0.handle) != 0 },
                                     isMinimized: { IsIconic($0.handle) })?.handle else { return false }
            return closeWindow(window)
        }
        return closeAllWindows(allWindows(of: application), close: { closeWindow($0.handle) })
    }

    /// From the front to the back. By the process, and by the program when that process shows none.
    static func windows(of application: AppRef) -> [WindowInfo] {
        let all = applicationWindows()
        let own = all.filter { $0.pid == application.pid }
        return own.isEmpty ? all.filter { application.bundleID != nil && $0.appRef.bundleID?.lowercased() == application.bundleID?.lowercased() } : own
    }
}
