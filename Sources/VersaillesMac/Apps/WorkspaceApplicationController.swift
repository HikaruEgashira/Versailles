import AppKit
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Pure helpers for validating and sorting application references without touching `NSWorkspace`.
public enum ApplicationResolutionHelper: Sendable {
    /// Returns whether an input string looks like a reverse-DNS bundle identifier.
    public static func looksLikeBundleID(_ identifier: String) -> Bool {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(" ") else { return false }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty }
    }

    /// Validates that a URL has a non-empty scheme before opening it via `NSWorkspace`.
    public static func validateURL(_ url: URL) throws {
        guard let scheme = url.scheme, !scheme.isEmpty else {
            throw VersaillesError.invalidInput("URL must include a scheme: \(url.absoluteString)")
        }
    }

    /// Outcome of comparing a running process found by PID against an expected `AppRef`.
    public enum PIDMatchResult: Equatable, Sendable {
        case match
        case mismatch(reason: String)
    }

    /// Verifies that a live process found by PID matches the expected bundle ID (or name when bundle ID is absent).
    public static func verifyPIDIdentity(
        expected: AppRef,
        actualBundleID: String?,
        actualName: String?
    ) -> PIDMatchResult {
        if let expectedBundle = expected.bundleID, !expectedBundle.isEmpty {
            guard let actualBundleID, actualBundleID == expectedBundle else {
                let found = actualBundleID ?? actualName ?? "<unknown>"
                return .mismatch(
                    reason: "PID \(expected.pid) belongs to '\(found)', expected bundle '\(expectedBundle)'"
                )
            }
            return .match
        }

        let expectedName = expected.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !expectedName.isEmpty {
            guard let actualName, actualName.caseInsensitiveCompare(expectedName) == .orderedSame else {
                let found = actualName ?? actualBundleID ?? "<unknown>"
                return .mismatch(
                    reason: "PID \(expected.pid) belongs to '\(found)', expected '\(expectedName)'"
                )
            }
        }
        return .match
    }

    /// Normalizes and deterministically sorts running applications by name then PID.
    public static func sortedApps(_ apps: [AppRef]) -> [AppRef] {
        apps.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.pid < rhs.pid
        }
    }
}

/// Manages macOS applications via `NSWorkspace`.
public final class WorkspaceApplicationController: ApplicationController, @unchecked Sendable {
    private let workspace: NSWorkspace
    private let searchRoots: [URL]
    private let windows: AppWindowReturning

    /// - Parameter searchRoots: Folders searched when LaunchServices does not know the app. Defaults to
    ///   the standard application folders, including `~/Applications`.
    /// - Parameter windows: What an application that was already running is asked for its window, with fakes for tests.
    public init(workspace: NSWorkspace = .shared, searchRoots: [URL] = InstalledApplicationScanner.defaultRoots,
                windows: AppWindowReturning = .live) {
        self.workspace = workspace
        self.searchRoots = searchRoots
        self.windows = windows
    }

    /// Opens an application by bundle identifier, absolute `.app` path, or display name.
    ///
    /// One that is running with no window in sight is asked for its window first, as a click on its Dock icon does (`AXAppWindows.reopen`),
    /// and only when none comes, for its own "New Window" item. A minimized window comes back. False, with the sentence of no window, when it
    /// has none after that: nothing is left half done.
    public func open(application: String) async throws -> AppRef {
        try Task.checkCancellation()
        let trimmed = application.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VersaillesError.invalidInput("Application name must not be empty")
        }

