import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

struct SystemControlsTests {
    private actor Output {
        var requests: [Int] = []
        func set(_ value: Int) -> SettingResult {
            requests.append(value)
            return .changed
        }
    }

    @Test(arguments: ["volume-80", "dark-mode-on"])
    func modelCannotSendASettingAsAKey(_ key: String) async throws {
        let step = ActionStep(id: UUID(), action: try #require(Action(line: "press \(key)")), origin: .planner)
        guard case .block = await SafetyStepGate().evaluate(step: step, input: .init()) else {
            Issue.record("A model could change a setting")
            return
        }
    }

    private func said(_ words: String, answering result: SettingResult) async -> (asked: [Bool], spoken: [String]) {
        actor Asked {
            var all: [Bool] = []
            func add(_ dark: Bool) { all.append(dark) }
        }
        let asked = Asked(), voice = FakeVoiceIO()
        let session = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: TurnRouterEngine(settings: [.darkMode]), agent: AgentProcessIdentity(), isOfOnePress: true, log: { _ in }),
            controls: SystemControls(setDarkMode: {
                await asked.add($0)
                return result
            }),
            gate: SafetyStepGate(), executor: FakeStepExecutor(), observer: FakeObserver(),
            voice: voice, overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await session.runTurn(transcript: LoopTestFixtures.asked(words))
        let spoken = await voice.spokenTexts
        await session.stop()
        return (await asked.all, spoken)
    }

    @Test(arguments: [("ativa o modo escuro", true), ("turn on light mode", false)])
    func theAppearanceReachesItsControlAndSaysNothing(_ words: String, _ dark: Bool) async {
        let done = await said(words, answering: .changed)
        #expect(done.asked == [dark] && done.spoken.isEmpty)
    }

    @Test(arguments: [
        (SettingResult.already, SpokenMessages.alreadySo()),
        (.unavailable, appText("Não dá para mudar a aparência neste computador.", "The appearance can't be changed on this computer.")),
        (.failed, appText("Não consegui mudar a aparência.", "I couldn't change the appearance.")),
    ])
    func whatWasNotChangedIsSaid(_ result: SettingResult, _ message: String) async {
        #expect(await said("ativa o modo escuro", answering: result).spoken == [message])
    }

    /// "Automatic" that happens to be dark now would turn light at sunrise, so asking for dark still changes it.
    @Test func anAppearanceThatChangesByItselfIsNotYetTheOneAskedFor() async {
        var screen = (isDark: true, isAutomatic: true)
        func ask(_ dark: Bool) async -> SettingResult {
            await SystemControls.appearance(dark, read: { screen }, write: { screen = ($0, false) }, pause: {})
        }
        #expect(await ask(true) == .changed)
        #expect(screen == (true, false))
        #expect(await ask(true) == .already)
        #expect(await ask(false) == .changed)
        #expect(await SystemControls.appearance(true, read: { nil }, write: { _ in }, pause: {}) == .unavailable)
        // A write that never shows leaves "Automatic" as it was.
        screen = (false, true)
        #expect(await SystemControls.appearance(true, read: { screen }, write: { _ in screen.isAutomatic = false },
                                                undo: { screen = $0 }, pause: {}) == .failed)
        #expect(screen == (false, true))
        // Written and never read back.
        #expect(await SystemControls.appearance(true, read: { (false, false) }, write: { _ in }, pause: {}) == .failed)
    }

    @Test(arguments: [("coloca o volume em 20 por cento", 20), ("Versailles, volume em 50, por favor", 50)])
    func spokenVolumeGetsThroughTheGateWithoutAProvider(_ said: String, _ percent: Int) async {
        let output = Output()
        let voice = FakeVoiceIO()
        let session = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: TurnRouterEngine(settings: [.volume]), agent: AgentProcessIdentity(), isOfOnePress: true, log: { _ in }),
            controls: SystemControls(setVolume: { await output.set($0) }),
            gate: SafetyStepGate(), executor: FakeStepExecutor(), observer: FakeObserver(),
            voice: voice, overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await session.runTurn(transcript: LoopTestFixtures.asked(said))
        #expect(await output.requests == [percent])
        #expect(await voice.spokenTexts.isEmpty)
        await session.stop()
    }

    /// A system with no control of its own (Linux, today) keeps the way the request had before.
    @Test(arguments: ["coloca o volume em 20 por cento", "ativa o modo escuro"])
    func withNoControlTheRequestGoesToTheModel(_ said: String) async {
        let voice = FakeVoiceIO()
        let session = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: TurnRouterEngine(), agent: AgentProcessIdentity(), isOfOnePress: true, log: { _ in }),
            gate: SafetyStepGate(), executor: FakeStepExecutor(), observer: FakeObserver(),
            voice: voice, overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await session.runTurn(transcript: LoopTestFixtures.asked(said))
        // With no model connected, the model's way ends asking for its key.
        #expect(await voice.spokenTexts.first?.contains("Jev") == true)
        await session.stop()
    }
}
