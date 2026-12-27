import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// Hears what the test says, already in words.
private actor Spoken: WindowsRequestVoice {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let heard: AsyncStream<VoiceEvent>.Continuation
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }

    init() { (events, heard) = AsyncStream.makeStream(of: VoiceEvent.self) }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
    /// `partial`: with a pause after it, and the end still to come. `began`: when, by somebody in the room, as a yes has to be said to approve.
    nonisolated func say(_ text: String, partial: Bool = false, began: UInt64? = nil) {
        let now = Date()
        var words = Transcript(id: UUID(), text: text, isFinal: !partial, locale: "pt-BR", startedAt: now, updatedAt: now,
                               providerID: "teste", endsSegment: partial)
        (words.heardSince, words.measured) = (began, began.map { _ in .room })
        heard.yield(.transcript(words))
        if !partial { heard.yield(.endpointReached) }
    }
}

/// Each request is one step. The ones held stay here until they are let go, or stopped.
private actor Requests: TurnRouter {
    private(set) var asked: [String] = []
    /// The ones that were not stopped here.
    private(set) var done: [String] = []
    private var held: Set<String> = []
    func hold(_ request: String) { held.insert(request) }
    func letGo(_ request: String) { held.remove(request) }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        let text = transcript.text
        asked.append(text)
        while held.contains(text) { try await Task.sleep(for: .milliseconds(3)) }
        done.append(text)
        return .local(steps: [ActionStep(id: UUID(), action: text == WindowsRequestsInLineTests.asking ? .openApplication(name: "Notas") : .wait(milliseconds: 1), origin: .fastPath)])
    }
}

/// Opening a program asks. Nothing else does.
private struct AsksToOpen: StepGate {
    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        guard case .openApplication = step.action else { return .allow }
        return .confirm(
            request: ConfirmationRequest(id: UUID(), summary: "Abrir?", risk: .medium, step: step, expiresAt: Date().addingTimeInterval(3600)),
            evaluation: SafetyEvaluation(verdict: .confirm, risk: .medium, reasons: [], summary: "Abrir?", requiresPhysicalConfirmation: false,
                                         voiceConfirmationAllowed: true, sessionRememberAllowed: false))
    }
}

private actor Steps: StepExecutor {
    private(set) var opened = 0
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        if case .openApplication = step.action { opened += 1 }
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

private struct Desktop: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(app: AppRef(name: "Explorer", pid: 10), elements: [], capturedAt: Date()))
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
}

/// Its buttons are pressed by nobody.
private struct Silent: Overlay {
    /// A question can be read: no yes counts before that.
    let hasAsked = OSAllocatedUnfairLock(initialState: false)
    func show(state: AgentState, detail: String?) async {}
    func highlight(_ rect: Rect, style: HighlightStyle) async {}
    func showPointerIntent(at point: Point) async {}
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        hasAsked.withLock { $0 = true }
        for await _ in AsyncStream<Void>(Void.self, { _ in }) {}
        return false
    }
    func hide() async {}
}

/// Requests of an open conversation, each one said whole while the ones before it still run. The microphone only gives the words.
@Suite("Requests of a conversation, in line", .timeLimit(.minutes(5)))
struct WindowsRequestsInLineTests {
    static let asking = "abre o bloco de notas"
    private static let first = "abre a pintura", second = "abre a calculadora", third = "abre as fotos", last = "abre o relógio"

    private struct Bench {
        let requests = Requests(), steps = Steps(), microphone = Spoken(), pill = Silent()
        let voice: CalledVoiceIO, session: SessionCoordinator, live: WindowsLiveSpeech
        private let hearing: Task<Void, Never>
        /// How much time went by for the session beyond the real one.
        private let later = OSAllocatedUnfairLock(initialState: Duration.zero)
        private let hostTime: @Sendable () -> UInt64

