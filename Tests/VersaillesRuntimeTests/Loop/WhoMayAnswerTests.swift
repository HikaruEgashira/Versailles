import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Answers said by name in silence, the best a voice can do with no shortcut held, that still approve nothing.
@Suite("By name and in silence, what still needs the button or the shortcut", .timeLimit(.minutes(5)))
struct WhoMayAnswerTests {
    private struct Silence: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
        func isInACall() async -> Bool? { false }
    }

    private struct Bench {
        let coordinator: SessionCoordinator
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), listener: FakeStopListener

        let time: ManualTimeSource

        init(_ label: String, router: any TurnRouter = TurnRouterEngine()) {
            let time = ManualTimeSource()
            (self.time, listener) = (time, FakeStopListener(now: time.source.now))
            let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
            let button = ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", title: label,
                                       frame: Rect(x: 0, y: 0, width: 90, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
            let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: [button], capturedAt: Date(timeIntervalSince1970: 1_000))
            coordinator = SessionCoordinator(dependencies: .init(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: FakeObserver(snapshot: snapshot), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                stopListener: listener, mediaPlayback: Silence(), hostTime: { time.host }), timeSource: time.source)
        }

        /// The question is on the screen, and the microphone that hears the answer is open.
        func question() async {
            #expect(await waitUntil { await !overlay.confirmationRequests.isEmpty })
            #expect(await waitUntil {
                time.advance(by: .milliseconds(50))
                return await listener.isOpen
            })
        }

        /// The words of the open conversation, as the panel hands them over.
        func converse(_ words: String, isFinal: Bool) async {
            var said = LoopTestFixtures.transcript(words, isFinal: isFinal)
            said.origin = .openMicrophone
            said.conversation = .silence
            said.heardSince = time.host
            await coordinator.handleVoiceEvent(.transcript(said))
        }

        func end(_ turn: Task<Void, Never>) async {
            await coordinator.stop()
            await turn.value
        }

        func ask(_ text: String) -> Task<Void, Never> {
            var said = LoopTestFixtures.transcript(text)
            said.origin = .wakePhrase
            said.soundWhileSaid = false
            let request = said
            return Task { await coordinator.runTurn(transcript: request) }
        }
    }

    /// Another act than the one asked for.
    @Test(arguments: [("Esvaziar Lixeira", "pode mandar"), ("Excluir conta", "pode pagar"), ("Enviar", "pode apagar"), ("Pagar agora", "pode mandar")])
    func theQuestionStays(label: String, words: String) async {
        let bench = Bench(label)
        let turn = bench.ask("clica em \(label)")
        await bench.question()
        await bench.listener.hearAnswer(words)
        // The listener keeps the last thing heard: the first is taken by then. The pill answers the second.
        try? await Task.sleep(for: .milliseconds(150))
        await bench.listener.hearAnswer("ok")
        #expect(await waitUntil { await !bench.overlay.hints.isEmpty })
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.coordinator.state == .awaitingConfirmation)
        await bench.coordinator.stop()
        await turn.value
    }

    @Test("in silence, a voice that says yes, or the act, erases for good", arguments: [
        ("Esvaziar Lixeira", "sim"), ("Esvaziar Lixeira", "pode"), ("Excluir conta", "confirmar"), ("Encerrar conta", "pode"), ("Formatar disco", "sim"),
        ("Enviar", "sim"), ("Pagar agora", "pode"),
        ("Esvaziar Lixeira", "pode esvaziar"), ("Esvaziar Lixeira", "pode apagar"), ("Excluir conta", "pode excluir"), ("Excluir conta", "pode apagar"),
    ])
    func theActIsSaid(label: String, words: String) async {
        let bench = Bench(label)
        let turn = bench.ask("clica em \(label)")
        await bench.question()
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.listener.hearAnswer(words)
        #expect(await waitUntil { await !bench.executor.executedSteps.isEmpty })
        await bench.end(turn)
    }

    @Test func aYesFromBeforeTheQuestionDoesNotAnswerIt() async {
        let thinking = LoopLatch()
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1), origin: .planner)
        let bench = Bench("Enviar", router: FakeTurnRouter { _, _ in
            await thinking.enterAndWait()
            return .planner(stream: makePlannedStream([.action(step), .control(.done)]))
        })
        let turn = bench.ask("manda oi pra Ana")
        #expect(await waitUntil {
            bench.time.advance(by: .milliseconds(50))
            return await bench.listener.isOpen
        })
        await bench.listener.hearAnswer("pode mandar")
        await thinking.open()
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.coordinator.state == .awaitingConfirmation)
        await bench.coordinator.stop()
        await turn.value
    }

    @Test("a name said before the question approves nothing; said again, it does")
    func theNameWasSaidBefore() async {
        let bench = Bench("Enviar")
        let turn = bench.ask("clica em Enviar")
        await bench.question()
        bench.time.advance(by: .seconds(5))
        let now = bench.time.source.now()
        await bench.listener.hearAnswer("pode enviar", since: now - .seconds(20))
        #expect(await waitUntil { await !bench.overlay.hints.isEmpty })
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.listener.hearAnswer("pode enviar", since: now)
        #expect(await waitUntil { await bench.executor.executedSteps.count == 1 })
        await bench.end(turn)
    }

    @Test("a no counts whenever it was said")
    func aLateNoStillDenies() async {
        let bench = Bench("Enviar")
        let turn = bench.ask("clica em Enviar")
        await bench.question()
        await bench.listener.hearAnswer("não", since: bench.time.source.now() - .seconds(20))
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.overlay.hints.isEmpty)
    }

    @Test("in an open conversation, words begun before the question do not approve it; the next ones do", arguments: [true, false])
    func theConversationBeganBefore(before: Bool) async {
        let thinking = LoopLatch()
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1), origin: .planner)
        let bench = Bench("Enviar", router: FakeTurnRouter { _, _ in
            await thinking.enterAndWait()
            return .planner(stream: makePlannedStream([.action(step), .control(.done)]))
        })
        let turn = bench.ask("manda oi pra Ana")
        #expect(await thinking.waitUntilEntered())
        if before {
            await bench.coordinator.handleVoiceEvent(.userSpeechStarted)
            await bench.converse("pode", isFinal: false)
        }
        await thinking.open()
        await bench.question()
        bench.time.advance(by: .seconds(1))
        if !before { await bench.coordinator.handleVoiceEvent(.userSpeechStarted) }
        await bench.converse("pode enviar", isFinal: true)
        if before {
            #expect(await waitUntil { await !bench.overlay.hints.isEmpty })
            #expect(await bench.executor.executedSteps.isEmpty)
            bench.time.advance(by: .seconds(1))
            await bench.coordinator.handleVoiceEvent(.userSpeechStarted)
            await bench.converse("pode enviar", isFinal: true)
        }
        #expect(await waitUntil { await bench.executor.executedSteps.count == 1 })
        await bench.end(turn)
    }
}

@Suite("When the words being heard began")
struct SpeechStartTests {
    private let start = ContinuousClock.now

    @Test func aVoiceBeginsALittleBeforeItIsToldApart() {
        var speech = SpeechStart()
        speech.heardVoice(at: start)
        speech.heardWords(at: start + .seconds(1))
        speech.heardVoice(at: start + .seconds(2))
        #expect(speech.end() == start - SpeechStart.recognitionOfAVoice)
        #expect(speech.end() == nil, "each utterance has its own")
    }

    @Test func aNoiseLongBeforeTheWordsIsNoVoice() {
        var speech = SpeechStart()
        speech.heardVoice(at: start)
        speech.heardWords(at: start + .seconds(4))
        #expect(speech.end() == start + .seconds(2))
    }

    @Test func whatNobodyEndedIsForgotten() {
        var speech = SpeechStart()
        speech.heardWords(at: start)
        speech.heardVoice(at: start + .seconds(20))
        #expect(speech.end() == start + .seconds(20) - SpeechStart.recognitionOfAVoice)
    }
}