        guard let appURL = resolveApplicationURL(for: trimmed) else {
            throw VersaillesError.invalidInput(ApplicationOpenFailure.notFoundReason(trimmed))
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        // Whether it had already finished launching before: one still starting up gets its window by itself, like a newly launched one.
        let bundleID = Bundle(url: appURL)?.bundleIdentifier
        let wasRunning = bundleID.map {
            Self.isAlreadyRunning(NSRunningApplication.runningApplications(withBundleIdentifier: $0).map {
                ($0.isTerminated, $0.isFinishedLaunching)
            })
        } ?? false
        let opened: NSRunningApplication
        do {
            opened = try await workspace.openApplication(at: appURL, configuration: config)
        } catch is CancellationError {
            throw VersaillesError.cancelled
        } catch {
            throw VersaillesError.providerUnavailable(
                ApplicationOpenFailure.launchFailedReason(trimmed, detail: error.localizedDescription)
            )
        }
        // Already running: `openApplication` only brought it forward. Menu-bar apps (`activationPolicy != .regular`, e.g. Raycast, 1Password)
        // have no normal window to wait for and follow `main` directly.
        if Self.shouldEnsureWindow(wasRunning: wasRunning, activationPolicy: opened.activationPolicy) {
            try await windows.ensureWindow(of: Self.makeAppRef(from: opened, fallbackName: trimmed), named: trimmed)
        }
        return Self.makeAppRef(from: opened, fallbackName: trimmed)
    }

    /// Whether any instance was already running and finished launching (one still launching must not be reopened or asked for a second window).
    static func isAlreadyRunning(_ instances: [(isTerminated: Bool, isFinishedLaunching: Bool)]) -> Bool {
        instances.contains { !$0.isTerminated && $0.isFinishedLaunching }
    }

    /// Menu-bar apps (`activationPolicy != .regular`) never get a window wait, a "New Window" press, or a no-window failure.
    static func shouldEnsureWindow(wasRunning: Bool, activationPolicy: NSApplication.ActivationPolicy) -> Bool {
        wasRunning && activationPolicy == .regular
    }

    /// Opens a URL in its default macOS handler.
    public func open(url: URL) async throws {
        try Task.checkCancellation()
        try ApplicationResolutionHelper.validateURL(url)

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        do {
            _ = try await workspace.open(url, configuration: config)
        } catch is CancellationError {
            throw VersaillesError.cancelled
        } catch {
            throw VersaillesError.providerUnavailable("Failed to open URL '\(url.absoluteString)': \(error.localizedDescription)")
        }
    }

    /// Opens a URL with `application` when it is one of the apps macOS lists for that URL (a browser for
    /// `https`), otherwise in the URL's default handler. The app comes to the front with the URL.
    public func open(url: URL, with application: AppRef) async throws {
        try Task.checkCancellation()
        try ApplicationResolutionHelper.validateURL(url)
        guard let appURL = handlerURL(for: url, application: application) else {
            try await open(url: url)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await workspace.open([url], withApplicationAt: appURL, configuration: config)
        } catch is CancellationError {
            throw VersaillesError.cancelled
        } catch {
            throw VersaillesError.providerUnavailable(
                "Failed to open URL '\(url.absoluteString)' with \(application.name): \(error.localizedDescription)"
            )
        }
    }

    /// The bundle of `application` (found by its running process, else by bundle identifier) when macOS lists
    /// it among the apps that open `url`; nil otherwise, and the URL goes to its default handler.
    func handlerURL(for url: URL, application: AppRef) -> URL? {
        let running = workspace.runningApplications.first { $0.processIdentifier == application.pid && !$0.isTerminated }
        let byBundleID = application.bundleID.flatMap { workspace.urlForApplication(withBundleIdentifier: $0) }
        guard let appURL = running?.bundleURL ?? byBundleID else { return nil }
        let handlers = Set(workspace.urlsForApplications(toOpen: url).map(\.standardizedFileURL))
        return handlers.contains(appURL.standardizedFileURL) ? appURL : nil
    }

    /// Activates an already running application matching PID, bundle ID or name.
    ///
    /// Fails with `VersaillesError.invalidInput` if `app.pid` is currently owned by a different app.
    public func activate(_ app: AppRef) async throws {
        try Task.checkCancellation()
        guard let target = try findRunningApplication(matching: app) else {
            throw VersaillesError.invalidInput("Application is not running: \(app.name)")
        }
        guard !target.isTerminated else {
            throw VersaillesError.invalidInput("Application is terminated: \(app.name)")
        }
        guard target.activate() else {
            throw VersaillesError.providerUnavailable("Failed to activate application: \(app.name)")
        }
    }

