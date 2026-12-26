import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private struct Catalog: FastPathApplicationResolving {
    static let apps = [("Safari", "com.apple.Safari"), ("Senhas", "com.apple.Passwords")]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.apps.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }.map { FastPathApplication(displayName: $0.0, bundleID: $0.1) }
    }
}

/// The model asks to bring forward a program that is not running.
@Suite("Executor: activating a program that is closed", .timeLimit(.minutes(5)))
struct ActivateClosedApplicationTests {
    private func activate(_ app: AppRef, running: [AppRef] = []) async -> (ActionExecutionResult, FakeApplicationController) {
        let apps = FakeApplicationController(runningApplications: running)
        let executor = ActionExecutor(
            input: FakeInputDriver(), applications: apps, accessibility: FakeAccessibilityReader(),
            eventBus: EventBus(), configuration: ActionExecutorConfiguration(), applicationResolver: Catalog(),
            clock: RecordingClock(), style: { ActionStyle(typingMode: .fastTyping, visibility: .background) }
        )
        let result = await executor.executeStep(
            ActionStep(id: UUID(), action: .activate(app), origin: .planner),
            approvedTarget: nil, approvedDropTarget: nil, approvedApplication: nil
        )
        return (result, apps)
    }

    @Test("closed and installed, it is opened", arguments: [nil, "com.apple.Safari"] as [String?])
    func closed(bundleID: String?) async {
        let (result, apps) = await activate(AppRef(bundleID: bundleID, name: "Safari", pid: 0))
        #expect(result.outcome == .success)
        #expect(apps.recordedOpenedApplications() == ["com.apple.Safari"])
        #expect(result.openedApplication?.bundleID == "com.apple.Safari")
        #expect(result.openedApplicationWasRunning == false)
    }

    @Test func openItIsOnlyBroughtForward() async {
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 7)
        let (result, apps) = await activate(safari, running: [safari])
        #expect(result.outcome == .success)
        #expect(apps.recordedActivatedApplications() == [safari] && apps.recordedOpenedApplications().isEmpty)
        #expect(result.openedApplication == nil)
    }

    @Test func notInstalledItFailsAndSaysWhy() async {
        let (result, apps) = await activate(AppRef(bundleID: nil, name: "Zimbro", pid: 0))
        #expect(result.outcome != .success && "\(result.outcome)".contains("Zimbro"))
        #expect(apps.recordedOpenedApplications().isEmpty)
    }

    /// Opening it is asked about first, and activating never is: this way round stays closed.
    @Test func whatIsAskedAboutBeforeOpeningIsNotOpenedThisWay() async {
        let (result, apps) = await activate(AppRef(bundleID: nil, name: "Senhas", pid: 0))
        #expect(result.outcome != .success)
        #expect(apps.recordedOpenedApplications().isEmpty)
    }
}
