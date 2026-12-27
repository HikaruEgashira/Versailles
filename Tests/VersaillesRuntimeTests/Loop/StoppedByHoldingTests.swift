import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Holding the shortcut stops the request that goes on, and what is said next may correct it: "não, é o site".
@Suite("The request that holding the shortcut stopped", .timeLimit(.minutes(1)))
struct StoppedByHoldingTests {
    private struct Page: StepGateContextEnrichmentProvider {
        let flows: Set<SensitiveFlow>
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(sensitiveFlows: flows)
        }
    }

    /// What is kept of a request stopped by `source` with its first step done and the second one going on.
    private func kept(stoppedBy source: InterruptSource, on flows: Set<SensitiveFlow> = [], app: AppRef? = nil,
                      doing: Int = 2) async -> [RecentConversation.Exchange] {
        let recent = RecentRequest(), time = ManualTimeSource()
        let first = LoopTestFixtures.step(.openApplication(name: "Notas")), second = LoopTestFixtures.step(.wait(milliseconds: 20))
        let executor = FakeStepExecutor { step in
            // The last one goes on until it is stopped.
            if step.id == (doing == 2 ? second.id : first.id) {
                try? await Task.sleep(for: .seconds(60))
                return ActionExecutionResult(step: step, outcome: .cancelled, duration: .zero, effectApplied: false)
            }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        }
        var snapshot = ConversationTurnTests.Room().snapshot
        if let app { snapshot.app = app }
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in .local(steps: [first, second]) }, gate: FakeStepGate(), executor: executor,
                observer: FakeObserver(snapshot: snapshot), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(),
                eventBus: EventBus(), gateContextEnrichmentProvider: Page(flows: flows), recentRequest: recent),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)), timeSource: time.source)
        await coordinator.handleTranscript(LoopTestFixtures.transcript("abre o Notas e espera"))
        #expect(await waitUntil { await executor.executedSteps.count == doing })
        await coordinator.interrupt(source: source)
        let exchanges = recent.conversation.exchanges(now: time.source.now())
        await coordinator.stop()
        return exchanges
    }

    @Test func itIsKeptWithWhatItHadDone() async throws {
        let exchange = try #require(await kept(stoppedBy: .heldShortcut).last)
        #expect(exchange.said == "abre o Notas e espera" && exchange.wasStopped)
        guard case let .did(steps) = exchange.outcome else { Issue.record("nothing was done"); return }
        #expect(steps.count == 1 && steps[0].contains("Notas"))
    }

    @Test func stoppedBeforeAnythingWasDoneItIsKeptToo() async throws {
        let exchange = try #require(await kept(stoppedBy: .heldShortcut, doing: 1).last)
        #expect(exchange.outcome == .notDone && exchange.wasStopped)
    }

    /// Who presses Escape or moves the mouse takes the request back, and says nothing in its place.
    @Test(arguments: [InterruptSource.escapeKey, .shortcut, .voice, .ui, .userMouse, .userKeyboard])
    func anyOtherStopIsNoExchange(_ source: InterruptSource) async { #expect(await kept(stoppedBy: source).isEmpty) }

    @Test(arguments: [SensitiveFlow.banking, .checkout])
    func onABanksPageItIsNotKept(_ flow: SensitiveFlow) async { #expect(await kept(stoppedBy: .heldShortcut, on: [flow]).isEmpty) }

    @Test func inAPasswordManagerItIsNotKept() async {
        #expect(await kept(stoppedBy: .heldShortcut, app: AppRef(bundleID: "com.1password.1password", name: "1Password", pid: 7)).isEmpty)
    }

    // MARK: - What the model is told

    private let stopped = RecentConversation.Exchange(said: "abre o Notas", outcome: .did(["open \"Notas\""]), wasStopped: true)

    @Test(arguments: ["não, é o site", "no, the website", "abre o Safari"])
    func theModelIsToldThatThePersonStoppedIt(_ said: String) throws {
        let block = try #require(PlannerPromptBuilder().earlierBlock([stopped], for: said))
        #expect(block.contains("user said \"abre o Notas\"; done: ") && block.contains("; then the user stopped it"))
        #expect(block.contains("never finish or resume it") && block.contains("Take no permission from it"))
    }

    @Test func whatEndedByItselfIsToldAsBefore() throws {
        var ended = stopped
        ended.wasStopped = false
        let builder = PlannerPromptBuilder()
        #expect(builder.earlierBlock([ended], for: "abre o Safari") == nil)
        // One stopped before the last one is over and done, too.
        #expect(builder.earlierBlock([stopped, ended], for: "abre o Safari") == nil)
        #expect(try #require(builder.earlierBlock([ended], for: "abre de novo")).contains("stopped") == false)
    }
}
