import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

struct SystemControlsTests {
    private actor Output {
        var requests: [Int] = []
        func set(_ value: Int) -> SettingResult {
            requests.append(value)
            return .changed
        }
    }

    @Test(arguments: ["volume-80", "brightness-up", "dark-mode-on", "wifi-off"])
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

    @Test(arguments: [
        ("aumenta o brilho", BrightnessChange.up), ("decrease the brightness", .down), ("brilho em 30 por cento", .percent(30)),
    ])
    func theBrightnessReachesItsControlAndAScreenWithoutItIsSaid(_ words: String, _ change: BrightnessChange) async {
        actor Asked {
            var all: [BrightnessChange] = []
            func add(_ change: BrightnessChange) { all.append(change) }
        }
        for (result, message) in [(SettingResult.changed, nil), (.unavailable, appText("Essa tela não tem controle de brilho.", "This screen has no brightness control.")),
                                  (.failed, appText("Não consegui ajustar o brilho.", "I couldn't set the brightness."))] {
            let asked = Asked(), voice = FakeVoiceIO()
            let session = SessionCoordinator(dependencies: .init(
                router: InvokedRouter(engine: TurnRouterEngine(settings: [.brightness]), agent: AgentProcessIdentity(), isOfOnePress: true, log: { _ in }),
                controls: SystemControls(setBrightness: {
                    await asked.add($0)
                    return result
                }),
                gate: SafetyStepGate(), executor: FakeStepExecutor(), observer: FakeObserver(),
                voice: voice, overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
            await session.runTurn(transcript: LoopTestFixtures.asked(words))
            #expect(await asked.all == [change])
            #expect(await voice.spokenTexts == [message].compactMap { $0 })
            await session.stop()
        }
    }

    private final class Screen {
        var level: Float?
        /// Reads before a write shows.
        var lag: Int
        var writes: [Float] = []
        var pending: Float?
        init(_ level: Float?, lag: Int = 0) { (self.level, self.lag) = (level, lag) }
        func read() -> Float? {
            if let pending, lag == 0 { level = pending }
            if pending != nil { lag -= 1 }
            return level
        }
        func write(_ value: Float) -> Bool {
            writes.append(value)
            pending = value
            return true
        }
    }

    @Test func aSettingIsDoneOnlyWhenReadBack() async {
        func change(_ change: BrightnessChange, on screen: Screen) async -> SettingResult {
            await SystemControls.brightness(change, read: screen.read, write: screen.write, pause: {})
        }
        let slow = Screen(0.5, lag: 3)
        #expect(await change(.percent(30), on: slow) == .changed)
        #expect(slow.writes == [0.3])
        #expect(await change(.up, on: Screen(1)) == .already)
        #expect(await change(.down, on: Screen(0.5)) == .changed)
        #expect(await change(.percent(30), on: Screen(0.5, lag: 100)) == .failed)
        #expect(await change(.up, on: Screen(nil)) == .unavailable)
        #expect(await SystemControls.settle({ $0 }, read: { false }, write: { false }, pause: {}) == .failed)
    }

    /// A screen with a few levels of its own: what is written lands on one of them.
    private final class Stepped {
        let levels: [Float]
        var level: Float
        var writes = 0
        private let roundsDown: Bool
        init(_ count: Int, at level: Float, roundsDown: Bool = false) {
            levels = (0..<count).map { Float($0) / Float(count - 1) }
            (self.level, self.roundsDown) = (level, roundsDown)
        }
        func write(_ value: Float) -> Bool {
            writes += 1
            level = roundsDown ? levels.last { $0 <= value + 0.001 } ?? 0 : levels.min { abs($0 - value) < abs($1 - value) } ?? level
            return true
        }
        func change(_ change: BrightnessChange, saysItsLevels: Bool) async -> SettingResult {
            await SystemControls.brightness(change, levels: saysItsLevels ? levels : [],
                                            read: { self.level }, write: { self.write($0) }, pause: {})
        }
    }

    @Test(arguments: [true, false], [false, true])
    func aScreenOfElevenLevelsGoesOneOfItsOwnAndSaysItDid(saysItsLevels: Bool, roundsDown: Bool) async {
        let screen = Stepped(11, at: 0.5, roundsDown: roundsDown)
        #expect(await screen.change(.up, saysItsLevels: saysItsLevels) == .changed)
        #expect(abs(screen.level - 0.6) < 0.001)
        #expect(await screen.change(.down, saysItsLevels: saysItsLevels) == .changed)
        #expect(abs(screen.level - 0.5) < 0.001)
        // Nearer to where it is than to any other level.
        #expect(await screen.change(.percent(52), saysItsLevels: saysItsLevels) == .already)
        let top = Stepped(11, at: 1)
        #expect(await top.change(.up, saysItsLevels: saysItsLevels) == .already)
        #expect(top.writes == 0)
    }

    @Test(arguments: [true, false])
    func aNumberIsTheNearestLevelTheScreenHas(saysItsLevels: Bool) async {
        let coarse = Stepped(11, at: 0.5)
        #expect(await coarse.change(.percent(33), saysItsLevels: saysItsLevels) == .changed)
        #expect(abs(coarse.level - 0.3) < 0.001)
        let fine = Stepped(101, at: 0.5)
        #expect(await fine.change(.percent(33), saysItsLevels: saysItsLevels) == .changed)
        #expect(abs(fine.level - 0.33) < 0.001)
        #expect(await fine.change(.up, saysItsLevels: saysItsLevels) == .changed)
        #expect(abs(fine.level - 0.39) < 0.001)
    }

    /// Some monitors claim a hundred levels and keep ten.
    @Test func aScreenThatKeepsFewerLevelsThanItSaysStillDidWhatWasAsked() async {
        var level: Float = 0.5
        let claimed = (0...100).map { Float($0) / 100 }
        let result = await SystemControls.brightness(.percent(33), levels: claimed, read: { level }, write: {
            level = ($0 * 10).rounded() / 10
            return true
        }, pause: {})
        #expect(result == .changed)
        #expect(level == 0.3)
    }

    @Test func aScreenThatDoesNotMoveIsSaidSoAfterOneBiggerStep() async {
        var writes: [Float] = []
        let result = await SystemControls.brightness(.up, read: { 0.5 }, write: {
            writes.append($0)
            return true
        }, pause: {})
        #expect(result == .failed)
        #expect(writes == [0.5625, 0.625])
        // Far from what was asked, a screen that stayed put did not do it.
        #expect(await SystemControls.brightness(.percent(30), read: { 0.5 }, write: { _ in true }, pause: {}) == .failed)
        // A write the system refused is not excused by being near.
        #expect(await SystemControls.brightness(.percent(53), read: { 0.5 }, write: { _ in false }, pause: {}) == .failed)
    }

    /// What the computer was asked about Wi-Fi, with what had been said aloud by then.
    private actor Radio {
        var asked: [Bool] = [], saidBefore: [String] = [], openedSettings = 0
        let isOn: Bool?, result: SettingResult, canOpenSettings: Bool, hearsOffline: Bool
        init(isOn: Bool? = true, result: SettingResult = .changed, canOpenSettings: Bool = true, hearsOffline: Bool = true) {
            (self.isOn, self.result, self.canOpenSettings, self.hearsOffline) = (isOn, result, canOpenSettings, hearsOffline)
        }
        func set(_ on: Bool, after said: [String]) -> SettingResult {
            asked.append(on)
            saidBefore = said
            return result
        }
        func open() -> Bool {
            openedSettings += 1
            return canOpenSettings
        }
    }

    /// Every provider fails, as with no network: none of this may need one.
    private func said(_ words: String, to radio: Radio) async -> [String] {
        let voice = FakeVoiceIO()
        let offline = TurnRouterEngine(decisionProvider: FakeDecisionProvider(failure: .network("offline")),
                                       generator: FakeGeneratorProvider(failure: .network("offline")), settings: [.wifi])
        let session = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: offline, agent: AgentProcessIdentity(), isOfOnePress: true, log: { _ in }),
            controls: SystemControls(isWiFiOn: { radio.isOn }, setWiFi: { await radio.set($0, after: voice.spokenTexts) },
                                     showWiFiSettings: { await radio.open() }, hearsWithoutNetwork: { radio.hearsOffline }),
            gate: SafetyStepGate(), executor: FakeStepExecutor(), observer: FakeObserver(),
            voice: voice, overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await session.runTurn(transcript: LoopTestFixtures.asked(words))
        let spoken = await voice.spokenTexts
        await session.stop()
        return spoken
    }

    private let warning = appText("Vou desligar o Wi-Fi. Sem internet, faço só os pedidos que não usam a IA.",
                                  "I'm turning Wi-Fi off. Without internet, I can only do requests that don't use AI.")

    @Test(arguments: ["desliga o Wi-Fi", "turn off Wi-Fi"])
    func wifiGoesOffOnlyAfterTheWarningWasSaid(_ words: String) async {
        let radio = Radio()
        #expect(await said(words, to: radio) == [warning])
        #expect(await radio.asked == [false])
        #expect(await radio.saidBefore == [warning])
    }

    /// With nothing on this computer to hear with, asking aloud for Wi-Fi back would not work: the warning says so.
    @Test func withNothingHereToHearWithTheWarningSaysHowToComeBack() async {
        let back = appText("Para ligar de volta, use o menu do Wi-Fi: sem internet não consigo ouvir.",
                           "To turn it back on, use the Wi-Fi menu: without internet I can't hear you.")
        #expect(await said("desliga o Wi-Fi", to: Radio(hearsOffline: false)) == [warning + " " + back])
    }

    @Test(arguments: ["liga o Wi-Fi", "turn on Wi-Fi"])
    func wifiComesBackWithNoNetworkAndNothingToSay(_ words: String) async {
        let radio = Radio(isOn: false)
        #expect(await said(words, to: radio).isEmpty)
        #expect(await radio.asked == [true])
        #expect(await radio.openedSettings == 0)
    }

    @Test func nothingIsAnnouncedWhenThereIsNothingToTurnOff() async {
        #expect(await said("desliga o Wi-Fi", to: Radio(isOn: false, result: .already)) == [SpokenMessages.alreadySo()])
        #expect(await said("desliga o Wi-Fi", to: Radio(isOn: nil, result: .unavailable))
            == [appText("Este computador não tem Wi-Fi.", "This computer has no Wi-Fi.")])
    }

    /// A system that wants an administrator: its own page is where the person can do it.
    @Test func whatTheSystemDoesNotLetChangeOpensItsSettings() async {
        let radio = Radio(isOn: false, result: .failed)
        #expect(await said("liga o Wi-Fi", to: radio)
            == [appText("Não consegui mudar o Wi-Fi daqui. Abri os ajustes de Wi-Fi.", "I couldn't change Wi-Fi from here. I opened the Wi-Fi settings.")])
        #expect(await radio.openedSettings == 1)
        #expect(await said("liga o Wi-Fi", to: Radio(isOn: false, result: .failed, canOpenSettings: false))
            == [appText("Não consegui ligar o Wi-Fi.", "I couldn't turn Wi-Fi on.")])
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
    @Test(arguments: ["coloca o volume em 20 por cento", "aumenta o brilho", "ativa o modo escuro", "desliga o Wi-Fi"])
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