        /// `keepsTheMicrophone`: at a stop in words, as with the conversation open. Without it the stop closes it.
        init(keepsTheMicrophone: Bool = true) async {
            let voice = CalledVoiceIO(microphone)
            let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
            let began = ContinuousClock.now
            let now = { @Sendable [later] in ContinuousClock.now + later.withLock { $0 } }
            hostTime = { UInt64(began.duration(to: now()) / .nanoseconds(1)) }
            let session = SessionCoordinator(
                dependencies: .init(router: requests, gate: AsksToOpen(), executor: steps, observer: Desktop(), voice: voice, overlay: pill,
                                    journal: ActionJournal(), eventBus: EventBus(), userActivity: activity,
                                    hostTime: hostTime, keepsMicrophoneOnVoiceStop: { keepsTheMicrophone }),
                configuration: .init(confirmationTimeout: .seconds(3600), silentMode: true), system: .windows,
                timeSource: .init(now: now, sleep: { [later] deadline in
                    try await Task.sleep(until: deadline - later.withLock { $0 }, clock: .continuous)
                }, leaps: true))
            live = await WindowsLiveSpeech(over: voice, session: session, pill: pill, grammar: { (FastPathEngine(), nil, nil) },
                                           isRequest: { _, _ in true }, frontmostApplication: { nil }, tell: { _ in })
            voice.live = live
            voice.answers(.init(pending: { await session.pendingQuestion }, isAnswer: { await session.isAnswer($0) }))
            // What the app does with each of them (`WindowsSessionAssembly.hear`).
            hearing = Task { [events = voice.events] in
                for await event in events {
                    guard case let .transcript(words) = event, words.isFinal else {
                        await session.handleVoiceEvent(event)
                        continue
                    }
                    if voice.wasTaken(words) {
                        // It runs in the queue.
                    } else if let question = voice.question(of: words) {
                        await session.handleAnswer(words, to: question)
                    } else {
                        await session.handleVoiceEvent(event)
                    }
                    await voice.live?.handedOver()
                }
            }
            (self.voice, self.session) = (voice, session)
            await session.start(monitorVoice: false)
            await listens()
        }

        func listens() async {
            voice.press(conversation: true)
            await session.beginListening()
        }

        /// So long after the question came that no word of it may have begun before.
        func answer(_ words: String) async {
            await pollWhile { !pill.hasAsked.withLock { $0 } }
            later.withLock { $0 += .seconds(1) }
            microphone.say(words, began: hostTime())
        }

        /// So many wait for the one that runs.
        func inLine(_ count: Int) async {
            await pollWhile { await waiting < count }
        }
        /// The next one is out of the line already while it waits for the session.
        @MainActor private var waiting: Int { live.live.queue.count + (live.live.queueTask == nil || live.live.isTurnRunning ? 0 : 1) }

        func isQuiet() async { await pollWhile { await live.live.queueTask != nil } }

        /// `request` was done, and nothing is left.
        func ends(with request: String) async -> [String] {
            await pollWhile { await !requests.done.contains(request) }
            await isQuiet()
            return await requests.done
        }

        func end() async {
            hearing.cancel()
            await session.stop()
        }
    }

    /// The first one runs, and `others` wait for it.
    private func busy(with first: String = first, _ others: [String] = [second, third]) async -> Bench {
        let bench = await Bench()
        await bench.requests.hold(first)
        bench.microphone.say(first)
        await pollWhile { await bench.requests.asked.isEmpty }
        for (count, words) in others.enumerated() {
            bench.microphone.say(words)
            await bench.inLine(count + 1)
        }
        return bench
    }

    /// Said with no time in between: the session may not even know of the first when the second comes.
    @Test func eachOneIsDoneInTheOrderItWasSaid() async {
        for _ in 0..<20 {
            let bench = await Bench()
            for words in [Self.first, Self.second, Self.third] { bench.microphone.say(words) }
            #expect(await bench.ends(with: Self.third) == [Self.first, Self.second, Self.third])
            await bench.end()
        }
    }

    /// The recognizer writes the word at the pause, and again as the sentence ends.
    @Test("a stop is for what runs and for all that waits", arguments: ["para", "pare", "cancela isso", "chega", "stop"], [false, true])
    func aStopIsForAll(words: String, atThePause: Bool) async {
        let bench = await busy()
        if atThePause { bench.microphone.say(words, partial: true) }
        bench.microphone.say(words)
        await pollWhile { await !bench.session.wasStopped }
        await bench.isQuiet()
        await bench.listens()
        bench.microphone.say(Self.last)
        #expect(await bench.ends(with: Self.last) == [Self.last])
        await bench.end()
    }

