import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// An application that is running with no window in sight: the place of its window asks for one first (the same as "abre X"), and only
/// then moves it. A program that lives in the tray or a Mac app closed to the Dock has no window to move otherwise.
@Suite("A window of an application that is running with none")
struct WindowWithoutWindowTests {
    private static func app(_ name: String, _ id: String) -> InstalledApp {
        InstalledApp(displayName: name, bundleID: id, path: "/Applications/\(name).app", alternateNames: [])
    }

    private static let installed = InstalledAppsCatalog(initialApps: [
        app("Lumora", "com.example.lumora"), app("Terminal", "com.example.terminal"),
    ])

    private static let front = AppRef(bundleID: "com.example.lumora", name: "Lumora", pid: 7)
    private static let terminal = AppRef(bundleID: "com.example.terminal", name: "Terminal", pid: 9)

    private static func screen(front: AppRef) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: front, windowTitle: "projeto", elements: [
            ScreenElement(id: ElementID(rawValue: "e1"), role: .textArea, rawRole: "AXTextArea", label: "Texto", isFocused: true, app: front),
        ], capturedAt: Date(timeIntervalSince1970: 0), focusedElement: ElementID(rawValue: "e1"))
    }

    /// A menu of the Mac that answers whether the app has a window from a queue: one answer per question, the last repeating for ever.
    private actor WindowlessMenu: MenuCommandPressing {
        private var answers: [Bool]
        private(set) var moved: [WindowPlace] = [], asked: [AppRef] = [], hasWindowAsked: [AppRef] = []
        init(_ answers: [Bool]) { self.answers = answers }
        func hasWindow(of app: AppRef) async -> Bool? {
            hasWindowAsked.append(app)
            guard !answers.isEmpty else { return nil }
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
        func mayPlaceWindow(of app: AppRef) async -> Bool { true }
        func movesWindowsFirst(of app: AppRef) async -> Bool { true }
        func moveWindow(of app: AppRef, to place: WindowPlace) async -> Bool? {
            moved.append(place)
            return true
        }
        func keepWindow(of app: AppRef, at place: WindowPlace, isThere: Bool) async -> Bool { false }
        func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async throws -> MenuCommandOutcome {
            asked.append(app)
            return .notPressed
        }
    }

    private func route(_ request: String, menu: WindowlessMenu, front: AppRef, on system: HostSystem = .mac) async throws -> RouteDecision {
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: Self.installed, system: system), generator: generator,
                                      plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: system == .windows, isLinux: system == .linux)))
        engine.citedApplications = CitedApplicationFinder(applications: Self.installed, openBundleIDs: { ["com.example.lumora", "com.example.terminal"] })
        engine.menuCommand = menu
        var transcript = RoutingFixtures.transcript(request)
        transcript.origin = .typed
        return try await engine.route(transcript: transcript, snapshot: Self.screen(front: front), screenImage: nil,
                                      context: RouterSessionContext(sessionOpen: true), speculated: nil)
    }

    @Test("The window in front of an app with none is not pressed by the menu: the loop gets a window first")
    func routerLeavesPlacementToTheLoop() async throws {
        let menu = WindowlessMenu([false])
        let decision = try await route("agora põe na esquerda", menu: menu, front: Self.front)
        guard case let .steps(steps, _, route) = decision else { Issue.record("not local"); return }
        #expect(route == .local && steps.count == 1)
        #expect(try steps[0].action.line(on: .mac) == "press ctrl+fn+left")
        let (moved, asked) = (await menu.moved, await menu.asked)
        #expect(moved.isEmpty && asked.isEmpty)
    }

    private final class FailingOpenApplications: ApplicationController, @unchecked Sendable {
        let base: FakeApplicationController
        let error: Error
        init(base: FakeApplicationController, error: Error) { (self.base, self.error) = (base, error) }
        func open(application: String) async throws -> AppRef { throw error }
        func open(url: URL) async throws { try await base.open(url: url) }
        func open(url: URL, with application: AppRef) async throws { try await base.open(url: url, with: application) }
        func activate(_ app: AppRef) async throws { try await base.activate(app) }
        func quit(_ app: AppRef, launchedSince start: Date) async throws { try await base.quit(app, launchedSince: start) }
        func perform(_ command: WindowsCommand, in app: AppRef) async throws { try await base.perform(command, in: app) }
        func runningApplications() async throws -> [AppRef] { try await base.runningApplications() }
    }

    @Test("The executor asks a running app with no window for one by its identifier, then places it")
    func executorGetsAWindowFirst() async throws {
        // The first question is about the app with no window; the second, after it was asked for one, finds the window there.
        let menu = WindowlessMenu([false, true])
        let applications = FakeApplicationController(runningApplications: [Self.front])
        let reader = FakeAccessibilityReader(snapshots: [Self.screen(front: Self.front)], frontmost: Self.front)
        let executor = ActionExecutor(
            input: FakeInputDriver(), applications: applications, accessibility: reader,
            clock: RecordingClock(), menuCommand: menu, style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: .mac)
        let combo = try #require(WindowPlace.left.keys(on: .mac))
        let step = ActionStep(id: UUID(), action: .press(combo), origin: .fastPath,
                              provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1))
        let result = await executor.executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: Self.front)
        #expect(result.outcome == .success, "\(result.outcome)")
        #expect(applications.recordedOpenedApplications() == ["com.example.lumora"])
        #expect(await menu.moved == [.left])
    }

    @Test("An open failure other than no window keeps the placement failure, and noWindow names the app instead of its identifier")
    func ensureAWindowErrorMapping() async throws {
        let combo = try #require(WindowPlace.left.keys(on: .mac))
        let step = ActionStep(id: UUID(), action: .press(combo), origin: .fastPath,
                              provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1))
        let reader = FakeAccessibilityReader(snapshots: [Self.screen(front: Self.front)], frontmost: Self.front)

        let notFound = FailingOpenApplications(
            base: FakeApplicationController(runningApplications: [Self.front]),
            error: VersaillesError.invalidInput(ApplicationOpenFailure.notFoundReason("com.example.lumora")))
        let notFoundExecutor = ActionExecutor(
            input: FakeInputDriver(), applications: notFound, accessibility: reader,
            clock: RecordingClock(), menuCommand: WindowlessMenu([false]), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: .mac)
        let notFoundResult = await notFoundExecutor.executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: Self.front)
        if case let .failed(reason) = notFoundResult.outcome {
            #expect(ActionExecutor.windowNotPlaced(reason) == .left, "\(reason)")
        } else {
            Issue.record("expected noWindowCommand(.left), got \(notFoundResult.outcome)")
        }

        let noWindow = FailingOpenApplications(
            base: FakeApplicationController(runningApplications: [Self.front]),
            error: VersaillesError.providerUnavailable(ApplicationOpenFailure.noWindowReason("com.example.lumora")))
        let noWindowExecutor = ActionExecutor(
            input: FakeInputDriver(), applications: noWindow, accessibility: reader,
            clock: RecordingClock(), menuCommand: WindowlessMenu([false]), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: .mac)
        let noWindowResult = await noWindowExecutor.executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: Self.front)
        #expect(noWindowResult.outcome == .failed(reason: ApplicationOpenFailure.noWindowReason("Lumora")), "\(noWindowResult.outcome)")
    }

    @Test("A place of a window that never comes is not pressed, and the person is told in one sentence")
    func noWindowIsTold() async throws {
        let menu = WindowlessMenu([false])
        let applications = FakeApplicationController(runningApplications: [Self.front])
        let reader = FakeAccessibilityReader(snapshots: [Self.screen(front: Self.front)], frontmost: Self.front)
        let executor = ActionExecutor(
            input: FakeInputDriver(), applications: applications, accessibility: reader,
            clock: RecordingClock(), menuCommand: menu, style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: .mac)
        let combo = try #require(WindowPlace.right.keys(on: .mac))
        let step = ActionStep(id: UUID(), action: .press(combo), origin: .fastPath,
                              provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1))
        let result = await executor.executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: Self.front)
        guard case let .failed(reason) = result.outcome else { Issue.record("not a failure: \(result.outcome)"); return }
        #expect(reason.hasPrefix(ApplicationOpenFailure.noWindowPrefix))
        let (moved, asked) = (await menu.moved, await menu.asked)
        #expect(moved.isEmpty && asked.isEmpty)
        #expect(ApplicationOpenFailure.userMessage(appName: "Terminal", reason: reason, preferredLanguages: ["pt-BR"]) == "O Terminal está aberto, mas não abriu uma janela.")
    }

    @Test("An app that is not the one in front and has no window is opened first, then placed: the same on all three systems")
    func openingThenPlacingWithoutAWindow() async throws {
        let menu = WindowlessMenu([false])
        for system in HostSystem.allCases {
            let decision = try await route("abre o Terminal na direita", menu: menu, front: Self.front, on: system)
            guard case let .steps(steps, _, route) = decision else { Issue.record("not local on \(system)"); continue }
            #expect(route == .local && steps.count == 2)
            let combo = try #require(WindowPlace.right.keys(on: system))
            #expect(steps.compactMap { try? $0.action.line(on: system) } == ["open \"Terminal\"", try Action.press(combo).line(on: system)])
        }
        // The app that is not in front is opened by its own step: the menu of what is in front is never asked.
        let (moved, asked, hasWindowAsked) = (await menu.moved, await menu.asked, await menu.hasWindowAsked)
        #expect(moved.isEmpty && asked.isEmpty && hasWindowAsked.isEmpty)
    }

    @Test("A request that does not touch the front window never asks whether it has one")
    func unrelatedTurnDoesNotAskHasWindow() async throws {
        let menu = WindowlessMenu([true])
        _ = try await route("que horas são", menu: menu, front: Self.front)
        #expect(await menu.hasWindowAsked.isEmpty)
    }
}