    /// As Command-Q.
    public func quit(_ app: AppRef, launchedSince start: Date) async throws {
        guard app.pid > 0, let target = try findRunningApplication(matching: app), target.processIdentifier == app.pid, !target.isTerminated else {
            throw VersaillesError.invalidInput("Application is not running: \(app.name)")
        }
        guard let launched = target.launchDate, launched >= start else {
            throw VersaillesError.invalidInput("Application was running already: \(app.name)")
        }
        guard target.terminate() else {
            throw VersaillesError.providerUnavailable("Failed to quit application: \(app.name)")
        }
    }

    /// Returns regular user-visible running applications sorted by name then PID.
    public func runningApplications() async throws -> [AppRef] {
        try Task.checkCancellation()
        let apps = workspace.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { Self.makeAppRef(from: $0, fallbackName: $0.bundleIdentifier ?? "pid-\($0.processIdentifier)") }
        return ApplicationResolutionHelper.sortedApps(apps)
    }

    private func resolveApplicationURL(for identifier: String) -> URL? {
        let fileManager = FileManager.default
        if identifier.hasPrefix("/") || identifier.hasSuffix(".app") {
            let url = URL(fileURLWithPath: identifier)
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
        }

        if let url = workspace.urlForApplication(withBundleIdentifier: identifier) {
            return url
        }

        if let runningURL = workspace.runningApplications.first(where: {
            !$0.isTerminated && RunningApplicationName.matches($0, name: identifier)
        })?.bundleURL {
            return runningURL
        }

        // LaunchServices only knows apps it has registered. An app the scanner found by folder (for
        // example one just copied into ~/Applications) is looked up here by its own Info.plist.
        return Self.findBundle(identifier: identifier, in: searchRoots, fileManager: fileManager)
    }

    /// Finds an `.app` in `roots` (and one level of plain subfolders) whose file name, bundle identifier
    /// or display names equal `identifier`, ignoring case. Earlier roots win.
    static func findBundle(identifier: String, in roots: [URL], fileManager: FileManager = .default) -> URL? {
        let fileName = identifier.hasSuffix(".app") ? identifier : "\(identifier).app"
        let wanted = identifier.hasSuffix(".app") ? String(identifier.dropLast(4)) : identifier
        func matches(_ app: URL) -> Bool {
            if app.lastPathComponent.caseInsensitiveCompare(fileName) == .orderedSame { return true }
            guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { return false }
            if let bundleID = plist["CFBundleIdentifier"] as? String,
               bundleID.caseInsensitiveCompare(wanted) == .orderedSame { return true }
            let names = ApplicationDisplayName.resolve(bundleURL: app, infoPlist: plist)
            return ([names.display] + names.alternates).contains { $0.caseInsensitiveCompare(wanted) == .orderedSame }
        }
        func children(_ folder: URL) -> [URL] {
            (try? fileManager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )) ?? []
        }
        for root in roots {
            let entries = children(root)
            if let hit = entries.first(where: { $0.pathExtension.lowercased() == "app" && matches($0) }) { return hit }
            for folder in entries where folder.pathExtension.lowercased() != "app" {
                if let hit = children(folder).first(where: { $0.pathExtension.lowercased() == "app" && matches($0) }) {
                    return hit
                }
            }
        }
        return nil
    }

    private func findRunningApplication(matching app: AppRef) throws -> NSRunningApplication? {
        if let byPID = NSRunningApplication(processIdentifier: app.pid), !byPID.isTerminated {
            let match = ApplicationResolutionHelper.verifyPIDIdentity(
                expected: app,
                actualBundleID: byPID.bundleIdentifier,
                actualName: RunningApplicationName.localized(byPID)
            )
            if case let .mismatch(reason) = match {
                throw VersaillesError.invalidInput("Cannot activate recycled PID: \(reason)")
            }
            return byPID
        }
        if let bundleID = app.bundleID,
           let byBundle = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { !$0.isTerminated }) {
            return byBundle
        }
        return workspace.runningApplications.first { running in
            !running.isTerminated && RunningApplicationName.matches(running, name: app.name)
        }
    }

    private static func makeAppRef(from running: NSRunningApplication, fallbackName: String) -> AppRef {
        AppRef(
            bundleID: running.bundleIdentifier,
            name: RunningApplicationName.localized(running) ?? fallbackName,
            pid: running.processIdentifier
        )
    }
}
