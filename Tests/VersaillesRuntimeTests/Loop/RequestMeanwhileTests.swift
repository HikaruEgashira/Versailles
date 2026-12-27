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
}
