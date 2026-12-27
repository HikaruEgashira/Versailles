import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesMac
@testable import VersaillesRuntime

/// The shortcut held with something going on already: whoever holds it speaks, and is heard.
@Suite("The shortcut held over what goes on", .timeLimit(.minutes(5)))
@MainActor
struct HoldOverARequestTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private(set) var starts = 0, stops = 0, finishes = 0, isManual = false

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        func startListening(locale: String, format: AudioFormat) async throws { starts += 1 }
        func stopListening() async { stops += 1 }
        func setManualEndpointing(_ manual: Bool) async { isManual = manual }
        func finishUtterance() async { finishes += 1 }
        var isListeningNow: Bool { starts > stops }
        nonisolated func hear(_ text: String, sound: Bool = false) {
            let now = Date()
            var heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "t")
            if sound { heard.soundWhileSaid = true }
            continuation.yield(.userSpeechStarted)
            continuation.yield(.transcript(heard))
            continuation.yield(.endpointReached)
        }
    }

    /// The first request goes on until it is stopped.
    private actor Turns: InvocationTurnCoordinating {
        private(set) var said: [Transcript] = [], stoppedBy: [InterruptSource] = []
        private var goesOn: CheckedContinuation<Void, Never>?
        private let endless: Bool
        init(endless: Bool = true) { self.endless = endless }
        func runTurn(transcript: Transcript) async {
            said.append(transcript)
            guard endless, said.count == 1 else { return }
            await withCheckedContinuation { goesOn = $0 }
        }
        func interrupt() async {}
        func interrupt(source: InterruptSource) async {
            stoppedBy.append(source)
            goesOn?.resume()
            goesOn = nil
        }
    }
    private final class Session {}

    /// The keys, the pill and what opens after it, joined as the app joins them. A session ends when the test says so.
    @MainActor private final class App {
        let model = InvocationPanelModel(), turns: any InvocationTurnCoordinating
        private(set) var voices: [Voice] = [], calledOff = 0, closed = 0
        /// What was said since the press over the request is kept, until the next listening takes it.
        private var keepsSpeech = false
        private(set) var invocation: InvocationPanelController?
        private var session: Session?, time = ContinuousClock.now
        private(set) lazy var opening = NextOpening(invocation: { [weak self] in self?.invocation }, session: { [weak self] in self?.session })

        init(_ turns: any InvocationTurnCoordinating) { self.turns = turns }

        func open(hold holds: Bool = false, conversing: Bool = false) {
            let voice = Voice(), session = Session()
            opening.begins(held: holds)
            voices.append(voice)
            self.session = session
            let panel = InvocationPanelController(
                model: model, voice: CalledVoice(voice, origin: .shortcut), coordinator: turns, idleTimeout: UnexercisedClocks.idleTimeout,
                watchdogSleep: UnexercisedClocks.watchdogSleep, present: {},
                dismiss: { [weak self] in
                    self?.closed += 1
                    self?.opening.pillClosed()
                }, announce: { _ in }, presentForVoice: {})
            if conversing {
                panel.configureConversation(window: .seconds(60), soundPlaying: { true }, isRequest: { _, _ in false })
            }
            invocation = panel
            panel.open(mode: .unified, hold: holds)
            if holds { act(opening.hold.opened()) }
        }

        func sessionEnds() {
            guard let ending = session else { return }
            (session, invocation) = (nil, nil)
            opening.ended(ending)
        }

        @discardableResult func press() -> ShortcutHold.Action {
            let action = opening.hold.press(
                at: time, canHold: invocation?.isActive != true, requestWaits: invocation?.isWaitingForWords == true,
                requestGoesOn: invocation?.requestGoesOn == true, isListening: invocation?.isListeningForARequest == true,
                speechIsKept: keepsSpeech)
            switch action {
            case .open: open(hold: true)
            case .openInstead:
                keepsSpeech = true
                opening.replaceRequest(calledOff: {
                    self.calledOff += 1
                    self.keepsSpeech = false
                }, listen: {
                    self.keepsSpeech = false
                    self.open(hold: true)
                })
            case .join: invocation?.joinHold()
            default: break
            }
            return action
        }

        func release(after milliseconds: Int) {
            time += .milliseconds(milliseconds)
            act(opening.hold.release(at: time))
        }

        func anotherKey() { if opening.hold.cancel() == .leave { invocation?.leaveHold() } }

        private func act(_ action: ShortcutHold.Action) {
            switch action {
            case .passThrough:
                invocation?.leaveHold()
                invocation?.shortcutPressed()
            case let .end(release): invocation?.endHold(release)
            case .cancel: invocation?.cancel()
            default: break
            }
        }

        func listens(_ number: Int = 1) async {
            await waitWhile { self.voices.count < number }
            await waitWhile { await !self.voices[number - 1].isListeningNow }
        }
    }

    /// A request that goes on, made by voice.
    private func busy(_ turns: Turns) async -> App {
        let app = App(turns)
        app.open()
        await app.listens()
        app.voices[0].hear("abre o Notas")
        await waitWhile { await turns.said.isEmpty }
        await waitWhile { app.invocation?.requestGoesOn != true }
        return app
    }

    // MARK: - A request goes on

    @Test func holdingStopsTheRequestAndHearsTheNextOne() async {
        let turns = Turns(), app = await busy(turns)
        #expect(app.press() == .openInstead)
        #expect(app.invocation?.isActive == false, "the request is over at the press, not at the release")
        #expect(app.voices.count == 1, "and the one after it waits for its session")
        await waitWhile { await turns.stoppedBy.isEmpty }
        #expect(await turns.stoppedBy == [.heldShortcut])

        app.sessionEnds()
        await app.listens(2)
        #expect(app.invocation?.isHolding == true && app.model.listening == .held)
        app.release(after: 1_500)
        await waitWhile { await app.voices[1].finishes == 0 }
        app.voices[1].hear("não, é o site")
        await waitWhile { await turns.said.count < 2 }
        #expect(await turns.said.map(\.text) == ["abre o Notas", "não, é o site"])
        #expect(await turns.said.last?.origin == .shortcut)
        #expect(app.calledOff == 0 && app.voices.count == 2)
    }

    /// The session before takes its time to end, and the sentence was short.
    @Test func letGoBeforeTheListeningIsThereItIsHeardToo() async {
        let turns = Turns(), app = await busy(turns)
        app.press()
        app.release(after: 900)
        app.sessionEnds()
        await app.listens(2)
        await waitWhile { await app.voices[1].finishes == 0 }
        #expect(app.calledOff == 0)
    }

    /// The first request still ends, and the person speaks twice.
    @Test func pressedTwiceMeanwhileBothAreHeard() async {
        let app = await busy(Turns())
        app.press()
        app.release(after: 900)
        #expect(app.press() == .follow)
        app.sessionEnds()
        await app.listens(2)
        #expect(app.invocation?.isHolding == true, "the second is still being said")
        #expect(await app.voices[1].finishes == 0)
        app.release(after: 900)
        await waitWhile { await app.voices[1].finishes == 0 }
        #expect(app.calledOff == 0 && app.voices.count == 2, "both are one request")
    }

    @Test func aTapStopsTheRequestAndOpensNothing() async {
        let turns = Turns(), app = await busy(turns)
        app.press()
        app.release(after: 120)
        app.sessionEnds()
        await waitWhile { await turns.stoppedBy.isEmpty }
        #expect(app.voices.count == 1 && app.invocation == nil && app.calledOff == 1)
        #expect(!app.opening.replacesTyping && !app.opening.hold.isHolding)
        #expect(app.press() == .open, "the keys are free again")
    }

    @Test func aHoldRightAfterTheTapThatStoppedItIsHeard() async {
        let app = await busy(Turns())
        app.press()
        app.release(after: 120)
        #expect(app.press() == .reopen)
        app.sessionEnds()
        await app.listens(2)
        #expect(app.invocation?.isHolding == true && app.calledOff == 0)
    }

    // MARK: - The microphone is open already

    @Test func holdingGoesOnWithTheOpenListening() async {
        let turns = Turns(endless: false), app = App(turns)
        app.open()
        await app.listens()
        #expect(app.press() == .join)
        #expect(app.model.listening == .held && app.invocation?.isHolding == true)
        await waitWhile { await !app.voices[0].isManual }
        app.release(after: 1_500)
        await waitWhile { await app.voices[0].finishes == 0 }
        app.voices[0].hear("abre o Notas")
        await waitWhile { await turns.said.isEmpty }
        #expect(await turns.said.map(\.origin) == [.shortcut])
        #expect(app.voices.count == 1, "the same microphone, from the first word")
        #expect(await app.voices[0].starts == 1)
        #expect(await turns.stoppedBy.isEmpty)
    }

    /// In the conversation what is heard over music is nobody's request; with the hand on the shortcut it is.
    @Test func inAConversationTheHandSaysWhoseTheWordsAre() async {
        let turns = Turns(endless: false), app = App(turns)
        app.open(conversing: true)
        await app.listens()
        app.press()
        app.release(after: 1_500)
        await waitWhile { await app.voices[0].finishes == 0 }
        app.voices[0].hear("abre o Notas", sound: true)
        await waitWhile { await turns.said.isEmpty }
        let said = await turns.said
        #expect(said.count == 1 && said[0].origin == .shortcut && said[0].conversation == nil && said[0].soundWhileSaid == nil)
    }

    @Test func aTapOverTheListeningClosesItAsBefore() async {
        let turns = Turns(), app = App(turns)
        app.open()
        await app.listens()
        app.press()
        app.release(after: 120)
        await waitWhile { await app.voices[0].stops == 0 }
        #expect(await turns.said.isEmpty && app.voices.count == 1)
    }

    @Test func anotherKeyLeavesTheListeningAsItWas() async {
        let turns = Turns(endless: false), app = App(turns)
        app.open()
        await app.listens()
        let before = app.model.listening
        app.press()
        await waitWhile { await !app.voices[0].isManual }
        app.anotherKey()
        await waitWhile { await app.voices[0].isManual }
        #expect(app.model.listening == before && app.invocation?.isHolding == false && app.invocation?.isListeningForARequest == true)
        app.release(after: 1_500)
        #expect(await app.voices[0].finishes == 0 && app.closed == 0)
    }

    // MARK: - What the next request knows

    /// The session of the pill ends right after the stop, and the next one is another: what was asked must be in time for it.
    @Test func theNextSessionKnowsWhatWasStopped() async throws {
        let recent = RecentRequest(), executor = NeverDone()
        func session() -> SessionCoordinator {
            SessionCoordinator(dependencies: .init(
                router: WaitsRouter(), gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: Desk(), voice: VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(), speechToText: FakeSpeechToText())),
                overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus(), recentRequest: recent))
        }
        let first = session(), app = App(InvocationCoordinatorAdapter(session: first))
        app.open()
        await app.listens()
        app.voices[0].hear("abre o Notas")
        await waitWhile { await !executor.isDoing }
        app.press()
        await waitWhile { await first.state != .idle }
        await first.stop()
        let last = try #require(recent.conversation.exchanges(now: ContinuousClock.now).last)
        #expect(last.said == "abre o Notas" && last.wasStopped)
    }
}

private struct WaitsRouter: TurnRouter {
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        .local(steps: [ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner)])
    }
}

private actor NeverDone: StepExecutor {
    private(set) var isDoing = false
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        isDoing = true
        try? await Task.sleep(for: .seconds(86_400))
        return ActionExecutionResult(step: step, outcome: .cancelled, duration: .zero, effectApplied: false)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

private struct Desk: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1), elements: [], capturedAt: Date()))
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
}