    /// With no time in between: what was stopped still ends, and the session may not even know of the stop yet.
    @Test(arguments: ["para", "cancela isso", "the hand"]) func whatIsSaidRightAfterAStopIsANewRequest(stop: String) async {
        let bench = await busy()
        if stop == "the hand" {
            await bench.session.interrupt(source: .ui, keepsMicrophone: true)
        } else {
            bench.microphone.say(stop)
        }
        bench.microphone.say(Self.last)
        #expect(await bench.ends(with: Self.last) == [Self.last])
        await bench.end()
    }

    /// The stop goes to the session as any other words: what runs was typed, and the line knows nothing of it.
    @Test("nor is what is said after a stop of what was typed", arguments: ["pare já entendi", "cancela isso"], [true, false])
    func theStopOfWhatWasTyped(stop: String, keepsTheMicrophone: Bool) async {
        let bench = await Bench(keepsTheMicrophone: keepsTheMicrophone)
        await bench.requests.hold(Self.first)
        let now = Date()
        await bench.session.handleTranscript(Transcript(id: UUID(), text: Self.first, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                                        providerID: "teste", origin: .typed))
        await pollWhile { await bench.requests.asked.isEmpty }
        bench.microphone.say(stop)
        bench.microphone.say(Self.last)
        #expect(await bench.ends(with: Self.last) == [Self.last])
        await bench.end()
    }

    @Test func aStopByTheHandIsForAllToo() async {
        let bench = await busy()
        await bench.session.interrupt(source: .ui)
        await bench.isQuiet()
        await bench.listens()
        bench.microphone.say(Self.last)
        #expect(await bench.ends(with: Self.last) == [Self.last])
        await bench.end()
    }

    /// The first one asks, the second waited since before it, and the third is said over the question.
    @Test("a request said over a question goes behind the one that waits already, and the answer is still for the question", arguments: [("confirmar", 1), ("não", 0)])
    func theOrderOverAQuestion(answer: String, opened: Int) async {
        let bench = await busy(with: Self.asking, [Self.second])
        await bench.requests.letGo(Self.asking)
        await pollWhile { await !bench.session.hasPendingConfirmation }
        bench.microphone.say(Self.third)
        await bench.inLine(2)
        #expect(await bench.session.hasPendingConfirmation)
        await bench.answer(answer)
        #expect(await bench.ends(with: Self.third) == [Self.asking, Self.second, Self.third])
        #expect(await bench.requests.asked == [Self.asking, Self.second, Self.third], "the answer is no request")
        #expect(await bench.steps.opened == opened)
        await bench.end()
    }

    @Test func withNobodyWaitingItTakesThePlaceOfTheQuestion() async {
        let bench = await busy(with: Self.asking, [])
        await bench.requests.letGo(Self.asking)
        await pollWhile { await !bench.session.hasPendingConfirmation }
        bench.microphone.say(Self.third)
        #expect(await bench.ends(with: Self.third) == [Self.asking, Self.third])
        #expect(await bench.steps.opened == 0)
        await bench.end()
    }

    @Test func openingTheMicrophoneAgainKeepsWhatWaits() async {
        let bench = await busy([Self.second])
        await bench.live.opened(runsEarly: true, held: false)
        await bench.requests.letGo(Self.first)
        #expect(await bench.ends(with: Self.second) == [Self.first, Self.second])
        await bench.end()
    }

    /// Closed by the person, nothing more is wanted. Closed because nobody spoke, what was asked still is.
    @Test(arguments: [false, true])
    func theBarCloses(byItself: Bool) async {
        let bench = await busy([Self.second])
        await bench.live.leave(byItself: byItself)
        await bench.requests.letGo(Self.first)
        #expect(await bench.ends(with: byItself ? Self.second : Self.first) == (byItself ? [Self.first, Self.second] : [Self.first]))
        await bench.end()
    }
}
