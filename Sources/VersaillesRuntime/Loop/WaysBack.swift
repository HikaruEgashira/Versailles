import Foundation
import VersaillesCore
import VersaillesPlatform

/// What a turn did on this computer by itself, with what it takes to go back from it: kept before each step, since a request that runs at a
/// short pause may turn out to be half of another (`RequestAtAPause.Rest.instead`).
///
/// It outlives the session: on the Mac each call has its own, and what is said after the pause may be for nobody here.
struct WaysBack: Sendable {
    struct Step: Sendable {
        var action: Action
        /// Before it, for a key that changes it.
        var sound: SoundLevel?
        var context: StepGateContext
    }

    /// An application or a place brought to the front. `launchedSince`: nil when the application was open already.
    struct Opening: Sendable {
        var app: AppRef
        var launchedSince: Date?
        var frontBefore: AppRef?
    }

    var steps: [Step] = []
    var opening: Opening?
    /// The window in front was put in its place with no step (`WindowPlace.place`), and nobody kept where it was.
    var leavesAWindowPlaced = false
    /// What the words of the next request may go on from, as it was.
    var recent: RecentRequest.Moment?
    var said: String?

    /// The application of a page of the settings or of a folder, which open by their address.
    static func application(of url: URL) -> String? {
        url.scheme == "x-apple.systempreferences" ? "com.apple.systempreferences" : url.isFileURL ? CommandGrammar.fileManagerBundleID : nil
    }

    static func changesTheSound(_ action: Action) -> Bool {
        guard case let .press(combo) = action else { return false }
        return [KeyName.volumeUp, .volumeDown, .volumeMute].contains { $0.rawValue == combo.key }
    }

    /// Everything back as it was before the turn, the last step first. False when something has no way back or did not go: nothing is
    /// tried when it is known from the start.
    func takeBack(with dependencies: SessionCoordinator.Dependencies) async -> Bool {
        // None is moved from here on (`MenuCommandPressing.keepWindow`).
        await dependencies.executor.forgetWindows()
        guard !leavesAWindowPlaced, steps.allSatisfy(hasAWayBack) else { return false }
        var isBack = true
        for step in steps.reversed() where Self.otherTab(step.action) != nil {
            guard isBack else { return false }
            isBack = await undo(step, with: dependencies)
        }
        if let sound = soundBefore {
            isBack = await dependencies.sound?.restore(sound) == true && isBack
        }
        if let opening { isBack = await close(opening, with: dependencies.applications) && isBack }
        guard isBack else { return false }
        if let recent { dependencies.recentRequest.goBack(to: recent) }
        if let said { dependencies.recentRequest.conversation.forgetLast(said: said) }
        return true
    }

    private var soundBefore: SoundLevel? { steps.first { Self.changesTheSound($0.action) }?.sound }

    private func isOfTheOpening(_ action: Action) -> Bool {
        guard let opening else { return false }
        return switch action {
        // Its window goes with an application that this turn started, and stays in its new place with one that was open.
        case let .press(combo) where WindowPlace(combo) != nil: opening.launchedSince != nil
        case .openApplication, .openURL: true
        // The keys of a folder, in the Finder this same turn brought.
        case .press: steps.first.map { if case .openApplication = $0.action { true } else { false } } == true
        default: false
        }
    }

    private func hasAWayBack(_ step: Step) -> Bool {
        if isOfTheOpening(step.action) || Self.otherTab(step.action) != nil { return true }
        // Kept once, before the first of them.
        if Self.changesTheSound(step.action) { return soundBefore != nil }
        if case .wait = step.action { return true }
        return false
    }

    /// The tab it was in.
    private func undo(_ step: Step, with dependencies: SessionCoordinator.Dependencies) async -> Bool {
        // Somewhere else, the same keys would do something else.
        guard let back = Self.otherTab(step.action), let now = try? await dependencies.observer.readNow().snapshot,
              let app = step.context.focusedApp, app.pid == now.app.pid else { return false }
        let undoing = ActionStep(id: UUID(), action: back, origin: .fastPath)
        var context = step.context
        (context.snapshot, context.now, context.resolvedElement, context.stepProvenance) = (now, Date(), nil, nil)
        guard case .allow = await dependencies.gate.evaluate(step: undoing, context: context) else { return false }
        if let confirm = dependencies.confirmPresent, !(await confirm()) { return false }
        let result = await dependencies.executor.executeStep(
            undoing, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: app, openURLWith: nil, scrollPoint: nil)
        await dependencies.journal.record(result)
        return result.outcome == .success
    }

    private static func otherTab(_ action: Action) -> Action? {
        let line = try? action.line
        return [1, -1].first { TabCommands.actions(offset: $0).first.flatMap { try? $0.line } == line }.flatMap { TabCommands.actions(offset: -$0).first }
    }

    private func close(_ opening: Opening, with applications: (any ApplicationController)?) async -> Bool {
        guard let applications else { return false }
        // First, or closing the one in front would bring any other.
        if let before = opening.frontBefore, before.pid != opening.app.pid {
            do { try await applications.activate(before) } catch { return false }
        }
        guard let start = opening.launchedSince else { return true }
        let open = try? await applications.runningApplications().first { $0.bundleID == opening.app.bundleID }
        guard let app = opening.app.pid > 0 ? opening.app : open else { return true }
        do { try await applications.quit(app, launchedSince: start) } catch { return false }
        return true
    }
}
