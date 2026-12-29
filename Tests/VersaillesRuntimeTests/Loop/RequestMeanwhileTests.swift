import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Opening the microphone and closing the session both wait for all of the request that runs. Another one may be said in that time.
@Suite("Session: a request said while the microphone opens or the session closes", .timeLimit(.minutes(5)))
struct RequestMeanwhileTests {
    private let oldAnswer = LoopLatch(), newRoute = LoopLatch(), oldIsStopped = Box(false)
    private let recent = RecentRequest()
    private let session: LoopTestHarness

    init() {
        session = LoopTestHarness(router: FakeTurnRouter { [oldAnswer, newRoute, oldIsStopped] transcript, _ in
            guard transcript.text == "pedido antigo" else {
                await newRoute.enterAndWait()
                return .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 10))])
            }
            return .planner(stream: AsyncThrowingStream {
                await withTaskCancellationHandler { await oldAnswer.enterAndWait() } onCancel: { oldIsStopped.update { $0 = true } }
                throw CancellationError()
            })
        }, recentRequest: recent)
        // As with a text being typed: whoever stops the old one waits for all of it.
        session.executor.changing.update { $0 = true }
    }

    private func say(_ text: String) async { await session.coordinator.handleTranscript(LoopTestFixtures.transcript(text)) }

    /// `stop` waits for the old request, which goes on until `oldAnswer` opens.
    private func whileTheOldOneRuns(_ stop: @escaping @Sendable (SessionCoordinator) async -> Void) async -> Task<Void, Never> {
        await say("pedido antigo")
        #expect(await oldAnswer.waitUntilEntered())
        let stopping = Task { [coordinator = session.coordinator] in await stop(coordinator) }
        #expect(await waitUntil { oldIsStopped.value })
        return stopping
    }

    private func isAtRest(after requests: Int, _ timing: TimingCollector) async -> Bool {
        await waitUntil { [coordinator = session.coordinator] in
            let ended = await timing.events.count { $0.stage == .turnFinished }, state = await coordinator.state
            return ended >= requests && state == .idle
        }
    }

    private func somebodyWaits() async -> Bool {
        await waitUntil { [coordinator = session.coordinator] in await coordinator.nextInLine == 1 }
    }

    private var remembered: [String] { recent.conversation.exchanges(now: session.time.source.now()).map(\.said) }
    private var pill: [AgentState] { get async { await session.overlay.states.map(\.0) } }

    @Test("no microphone opens over it, it ends as any other, and the session listens again after it")
    func listening() async {
        let timing = await TimingCollector(coordinator: session.coordinator)
        let opening = await whileTheOldOneRuns { await $0.beginListening() }
        await say("pedido novo")
        #expect(await newRoute.waitUntilEntered())
        await oldAnswer.open()
        await opening.value
        #expect(await session.coordinator.state == .thinking)
        #expect(await !session.coordinator.listenAgain(), "it still runs")
        await newRoute.open()

        #expect(await isAtRest(after: 1, timing))
        let ends = await timing.events.filter { $0.stage == .turnFinished }
        #expect(ends.map(\.detail) == ["done"])
        #expect(remembered == ["pedido novo"])
        #expect(await pill == [.thinking, .thinking, .acting, .idle])
        #expect(await session.voice.startListeningCount == 0)

        #expect(await session.coordinator.listenAgain())
        #expect(await pill.last == .listening)
        #expect(await session.voice.startListeningCount == 1)
        #expect(await session.overlay.hideCount == 0)
        await session.coordinator.stop()
    }

    @Test("whoever opens it is told that it did not open, and it opens for them as soon as that request ends")
    func opensInItsTurn() async {
        let timing = await TimingCollector(coordinator: session.coordinator), opened = Box<Bool?>(nil)
        let opening = await whileTheOldOneRuns { coordinator in
            let did = await coordinator.beginListening()
            opened.update { $0 = did }
        }
        await say("pedido novo")
        #expect(await newRoute.waitUntilEntered())
        await oldAnswer.open()
        await opening.value
        #expect(opened.value == false)
        #expect(await session.coordinator.hasRequest)

        let turn = Task { [coordinator = session.coordinator] in
            await coordinator.whenTheRequestEnds()
            return await coordinator.beginListening()
        }
        #expect(await somebodyWaits())
        #expect(await session.voice.startListeningCount == 0, "not over the other one")
        await newRoute.open()
        #expect(await turn.value)
        let ends = await timing.events.filter { $0.stage == .turnFinished }
        #expect(ends.map(\.detail) == ["done"], "the other one was not cut")
        #expect(await pill.last == .listening)
        #expect(await session.voice.startListeningCount == 1)
        await session.coordinator.stop()
    }

    /// The session still looked at rest a moment ago: whoever asked could not know of it.
    @Test("nor is a request that just began cut by whoever would rather wait")
    func waitsForOneThatJustBegan() async {
        await say("pedido antigo")
        #expect(await oldAnswer.waitUntilEntered())
        #expect(await !session.coordinator.beginListening(cutsARequest: false))
        #expect(!oldIsStopped.value)
        #expect(await session.coordinator.state == .thinking)
        #expect(await session.voice.startListeningCount == 0)
        await oldAnswer.open()
        await session.coordinator.stop()
    }

    /// `answers`: what opening the microphone came to, each time, with no request left by when that is asked.
    @Test("one that ended just after it was in the way is not taken for a microphone that failed", arguments: [
        ([.inTheWay, .listens], true, false), ([.inTheWay, .inTheWay, .listens], false, true), ([.failed, .listens], false, false),
    ] as [([ListeningStart], Bool, Bool)])
    func endedBetweenTheTwoQuestions(answers: [ListeningStart], listens: Bool, isTold: Bool) async {
        let coordinator = session.coordinator
        var left = answers[...], told = false
        let did = await ListeningStart.inTurn(of: { coordinator }, open: { left.removeFirst() }, inTurn: { _ in false }, missed: { told = true })
        #expect(did == listens)
        #expect(told == isTold)
        await coordinator.stop()
    }

    @Test("one that still runs is waited for, and nobody listens when nobody waits", arguments: [true, false])
    func listensInTurn(isStillSaid: Bool) async {
        await say("pedido antigo")
        #expect(await oldAnswer.waitUntilEntered())
        let coordinator = session.coordinator, latch = oldAnswer
        let did = await ListeningStart.inTurn(of: { coordinator }, open: {
            await coordinator.beginListening(cutsARequest: false) ? .listens : .inTheWay
        }, inTurn: { turn in
            guard isStillSaid else { return false }
            await latch.open()
            await turn()
            return true
        }, missed: { Issue.record("whoever waits tells it") })
        #expect(did == isStillSaid)
        #expect(await session.voice.startListeningCount == (isStillSaid ? 1 : 0))
        await oldAnswer.open()
        await coordinator.stop()
    }

    @Test("who gives up waiting is let go at once, and the request goes on")
    func givesUpItsTurn() async {
        await say("pedido antigo")
        #expect(await oldAnswer.waitUntilEntered())
        let turn = Task { [coordinator = session.coordinator] in await coordinator.whenTheRequestEnds() }
        #expect(await somebodyWaits())
        turn.cancel()
        await turn.value
        #expect(await session.coordinator.nextInLine == 0)
        #expect(await session.coordinator.hasRequest)
        await oldAnswer.open()
        await session.coordinator.stop()
    }

    @Test("a reply is not read aloud over somebody whose next request waits", arguments: [true, false])
    func replyOverWhoWaits(somebodyWaits: Bool) async {
        let answer = LoopLatch()
        let harness = LoopTestHarness(router: FakeTurnRouter { _, _ in
            await answer.enterAndWait()
            return .local(steps: [], spokenReply: "Pronto.")
        })
        let asking = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pedido")) }
        #expect(await answer.waitUntilEntered())
        let next = somebodyWaits ? Task { await harness.coordinator.whenTheRequestEnds() } : nil
        let waiting = somebodyWaits ? 1 : 0
        #expect(await waitUntil { await harness.coordinator.nextInLine == waiting })
        await answer.open()
        await asking.value
        await next?.value
        let spoken = await harness.voice.spokenTexts
        #expect(spoken == (somebodyWaits ? [] : ["Pronto."]))
        await harness.coordinator.stop()
    }

    @Test("one that is over by then leaves the microphone to open as asked")
    func overBeforeTheMicrophoneOpens() async {
        let timing = await TimingCollector(coordinator: session.coordinator)
        await newRoute.open()
        let opening = await whileTheOldOneRuns { await $0.beginListening() }
        await say("pedido novo")
        #expect(await isAtRest(after: 1, timing))
        await oldAnswer.open()
        await opening.value
        #expect(await pill == [.thinking, .thinking, .acting, .idle, .listening])
        #expect(await session.voice.startListeningCount == 1)
        await session.coordinator.stop()
    }

    @Test("a session that closes meanwhile opens no microphone")
    func closedBeforeTheMicrophoneOpens() async {
        let opening = await whileTheOldOneRuns { await $0.beginListening() }
        await session.coordinator.stop()
        await oldAnswer.open()
        await opening.value
        #expect(await pill == [.thinking, .idle])
        #expect(await session.voice.startListeningCount == 0)
    }

    @Test("a session that closes takes no more requests, said in that time or after it")
    func closing() async {
        let timing = await TimingCollector(coordinator: session.coordinator)
        await newRoute.open()
        let closing = await whileTheOldOneRuns { await $0.stop() }
        await session.coordinator.runTurn(transcript: LoopTestFixtures.transcript("dito enquanto fecha"))
        await oldAnswer.open()
        await closing.value
        await session.coordinator.runTurn(transcript: LoopTestFixtures.transcript("dito depois"))
        await session.coordinator.runClauseTurn(transcript: LoopTestFixtures.transcript("dito depois"))

        #expect(await session.router.routedTranscripts.map(\.text) == ["pedido antigo"])
        #expect(await session.executor.executedSteps.isEmpty)
        #expect(await Set(timing.events.map(\.turnID)).count == 1, "only the old one is told of")
        #expect(remembered.isEmpty)
        #expect(await pill == [.thinking, .idle])
    }

    /// One that only judged words in doubt leaves quietly, and what is still being said may reach it.
    @Test("nor does it send ahead to the model what is still being said", arguments: [true, false])
    func closedReadsNothingAhead(quietly: Bool) async {
        await session.coordinator.stop(quietly: quietly)
        await session.coordinator.handleTranscript(LoopTestFixtures.transcript("abre o site do banco", isFinal: false))
        #expect(await session.router.speculatedTexts.isEmpty)
    }

    /// Whether the person is at the computer is asked first, and the answer may take long.
    @Test("nor one that it was still taking in when it closed")
    func closingWhileItIsTakenIn() async {
        let presence = LoopLatch(), router = FakeTurnRouter { _, _ in .local(steps: []) }, overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: router, gate: FakeStepGate(), executor: FakeStepExecutor(), observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay,
            journal: ActionJournal(), eventBus: EventBus(), confirmPresent: { await presence.enterAndWait(); return true }))
        let saying = Task { await coordinator.runTurn(transcript: LoopTestFixtures.transcript("pedido novo")) }
        #expect(await presence.waitUntilEntered())
        await coordinator.stop()
        await presence.open()
        await saying.value
        #expect(await router.routedTranscripts.isEmpty)
        #expect(await !overlay.states.map(\.0).contains(.thinking))
    }

    /// Speech held before the first request ended with a model question must not become its answer; a new press after the question still does.
    @Test("held speech said before a model question runs as its own request", arguments: [false, true])
    func heldSpeechBeforeAnOpenQuestionDoesNotAnswerIt(answersOpenQuestion: Bool) async {
        let router = FakeTurnRouter { transcript, _ in
            if transcript.text == "primeiro pedido" {
                return .planner(stream: makePlannedStream([.control(.ask("Qual navegador?"))]))
            }
            return .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 10))])
        }
        let harness = LoopTestHarness(router: router, configuration: SessionCoordinatorConfiguration(reopenListeningOnAsk: false))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("primeiro pedido"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        #expect(await harness.coordinator.beginListening(cutsARequest: false, answersOpenQuestion: answersOpenQuestion))
        await harness.coordinator.handleTranscript(LoopTestFixtures.asked("pode mandar"))
        #expect(await waitUntil {
            let isBusy = await harness.coordinator.hasRequest, state = await harness.coordinator.state
            return !isBusy && state == .idle
        })
        let routed = await router.routedTranscripts.map(\.text)
        #expect(routed == (answersOpenQuestion ? ["primeiro pedido"] : ["primeiro pedido", "pode mandar"]))
        await harness.coordinator.stop()
    }
}
