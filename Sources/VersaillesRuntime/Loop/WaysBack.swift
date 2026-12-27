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
        /// Before it, whether the application of a page of the settings or of a folder ran. Nil when that is not known.
        var wasOpen: Bool?
        var context: StepGateContext
        /// How it left the sound, or the tab in front: looked at behind the request, which waits for neither.
        var soundLeft: Task<SoundLevel?, Never>?
        var tabLeft: Task<AccessibilitySnapshot?, Never>?
    }

    /// An application or a place brought to the front, kept once it was. `launchedSince`: nil when the application was open already.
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
            // Moved since, or not known to be where the last step left it: that is the person's.
            let left = await steps.last { Self.changesTheSound($0.action) }?.soundLeft?.value
            isBack = if let left { await dependencies.sound?.restore(sound, from: left) == true && isBack } else { false }
        }
        if let opening { isBack = await close(opening, with: dependencies.applications) && isBack }
        guard isBack else { return false }
        if let recent { dependencies.recentRequest.goBack(to: recent) }
        if let said { dependencies.recentRequest.conversation.forgetLast(said: said) }
        return true
    }

    /// Returns once it is seen how each step left things (read by tests).
    func settled() async {
        for step in steps { _ = (await step.soundLeft?.value, await step.tabLeft?.value) }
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
        if isOfTheOpening(step.action) { return true }
        // After the first of several, the next one is under way before it is seen where that one led.
        if Self.otherTab(step.action) != nil { return steps.filter { Self.otherTab($0.action) != nil }.count == 1 }
        // Kept once, before the first of them.
        if Self.changesTheSound(step.action) { return soundBefore != nil }
        if case .wait = step.action { return true }
        return false
    }

    /// The tab it was in.
    private func undo(_ step: Step, with dependencies: SessionCoordinator.Dependencies) async -> Bool {
        // Somewhere else, the same keys would do something else, and from another tab they lead to one the person was not in.
        guard let back = Self.otherTab(step.action), let left = await step.tabLeft?.value, let now = try? await dependencies.observer.readNow().snapshot,
              let app = step.context.focusedApp, app.pid == now.app.pid, Self.isTheTab(left, in: now) else { return false }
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

    /// Whether `now` shows the tab that `left` did, in the same window. False when it is not sure: the window does not tell which one it is,
    /// its tabs were not read, or another of them goes by the same name.
    static func isTheTab(_ left: AccessibilitySnapshot, in now: AccessibilitySnapshot) -> Bool {
        guard let window = left.windowIdentity, now.windowIdentity == window, now.app.pid == left.app.pid, FrontWindow.hasTheSameTitle(now, as: left),
              let tabs = TabStrip.main(of: TabStrip.read(in: now), inPageCounts: false)?.tabs, let front = tabs.first(where: TabStrip.isSelected)
        else { return false }
        func name(_ tab: ScreenElement) -> [String] { TabStrip.words(tab.title ?? tab.label ?? "") }
        let shown = name(front)
        // A tab says more than its title at times: that it plays, or how much memory it takes. An empty name begins any other.
        return tabs.filter { name($0).starts(with: shown) || shown.starts(with: name($0)) }.count == 1
    }

    /// How often what a step did is looked at, and how many times at most.
    private static let look = Duration.milliseconds(50), looks = 10

    /// The sound once it stopped moving: a key takes a moment to change it, and at an end of the scale it does not.
    static func soundLeft(after before: SoundLevel, in sound: any SoundLevelKeeping, clock: TextModelWaitClock) async -> SoundLevel? {
        var last: SoundLevel?
        for _ in 0..<looks {
            let now = await sound.level()
            if let now, now == last, now != before { return now }
            last = now
            guard (try? await clock.sleep(clock.now().advanced(by: look))) != nil else { return nil }
        }
        return last
    }

    /// The window once it shows another tab. Nil when that is never seen: two tabs with one title are not told apart.
    static func tabLeft(after before: AccessibilitySnapshot, seenBy observer: any Observer, clock: TextModelWaitClock) async -> AccessibilitySnapshot? {
        guard before.windowTitle != nil else { return nil }
        for _ in 0..<looks {
            if let now = await observer.glance()?.snapshot {
                guard now.app.pid == before.app.pid, now.windowIdentity == before.windowIdentity else { return nil }
                if now.windowTitle != nil, !FrontWindow.hasTheSameTitle(now, as: before) { return now }
            }
            guard (try? await clock.sleep(clock.now().advanced(by: look))) != nil else { return nil }
        }
        return nil
    }

    static func otherTab(_ action: Action) -> Action? {
        let line = try? action.line
        return [1, -1].first { TabCommands.actions(offset: $0).first.flatMap { try? $0.line } == line }.flatMap { TabCommands.actions(offset: -$0).first }
    }

    private func close(_ opening: Opening, with applications: (any ApplicationController)?) async -> Bool {
        guard let applications else { return false }
        // Closed since, or opened again by the person: that one is theirs.
        if opening.launchedSince != nil {
            guard opening.app.pid > 0, let open = try? await applications.runningApplications(), open.contains(where: { $0.pid == opening.app.pid }) else { return false }
        }
        // First, or closing the one in front would bring any other.
        if let before = opening.frontBefore, before.pid != opening.app.pid {
            do { try await applications.activate(before) } catch { return false }
        }
        guard let start = opening.launchedSince else { return true }
        do { try await applications.quit(opening.app, launchedSince: start) } catch { return false }
        return true
    }
}
