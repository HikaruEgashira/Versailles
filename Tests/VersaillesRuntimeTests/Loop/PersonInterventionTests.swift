import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private let otherApp = AppRef(bundleID: "com.example.other", name: "Outro", pid: 99)

private final class SwitchingChoice: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ value: Bool) { self.value = value }

    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

private final class CountingInput: InputDriver, @unchecked Sendable {
    let base = FakeInputDriver()
    private let lock = NSLock()
    private var hook: (@Sendable () async -> Void)?

    var onFirstExecute: (@Sendable () async -> Void)? {
        get { lock.withLock { hook } }
        set { lock.withLock { hook = newValue } }
    }

    var userActivity: AsyncStream<UserInputEvent> { base.userActivity }

    func execute(_ primitive: InputPrimitive) async throws {
        try await base.execute(primitive)
        if base.recordedPrimitives().count == 1, let callback = onFirstExecute {
            onFirstExecute = nil
            await callback()
        }
    }
}

private func makeConfirmationGate(summary: String, category: ConfirmationCategory) -> FakeStepGate {
    let reason: SafetyReason = category == .payOrBuy ? .payment : category == .deletePermanently ? .permanentDelete : .send
    return FakeStepGate { step, _ in
        .confirm(
            request: ConfirmationRequest(
                id: UUID(),
                summary: summary,
                risk: .high,
                step: step,
                expiresAt: Date().addingTimeInterval(600)
            ),
            evaluation: SafetyEvaluation(
                verdict: .confirm,
                risk: .high,
                reasons: [reason],
                summary: summary,
                requiresPhysicalConfirmation: false,
                voiceConfirmationAllowed: true,
                sessionRememberAllowed: false
            )
        )
    }
}

private actor EventBox {
    var didTrigger = false
    var didSend = false
    var continuationCount = 0
    var continuationNotes: [String?] = []

    func markTriggered() -> Bool {
        if didTrigger { return false }
        didTrigger = true
        return true
    }

    func markSent() {
        didSend = true
    }

    func recordContinuation(note: String?) {
        continuationCount += 1
        continuationNotes.append(note)
    }
}

private func element(
    _ id: String,
    role: ElementRole = .button,
    title: String,
    frame: Rect = Rect(x: 100, y: 200, width: 80, height: 32),
    app: AppRef = LoopTestFixtures.sampleApp
) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: id),
        role: role,
        rawRole: role == .textField ? "AXTextField" : "AXButton",
        title: title,
        label: title,
        frame: frame,
        isEnabled: true,
        isFocused: role == .textField,
        actions: role == .textField ? ["AXConfirm"] : ["AXPress"],
        depth: 1,
        app: app
    )
}

private func snapshot(
    windowTitle: String,
    elements: [ScreenElement],
    focused: ElementID? = nil,
    app: AppRef = LoopTestFixtures.sampleApp
) -> AccessibilitySnapshot {
    AccessibilitySnapshot(
        app: app,
        windowTitle: windowTitle,
        elements: elements,
        capturedAt: Date(timeIntervalSince1970: 1_000),
        focusedElement: focused
    )
}

private func stepOn(
    _ elementID: String,
    generation: UInt64,
    origin: ActionOrigin = .planner
) -> ActionStep {
    let targetID = ElementID(rawValue: elementID)
    return ActionStep(
        id: UUID(),
        action: .click(target: .element(targetID), button: .left, count: 1),
        risk: .high,
        origin: origin,
        provenance: StepProvenance(
            referencedElementIDs: [targetID],
            textFromScreen: false,
            snapshotGeneration: generation
        )
    )
}

private func settle(in time: ManualTimeSource, after box: EventBox? = nil, by duration: Duration = .milliseconds(700)) async {
    let ready = await waitUntil(timeout: .seconds(5)) {
        if let box, await !box.didSend { return false }
        guard let next = time.nextWake else { return false }
        return next - time.elapsed <= duration
    }
    if ready {
        time.advance(by: duration)
    }
}

@Suite("User input while stop-on-input is off", .timeLimit(.minutes(5)))
struct PersonInterventionTests {
    private func verifyQuestionRepeatsAfterInputBetweenApprovalAndClick(
        summary: String,
        category: ConfirmationCategory,
        firstTitle: String,
        secondTitle: String,
        buttonLabel: String,
        requestText: String
    ) async {
        let firstButton = element("e1", title: buttonLabel)
        let secondButton = element("e1", title: buttonLabel)
        let firstScreen = snapshot(windowTitle: firstTitle, elements: [firstButton])
        let secondScreen = snapshot(windowTitle: secondTitle, elements: [secondButton])

        let observer = FakeObserver(snapshot: firstScreen)
        let gate = makeConfirmationGate(summary: summary, category: category)
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve())
        let box = EventBox()
        let firstStep = stepOn("e1", generation: 1)
        let secondStep = stepOn("e1", generation: 2)

        let router = FakeTurnRouter(
            routeHandler: { _, _ in
                .planner(stream: makePlannedStream([.action(firstStep)]))
            },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.action(secondStep), .control(.done)])
            }
        )
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            gate: gate,
            overlay: overlay,
            stopsOnUserInput: { false }
        )

        await overlay.onShow { state in
            guard state == .acting, await box.markTriggered() else { return }
            await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
            await harness.coordinator.handleUserInputEvent(.mouseClicked)
            await box.markSent()
        }

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(requestText)) }

        await settle(in: harness.time, after: box)
        await turn.value

        #expect(await overlay.confirmationRequests.count == 2)
        #expect(await harness.executor.executedSteps.map(\.provenance?.snapshotGeneration) == [2])
        #expect(await box.continuationCount == 1)
        #expect(await box.continuationNotes.first ?? nil != nil)
        await harness.coordinator.stop()
    }

    @Test func sendQuestionRepeatsAfterScreenChangeBetweenApprovalAndClick() async {
        await verifyQuestionRepeatsAfterInputBetweenApprovalAndClick(
            summary: "Enviar mensagem?",
            category: .sendOrPublish,
            firstTitle: "Conversa A",
            secondTitle: "Conversa B",
            buttonLabel: "Enviar",
            requestText: "envia a mensagem"
        )
    }

    @Test func paymentQuestionRepeatsAfterScreenChangeBetweenApprovalAndClick() async {
        await verifyQuestionRepeatsAfterInputBetweenApprovalAndClick(
            summary: "Confirmar pagamento?",
            category: .payOrBuy,
            firstTitle: "Checkout 1",
            secondTitle: "Checkout 2",
            buttonLabel: "Pagar",
            requestText: "faz o pagamento"
        )
    }

    @Test func deletionQuestionRepeatsAfterScreenChangeBetweenApprovalAndClick() async {
        await verifyQuestionRepeatsAfterInputBetweenApprovalAndClick(
            summary: "Apagar item?",
            category: .deletePermanently,
            firstTitle: "Item 1",
            secondTitle: "Item 2",
            buttonLabel: "Apagar",
            requestText: "apaga esse item"
        )
    }

    @Test func plannerReadsUpdatedScreenAfterInputWhileThinking() async {
        let firstScreen = snapshot(windowTitle: "Página 1", elements: [element("e1", title: "Abrir")])
        let secondScreen = snapshot(windowTitle: "Página 2", elements: [element("e2", title: "Confirmar")])
        let observer = FakeObserver(snapshot: firstScreen)
        let box = EventBox()
        let firstEntered = LoopLatch()
        let holdFirst = LoopLatch()
        let (stream, write) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let freshStep = stepOn("e2", generation: 2)

        let router = FakeTurnRouter(
            routeHandler: { _, context in
                if context.snapshot?.windowTitle == "Página 1" {
                    return .planner(stream: stream)
                }
                await box.recordContinuation(note: context.plannerNote)
                return .planner(stream: makePlannedStream([.action(freshStep), .control(.done)]))
            },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.action(freshStep), .control(.done)])
            }
        )
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            stopsOnUserInput: { false }
        )

        Task {
            await firstEntered.enterAndWait()
            await holdFirst.enterAndWait()
        }

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("continua na página")) }

        #expect(await waitUntil { await router.routedContexts.count == 1 })
        await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
        await harness.coordinator.handleUserInputEvent(.keyPressed)
        // Even if the old stream emits a step later, it must not execute.
        write.yield(.action(stepOn("e1", generation: 1)))
        write.finish()

        await settle(in: harness.time)
        await turn.value
        await holdFirst.open()

        #expect(await harness.executor.executedSteps.map(\.provenance?.snapshotGeneration) == [2])
        #expect(await box.continuationCount == 1)
        #expect(await box.continuationNotes.first ?? nil != nil)
        await harness.coordinator.stop()
    }

    @Test func repeatedInputResetsSettleWindow() async {
        let firstScreen = snapshot(windowTitle: "Antes", elements: [element("e1", title: "Botão")])
        let secondScreen = snapshot(windowTitle: "Depois", elements: [element("e2", title: "Novo")])
        let observer = FakeObserver(snapshot: firstScreen)
        let box = EventBox()
        let (stream, write) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let freshStep = stepOn("e2", generation: 2)

        let router = FakeTurnRouter(
            routeHandler: { _, context in
                if context.snapshot?.windowTitle == "Antes" {
                    return .planner(stream: stream)
                }
                await box.recordContinuation(note: context.plannerNote)
                return .planner(stream: makePlannedStream([.action(freshStep), .control(.done)]))
            },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.action(freshStep), .control(.done)])
            }
        )
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            stopsOnUserInput: { false }
        )

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("continua")) }
        #expect(await waitUntil { await router.routedContexts.count == 1 })

        await harness.coordinator.handleUserInputEvent(.mouseClicked)
        let waitedFirst = await waitUntil(timeout: .seconds(2)) { harness.time.sleeperCount >= 2 }
        #expect(waitedFirst)
        if waitedFirst {
            harness.time.advance(by: .milliseconds(300))
            await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
            await harness.coordinator.handleUserInputEvent(.scrollWheel)
            harness.time.advance(by: .milliseconds(400))
            // Only 400 ms after the second event: must not have settled yet.
            try? await Task.sleep(for: .milliseconds(30))
            #expect(await box.continuationCount == 0)
            harness.time.advance(by: .milliseconds(300))
        }
        write.finish()
        await turn.value

        #expect(await box.continuationCount == 1)
        #expect(await harness.executor.executedSteps.map(\.provenance?.snapshotGeneration) == [2])
        await harness.coordinator.stop()
    }

    @Test func continuousInputEndsAtCeiling() async {
        let (stream, write) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: stream) })
        let overlay = LoopFakeOverlay()
        let harness = LoopTestHarness(
            router: router,
            overlay: overlay,
            configuration: SessionCoordinatorConfiguration(turnTimeLimit: .seconds(120), interruptedDisplayDuration: .milliseconds(120)),
            stopsOnUserInput: { false }
        )

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("faz isso")) }
        #expect(await waitUntil { await router.routedContexts.count == 1 })

        await harness.coordinator.handleUserInputEvent(.mouseClicked)
        let waiting = await waitUntil(timeout: .seconds(2)) { harness.time.sleeperCount >= 2 }
        #expect(waiting)
        if waiting {
            for _ in 0..<125 {
                harness.time.advance(by: .milliseconds(500))
                let settled = await waitUntil(timeout: .milliseconds(50)) {
                    if harness.time.sleeperCount >= 2 { return true }
                    return await harness.coordinator.state == .idle
                }
                let state = await harness.coordinator.state
                if !settled || state == .idle { break }
                await harness.coordinator.handleUserInputEvent(.mouseClicked)
            }
        }
        write.finish()
        await turn.value

        #expect(await harness.executor.executedSteps.isEmpty)
        let errors = await overlay.states.filter { $0.0 == .error }
        #expect(!errors.isEmpty)
        await harness.coordinator.stop()
    }

    @Test func inputDuringTypingStopsRemainingGroupsAndContinues() async {
        let field = element("e1", role: .textField, title: "Texto")
        let firstScreen = snapshot(windowTitle: "Nota", elements: [field], focused: field.id)
        let secondScreen = snapshot(windowTitle: "Nota editada", elements: [field], focused: field.id)

        let input = CountingInput()
        let apps = FakeApplicationController(runningApplications: [LoopTestFixtures.sampleApp, otherApp])
        let reader = FakeAccessibilityReader(snapshots: [firstScreen], frontmost: LoopTestFixtures.sampleApp)
        let executor = ActionExecutor(
            input: input,
            applications: apps,
            accessibility: reader,
            clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) },
            stopsOnUserInput: { false }
        )
        let observer = FakeObserver(snapshot: firstScreen)
        let overlay = LoopFakeOverlay()
        let time = ManualTimeSource()
        let box = EventBox()
        let typingStep = LoopTestFixtures.step(.typeText(text: "linha um\nlinha dois\nlinha tres", into: .focused))

        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(typingStep)])) },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.control(.done)])
            }
        )
        var dependencies = SessionCoordinator.Dependencies(
            router: router,
            gate: FakeStepGate(),
            executor: executor,
            observer: observer,
            voice: FakeVoiceIO(),
            overlay: overlay,
            journal: ActionJournal(),
            eventBus: EventBus(),
            userActivity: nil
        )
        dependencies.stopsOnUserInput = { false }
        let coordinator = SessionCoordinator(
            dependencies: dependencies,
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)),
            system: .mac,
            timeSource: time.source
        )

        input.onFirstExecute = { [observer, coordinator, box] in
            await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
            await coordinator.handleUserInputEvent(.keyPressed)
            await box.markSent()
        }

        await coordinator.start()
        let turn = Task { await coordinator.runTurn(transcript: LoopTestFixtures.asked("escreve três linhas")) }

        await settle(in: time, after: box)
        await turn.value

        #expect(input.base.recordedPrimitives().count == 1)
        #expect(await box.continuationCount == 1)
        #expect(await box.continuationNotes.first ?? nil != nil)
        await coordinator.stop()
    }

    @Test func inputWhileQuestionOpenClosesQuestionAndReasks() async {
        let firstScreen = snapshot(windowTitle: "Conversa A", elements: [element("e1", title: "Enviar")])
        let secondScreen = snapshot(windowTitle: "Conversa B", elements: [element("e1", title: "Enviar")])
        let observer = FakeObserver(snapshot: firstScreen)
        let gate = makeConfirmationGate(summary: "Enviar mensagem?", category: .sendOrPublish)
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let box = EventBox()
        let firstStep = stepOn("e1", generation: 1)
        let secondStep = stepOn("e1", generation: 2)

        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(firstStep)])) },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.action(secondStep), .control(.done)])
            }
        )
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            gate: gate,
            overlay: overlay,
            stopsOnUserInput: { false }
        )

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("envia a mensagem")) }
        #expect(await waitUntil { await harness.coordinator.hasPendingConfirmation })
        let firstQuestionID = await overlay.confirmationRequests.first?.id

        await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
        await harness.coordinator.handleUserInputEvent(.scrollWheel)
        // A late approval for the closed question must not execute anything.
        if let firstQuestionID {
            await harness.coordinator.resolveConfirmation(id: firstQuestionID, approved: true)
        }
        await settle(in: harness.time)

        #expect(await waitUntil(timeout: .seconds(2)) { await overlay.confirmationRequests.count == 2 })
        if let secondQuestionID = await overlay.confirmationRequests.last?.id, secondQuestionID != firstQuestionID {
            await harness.coordinator.resolveConfirmation(id: secondQuestionID, approved: true)
        }
        await turn.value

        #expect(await overlay.confirmationRequests.count == 2)
        #expect(await harness.executor.executedSteps.map(\.provenance?.snapshotGeneration) == [2])
        #expect(await box.continuationCount == 1)
        await harness.coordinator.stop()
    }

    @Test func localStepsContinueWhenTargetRemains() async {
        let btn1 = element("e1", title: "Abrir", frame: Rect(x: 100, y: 200, width: 80, height: 32))
        let btn2 = element("e2", title: "Fechar", frame: Rect(x: 200, y: 200, width: 80, height: 32))
        let firstScreen = snapshot(windowTitle: "App", elements: [btn1, btn2])
        let movedBtn2 = element("e9", title: "Fechar", frame: Rect(x: 200, y: 200, width: 80, height: 32))
        let secondScreen = snapshot(windowTitle: "App", elements: [btn1, movedBtn2])
        let observer = FakeObserver(snapshot: firstScreen)
        let overlay = LoopFakeOverlay()
        let box = EventBox()
        let steps = [stepOn("e1", generation: 1, origin: .fastPath), stepOn("e2", generation: 1, origin: .fastPath)]

        let router = FakeTurnRouter(routeHandler: { _, _ in .local(steps: steps) })
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            overlay: overlay,
            stopsOnUserInput: { false }
        )

        await overlay.onShow { state in
            guard state == .acting, await box.markTriggered() else { return }
            await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
            await harness.coordinator.handleUserInputEvent(.mouseClicked)
            await box.markSent()
        }

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("abre e fecha")) }
        await settle(in: harness.time, after: box)
        await turn.value

        #expect(await harness.executor.executedSteps.count == 2)
        await harness.coordinator.stop()
    }

    @Test func localStepsEndWhenTargetIsGone() async {
        let btn1 = element("e1", title: "Abrir")
        let firstScreen = snapshot(windowTitle: "App", elements: [btn1])
        let secondScreen = snapshot(windowTitle: "App", elements: [])
        let observer = FakeObserver(snapshot: firstScreen)
        let overlay = LoopFakeOverlay()
        let box = EventBox()
        let step = stepOn("e1", generation: 1, origin: .fastPath)

        let router = FakeTurnRouter(routeHandler: { _, _ in .local(steps: [step]) })
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            overlay: overlay,
            stopsOnUserInput: { false }
        )

        await overlay.onShow { state in
            guard state == .acting, await box.markTriggered() else { return }
            await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
            await harness.coordinator.handleUserInputEvent(.mouseClicked)
            await box.markSent()
        }

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("abre")) }
        await settle(in: harness.time, after: box)
        await turn.value

        #expect(await harness.executor.executedSteps.isEmpty)
        let errors = await overlay.states.filter { $0.0 == .error }
        #expect(!errors.isEmpty)
        await harness.coordinator.stop()
    }

    @Test func otherAppDoesNotReceiveStepsBeforeSettling() async {
        let field = element("e1", role: .textField, title: "Campo")
        let firstScreen = snapshot(windowTitle: "Mail", elements: [field], focused: field.id, app: LoopTestFixtures.sampleApp)
        let otherField = element("e1", role: .textField, title: "Outro", app: otherApp)
        let otherScreen = snapshot(windowTitle: "Outro", elements: [otherField], focused: otherField.id, app: otherApp)

        let input = CountingInput()
        let apps = FakeApplicationController(runningApplications: [LoopTestFixtures.sampleApp, otherApp])
        let reader = FakeAccessibilityReader(snapshots: [firstScreen], frontmost: LoopTestFixtures.sampleApp)
        let executor = ActionExecutor(
            input: input,
            applications: apps,
            accessibility: reader,
            clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) },
            stopsOnUserInput: { false }
        )
        let observer = FakeObserver(snapshot: firstScreen)
        let overlay = LoopFakeOverlay()
        let time = ManualTimeSource()
        let box = EventBox()
        let step = LoopTestFixtures.step(.click(target: .point(Point(x: 140, y: 216)), button: .left, count: 1))

        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step)])) },
            continueHandler: { _, _ in
                await box.recordContinuation(note: "continued")
                return makePlannedStream([.control(.done)])
            }
        )
        var dependencies = SessionCoordinator.Dependencies(
            router: router,
            gate: FakeStepGate(),
            executor: executor,
            observer: observer,
            voice: FakeVoiceIO(),
            overlay: overlay,
            journal: ActionJournal(),
            eventBus: EventBus(),
            userActivity: nil
        )
        dependencies.stopsOnUserInput = { false }
        let coordinator = SessionCoordinator(
            dependencies: dependencies,
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)),
            system: .mac,
            timeSource: time.source
        )

        await overlay.onShow { state in
            guard state == .acting, await box.markTriggered() else { return }
            reader.setSnapshots([otherScreen], frontmost: otherApp)
            await observer.setObservation(ObservationUpdate(snapshot: otherScreen, generation: 2))
            await coordinator.handleUserInputEvent(.mouseClicked)
            await box.markSent()
        }

        await coordinator.start()
        let turn = Task { await coordinator.runTurn(transcript: LoopTestFixtures.asked("clica")) }
        let waited = await waitUntil(timeout: .seconds(5)) { await box.didSend && time.sleeperCount >= 2 }
        #expect(waited)
        #expect(apps.recordedActivatedApplications().isEmpty)
        #expect(input.base.recordedPrimitives().isEmpty)
        #expect(reader.recordedActions().isEmpty)
        if waited { time.advance(by: .milliseconds(700)) }
        await turn.value

        #expect(apps.recordedActivatedApplications().isEmpty)
        #expect(input.base.recordedPrimitives().isEmpty)
        #expect(reader.recordedActions().isEmpty)
        #expect(await box.continuationCount == 1)
        await coordinator.stop()
    }

    @Test func switchOnKeepsStoppingOnUserInput() async {
        let first = LoopTestFixtures.step(.wait(milliseconds: 5))
        let (next, write) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(first)])) },
            continueHandler: { _, _ in next }
        )
        let harness = LoopTestHarness(router: router, stopsOnUserInput: { true })
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("executa passos"))
        #expect(await waitUntil {
            let count = await harness.executor.executedSteps.count
            let state = await harness.coordinator.state
            return count == 1 && state == .thinking
        })

        await harness.coordinator.handleUserInputEvent(.mouseClicked)
        #expect(await waitUntil { await collector.interrupts() == [.userMouse] })
        write.finish()
        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test func movementAloneLeavesRequestRunning() async {
        let first = LoopTestFixtures.step(.wait(milliseconds: 5))
        let (next, write) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(first)])) },
            continueHandler: { _, _ in next }
        )
        let harness = LoopTestHarness(router: router, stopsOnUserInput: { false })
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("executa passos"))
        #expect(await waitUntil {
            let count = await harness.executor.executedSteps.count
            let state = await harness.coordinator.state
            return count == 1 && state == .thinking
        })

        await harness.coordinator.handleUserInputEvent(.mouseMoved)
        #expect(await collector.interrupts().isEmpty)
        #expect(harness.time.sleeperCount <= 1)
        write.yield(.control(.done))
        write.finish()
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test func escapeStillStopsWhenSwitchIsOff() async {
        let first = LoopTestFixtures.step(.wait(milliseconds: 5))
        let (next, write) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(first)])) },
            continueHandler: { _, _ in next }
        )
        let harness = LoopTestHarness(router: router, stopsOnUserInput: { false })
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("executa passos"))
        #expect(await waitUntil {
            let count = await harness.executor.executedSteps.count
            let state = await harness.coordinator.state
            return count == 1 && state == .thinking
        })

        let now = Date(timeIntervalSince1970: 10_000)
        await harness.coordinator.handleUserInputEvent(.escapePressed(now))
        await harness.coordinator.handleUserInputEvent(.escapePressed(now.addingTimeInterval(0.3)))
        #expect(await waitUntil { await collector.interrupts() == [.escapeKey] })
        write.finish()
        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test func stopOnInputDetailTextMatchesDecision() {
        #expect(
            ConfirmationPreferencesStrings.stopOnInputDetail(locale: .ptBR)
                == "Desligado, o pedido continua de onde a tela estiver depois que você usar o mouse ou o teclado. Esc e “Versailles, para” sempre param."
        )
        #expect(
            ConfirmationPreferencesStrings.stopOnInputDetail(locale: .en)
                == "When off, the request goes on from the screen as you left it after using the mouse or the keyboard. Esc and “Versailles, stop” always stop it."
        )
    }

    // MARK: - Review follow-up tests (points 1 and 4)

    private func typedTranscript(_ text: String) -> Transcript {
        var transcript = LoopTestFixtures.transcript(text)
        transcript.origin = .typed
        return transcript
    }

    private func collectTurnFinishDetails(from coordinator: SessionCoordinator) async -> (Box<[String?]>, Task<Void, Never>) {
        let details = Box<[String?]>([])
        let timing = await coordinator.subscribeTiming()
        let task = Task {
            for await event in timing where event.stage == .turnFinished {
                details.value.append(event.detail)
            }
        }
        return (details, task)
    }

    @Test func succeededSingleLocalStepFinishesWithoutTargetChanged() async {
        let firstScreen = snapshot(windowTitle: "App", elements: [element("e1", title: "Spotify")])
        let observer = FakeObserver(snapshot: firstScreen)
        let overlay = LoopFakeOverlay()
        let coordinatorBox = Box<SessionCoordinator?>(nil)
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Spotify"),
            origin: .fastPath
        )
        let executor = FakeStepExecutor { executed in
            if let coordinator = coordinatorBox.value {
                await coordinator.handleUserInputEvent(.scrollWheel)
            }
            return ActionExecutionResult(
                step: executed,
                outcome: .success,
                duration: .zero,
                effectApplied: true
            )
        }
        let harness = LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: [step], spokenReply: "Abri o Spotify.") }),
            executor: executor,
            overlay: overlay,
            stopsOnUserInput: { false }
        )
        coordinatorBox.value = harness.coordinator
        let (details, timingTask) = await collectTurnFinishDetails(from: harness.coordinator)

        await harness.coordinator.start()
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("abre o Spotify"))
        timingTask.cancel()

        #expect(await harness.executor.executedSteps.count == 1)
        let errors = await overlay.states.filter { $0.0 == .error }
        #expect(errors.isEmpty)
        #expect(details.value == ["done"])
        await harness.coordinator.stop()
    }

    @Test func succeededLocalStepContinuesWithRemainingSteps() async {
        let btn1 = element("e1", title: "Abrir", frame: Rect(x: 100, y: 200, width: 80, height: 32))
        let btn2 = element("e2", title: "Fechar", frame: Rect(x: 200, y: 200, width: 80, height: 32))
        let movedBtn2 = element("e9", title: "Fechar", frame: Rect(x: 200, y: 200, width: 80, height: 32))
        let firstScreen = snapshot(windowTitle: "App", elements: [btn1, btn2])
        let secondScreen = snapshot(windowTitle: "App", elements: [btn1, movedBtn2])
        let observer = FakeObserver(snapshot: firstScreen)
        let overlay = LoopFakeOverlay()
        let box = EventBox()
        let coordinatorBox = Box<SessionCoordinator?>(nil)
        let steps = [stepOn("e1", generation: 1, origin: .fastPath), stepOn("e2", generation: 1, origin: .fastPath)]
        let executor = FakeStepExecutor { executed in
            if executed.id == steps[0].id, let coordinator = coordinatorBox.value {
                await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
                await coordinator.handleUserInputEvent(.scrollWheel)
                await box.markSent()
            }
            return ActionExecutionResult(
                step: executed,
                outcome: .success,
                duration: .zero,
                effectApplied: true
            )
        }
        let harness = LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: steps) }),
            executor: executor,
            overlay: overlay,
            stopsOnUserInput: { false }
        )
        coordinatorBox.value = harness.coordinator
        let (details, timingTask) = await collectTurnFinishDetails(from: harness.coordinator)

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("abre e fecha")) }
        await settle(in: harness.time, after: box)
        await turn.value
        timingTask.cancel()

        let executed = await harness.executor.executedSteps
        #expect(executed.count == 2)
        #expect(executed.last?.action == .click(target: .element(ElementID(rawValue: "e9")), button: .left, count: 1))
        let errors = await overlay.states.filter { $0.0 == .error }
        #expect(errors.isEmpty)
        #expect(details.value == ["done"])
        await harness.coordinator.stop()
    }

    @Test func partiallyAppliedLocalStepReportsTargetChanged() async {
        let firstScreen = snapshot(windowTitle: "App", elements: [element("e1", title: "Enviar")])
        let observer = FakeObserver(snapshot: firstScreen)
        let overlay = LoopFakeOverlay()
        let coordinatorBox = Box<SessionCoordinator?>(nil)
        let step = stepOn("e1", generation: 1, origin: .fastPath)
        let executor = FakeStepExecutor { executed in
            if let coordinator = coordinatorBox.value {
                await coordinator.handleUserInputEvent(.scrollWheel)
            }
            return ActionExecutionResult(
                step: executed,
                outcome: .cancelled,
                duration: .zero,
                effectApplied: true
            )
        }
        let harness = LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: [step]) }),
            executor: executor,
            overlay: overlay,
            stopsOnUserInput: { false }
        )
        coordinatorBox.value = harness.coordinator
        let (details, timingTask) = await collectTurnFinishDetails(from: harness.coordinator)

        await harness.coordinator.start()
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("envia"))
        timingTask.cancel()

        let errors = await overlay.states.filter { $0.0 == .error }
        #expect(!errors.isEmpty)
        #expect(details.value == ["target-changed"])
        await harness.coordinator.stop()
    }

    @Test func typedRequestIgnoresSingleSubmissionKeyRightAfterStart() async {
        let screen = snapshot(windowTitle: "App", elements: [element("e1", title: "Abrir")])
        let observer = FakeObserver(snapshot: screen)
        let (holdStream, holdWrite) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: holdStream) })
        let harness = LoopTestHarness(observer: observer, router: router, stopsOnUserInput: { false })
        let step = stepOn("e1", generation: 1)

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: typedTranscript("abre isso")) }
        #expect(await waitUntil { await router.routedContexts.count == 1 })

        await harness.coordinator.handleUserInputEvent(.keyPressed)
        holdWrite.yield(.action(step))
        holdWrite.yield(.control(.done))
        holdWrite.finish()
        let finished = await waitUntil(timeout: .seconds(2)) { await harness.coordinator.state == .idle }
        if !finished, let next = harness.time.nextWake, next - harness.time.elapsed <= .milliseconds(700) {
            harness.time.advance(by: .milliseconds(700))
        }
        await turn.value

        #expect(await router.routedContexts.count == 1)
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(harness.time.elapsed == .zero)
        await harness.coordinator.stop()
    }

    @Test func typedRequestIgnoresSingleSubmissionClickRightAfterStart() async {
        let screen = snapshot(windowTitle: "App", elements: [element("e1", title: "Abrir")])
        let observer = FakeObserver(snapshot: screen)
        let (holdStream, holdWrite) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: holdStream) })
        let harness = LoopTestHarness(observer: observer, router: router, stopsOnUserInput: { false })
        let step = stepOn("e1", generation: 1)

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: typedTranscript("abre isso")) }
        #expect(await waitUntil { await router.routedContexts.count == 1 })

        await harness.coordinator.handleUserInputEvent(.mouseClicked)
        holdWrite.yield(.action(step))
        holdWrite.yield(.control(.done))
        holdWrite.finish()
        let finished = await waitUntil(timeout: .seconds(2)) { await harness.coordinator.state == .idle }
        if !finished, let next = harness.time.nextWake, next - harness.time.elapsed <= .milliseconds(700) {
            harness.time.advance(by: .milliseconds(700))
        }
        await turn.value

        #expect(await router.routedContexts.count == 1)
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(harness.time.elapsed == .zero)
        await harness.coordinator.stop()
    }

    @Test func typedRequestIntervenesOnSecondKeyRightAfterStart() async {
        let firstScreen = snapshot(windowTitle: "Antes", elements: [element("e1", title: "Abrir")])
        let secondScreen = snapshot(windowTitle: "Depois", elements: [element("e2", title: "Novo")])
        let observer = FakeObserver(snapshot: firstScreen)
        let box = EventBox()
        let (oldStream, oldWrite) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let freshStep = stepOn("e2", generation: 2)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: oldStream) },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.action(freshStep), .control(.done)])
            }
        )
        let harness = LoopTestHarness(observer: observer, router: router, stopsOnUserInput: { false })

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: typedTranscript("abre isso")) }
        #expect(await waitUntil { await router.routedContexts.count == 1 })

        await harness.coordinator.handleUserInputEvent(.keyPressed)
        await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
        await harness.coordinator.handleUserInputEvent(.keyPressed)
        oldWrite.yield(.action(stepOn("e1", generation: 1)))
        oldWrite.finish()
        await settle(in: harness.time)
        await turn.value

        #expect(await box.continuationCount == 1)
        #expect(await harness.executor.executedSteps.map(\.provenance?.snapshotGeneration) == [2])
        await harness.coordinator.stop()
    }

    @Test func typedRequestIntervenesOnScrollRightAfterStart() async {
        let firstScreen = snapshot(windowTitle: "Antes", elements: [element("e1", title: "Abrir")])
        let secondScreen = snapshot(windowTitle: "Depois", elements: [element("e2", title: "Novo")])
        let observer = FakeObserver(snapshot: firstScreen)
        let box = EventBox()
        let (oldStream, oldWrite) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let freshStep = stepOn("e2", generation: 2)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: oldStream) },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.action(freshStep), .control(.done)])
            }
        )
        let harness = LoopTestHarness(observer: observer, router: router, stopsOnUserInput: { false })

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: typedTranscript("abre isso")) }
        #expect(await waitUntil { await router.routedContexts.count == 1 })

        await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
        await harness.coordinator.handleUserInputEvent(.scrollWheel)
        oldWrite.yield(.action(stepOn("e1", generation: 1)))
        oldWrite.finish()
        await settle(in: harness.time)
        await turn.value

        #expect(await box.continuationCount == 1)
        #expect(await harness.executor.executedSteps.map(\.provenance?.snapshotGeneration) == [2])
        await harness.coordinator.stop()
    }

    @Test func typedRequestIntervenesOnKeyAfterSubmissionGrace() async {
        let firstScreen = snapshot(windowTitle: "Antes", elements: [element("e1", title: "Abrir")])
        let secondScreen = snapshot(windowTitle: "Depois", elements: [element("e2", title: "Novo")])
        let observer = FakeObserver(snapshot: firstScreen)
        let box = EventBox()
        let (oldStream, oldWrite) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let freshStep = stepOn("e2", generation: 2)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: oldStream) },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.action(freshStep), .control(.done)])
            }
        )
        let harness = LoopTestHarness(observer: observer, router: router, stopsOnUserInput: { false })

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: typedTranscript("abre isso")) }
        #expect(await waitUntil { await router.routedContexts.count == 1 })

        harness.time.advance(by: .milliseconds(260))
        await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
        await harness.coordinator.handleUserInputEvent(.keyPressed)
        oldWrite.yield(.action(stepOn("e1", generation: 1)))
        oldWrite.finish()
        await settle(in: harness.time)
        await turn.value

        #expect(await box.continuationCount == 1)
        #expect(await harness.executor.executedSteps.map(\.provenance?.snapshotGeneration) == [2])
        await harness.coordinator.stop()
    }

    @Test func shortcutRequestIntervenesOnKeyRightAfterStart() async {
        let firstScreen = snapshot(windowTitle: "Antes", elements: [element("e1", title: "Abrir")])
        let secondScreen = snapshot(windowTitle: "Depois", elements: [element("e2", title: "Novo")])
        let observer = FakeObserver(snapshot: firstScreen)
        let box = EventBox()
        let (oldStream, oldWrite) = AsyncThrowingStream<PlannedStep, Error>.makeStream()
        let freshStep = stepOn("e2", generation: 2)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: oldStream) },
            continueHandler: { _, context in
                await box.recordContinuation(note: context.plannerNote)
                return makePlannedStream([.action(freshStep), .control(.done)])
            }
        )
        let harness = LoopTestHarness(observer: observer, router: router, stopsOnUserInput: { false })

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("abre isso")) }
        #expect(await waitUntil { await router.routedContexts.count == 1 })

        await observer.setObservation(ObservationUpdate(snapshot: secondScreen, generation: 2))
        await harness.coordinator.handleUserInputEvent(.keyPressed)
        oldWrite.yield(.action(stepOn("e1", generation: 1)))
        oldWrite.finish()
        await settle(in: harness.time)
        await turn.value

        #expect(await box.continuationCount == 1)
        #expect(await harness.executor.executedSteps.map(\.provenance?.snapshotGeneration) == [2])
        await harness.coordinator.stop()
    }

    // MARK: - Third review pass tests (items 1-4)

    @Test func playerControlsRevealContinuesAfterIntervention() async {
        let initial = snapshot(windowTitle: "Vídeo", elements: [Screens.player])
        let time0 = element("t", role: .staticText, title: "1:00 / 10:00", frame: Rect(x: 100, y: 580, width: 80, height: 14))
        let revealed = snapshot(windowTitle: "Vídeo", elements: [Screens.player, Screens.bar, time0])
        let observer = FakeObserver(snapshot: initial)
        let overlay = LoopFakeOverlay()
        let box = EventBox()
        let coordinatorBox = Box<SessionCoordinator?>(nil)
        let executor = FakeStepExecutor { executed in
            if case .moveMouse = executed.action, await box.markTriggered(), let coordinator = coordinatorBox.value {
                await observer.setObservation(ObservationUpdate(snapshot: revealed, generation: 2))
                await coordinator.handleUserInputEvent(.scrollWheel)
                await box.markSent()
                return ActionExecutionResult(step: executed, outcome: .cancelled, duration: .zero, effectApplied: false)
            }
            return ActionExecutionResult(step: executed, outcome: .success, duration: .zero, effectApplied: true)
        }
        let router = FakeTurnRouter(routeHandler: { _, _ in
            .planner(stream: makePlannedStream([.action(stepOn("t", generation: 2)), .control(.done)]))
        })
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            executor: executor,
            overlay: overlay,
            stopsOnUserInput: { false }
        )
        coordinatorBox.value = harness.coordinator
        let (details, timingTask) = await collectTurnFinishDetails(from: harness.coordinator)

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("Vai pro meio.")) }
        await settle(in: harness.time, after: box)
        let finished = await waitUntil(timeout: .seconds(2)) { await harness.coordinator.state == .idle }
        if !finished {
            turn.cancel()
        }
        await turn.value
        timingTask.cancel()

        #expect(finished)
        #expect(await harness.coordinator.state == .idle)
        #expect(await harness.executor.executedSteps.last?.provenance?.snapshotGeneration == 2)
        #expect(await router.routedContexts.count == 1)
        #expect(details.value == ["done"])
        await harness.coordinator.stop()
    }

    @Test func localStepFailureAfterInterventionDoesNotRepeatCompletedSteps() async {
        let e1 = element("e1", title: "Um")
        let e2 = element("e2", title: "Dois")
        let e3 = element("e3", title: "Três")
        let screen = snapshot(windowTitle: "App", elements: [e1, e2, e3])
        let observer = FakeObserver(snapshot: screen)
        let box = EventBox()
        let coordinatorBox = Box<SessionCoordinator?>(nil)
        let steps = [
            stepOn("e1", generation: 1, origin: .fastPath),
            stepOn("e2", generation: 1, origin: .fastPath),
            stepOn("e3", generation: 1, origin: .fastPath),
        ]
        let attempted = Box<[String]>([])
        let executor = FakeStepExecutor { executed in
            if case let .click(.element(id), _, _) = executed.action {
                attempted.value.append(id.rawValue)
                if id.rawValue == "e3" {
                    if await box.markTriggered(), let coordinator = coordinatorBox.value {
                        await coordinator.handleUserInputEvent(.scrollWheel)
                        await box.markSent()
                        return ActionExecutionResult(step: executed, outcome: .cancelled, duration: .zero, effectApplied: false)
                    }
                    return ActionExecutionResult(
                        step: executed,
                        outcome: .failed(reason: "target gone"),
                        duration: .zero,
                        effectApplied: false,
                        targetChanged: true
                    )
                }
            }
            return ActionExecutionResult(step: executed, outcome: .success, duration: .zero, effectApplied: true)
        }
        let router = FakeTurnRouter(routeHandler: { _, _ in .local(steps: steps) })
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            executor: executor,
            stopsOnUserInput: { false }
        )
        coordinatorBox.value = harness.coordinator
        let (details, timingTask) = await collectTurnFinishDetails(from: harness.coordinator)

        await harness.coordinator.start()
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("clica nos três")) }
        await settle(in: harness.time, after: box)
        await turn.value
        timingTask.cancel()

        #expect(await router.routedContexts.count == 1)
        #expect(attempted.value == ["e1", "e2", "e3", "e3"])
        #expect(details.value == ["failed"])
        await harness.coordinator.stop()
    }

    @Test func volumeStepsAreNotSkippedAfterIntervention() async {
        let screen = snapshot(windowTitle: "App", elements: [])
        let observer = FakeObserver(snapshot: screen)
        let box = EventBox()
        let coordinatorBox = Box<SessionCoordinator?>(nil)
        let turnIndex = Box(0)
        let turn2Succeeded = Box(0)
        let volStep: @Sendable () -> ActionStep = {
            ActionStep(id: UUID(), action: ScreenIntentResolver.volumeUpKey, origin: .fastPath)
        }
        let executor = FakeStepExecutor { executed in
            if turnIndex.value == 2 {
                if await box.markTriggered(), let coordinator = coordinatorBox.value {
                    await coordinator.handleUserInputEvent(.scrollWheel)
                    await box.markSent()
                    return ActionExecutionResult(step: executed, outcome: .cancelled, duration: .zero, effectApplied: false)
                }
                turn2Succeeded.value += 1
            }
            return ActionExecutionResult(step: executed, outcome: .success, duration: .zero, effectApplied: true)
        }
        let router = FakeTurnRouter(routeHandler: { _, _ in
            if turnIndex.value == 1 {
                return .local(steps: [volStep(), volStep()])
            }
            return .local(steps: [volStep(), volStep(), volStep(), volStep()])
        })
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            executor: executor,
            stopsOnUserInput: { false }
        )
        coordinatorBox.value = harness.coordinator

        await harness.coordinator.start()
        turnIndex.value = 1
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("aumenta o volume"))
        #expect(await harness.executor.executedSteps.count == 2)

        turnIndex.value = 2
        var second = LoopTestFixtures.asked("aumenta mais")
        second.continuesLastAction = true
        let turn = Task { await harness.coordinator.runTurn(transcript: second) }
        await settle(in: harness.time, after: box)
        await turn.value

        #expect(turn2Succeeded.value == 2)
        await harness.coordinator.stop()
    }

    @Test func continuousScrollReportsMessageAndReturnsToIdleOnIntervention() async {
        let observer = ContinuousScrollRequestTests.movingPage()
        let overlay = LoopFakeOverlay()
        let box = EventBox()
        let coordinatorBox = Box<SessionCoordinator?>(nil)
        let request = ContinuousActionRequest(
            action: .scroll(target: .focused, dx: 0, dy: -300),
            stepInterval: .milliseconds(500),
            timeLimit: .seconds(10)
        )
        let executor = FakeStepExecutor { executed in
            if await box.markTriggered(), let coordinator = coordinatorBox.value {
                await coordinator.handleUserInputEvent(.keyPressed)
                await box.markSent()
            }
            return ActionExecutionResult(step: executed, outcome: .cancelled, duration: .zero, effectApplied: false)
        }
        let router = FakeTurnRouter(routeHandler: { _, _ in .continuous(request) })
        let harness = LoopTestHarness(
            observer: observer,
            router: router,
            executor: executor,
            overlay: overlay,
            stopsOnUserInput: { false }
        )
        coordinatorBox.value = harness.coordinator

        await harness.coordinator.start()
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("continua rolando"))

        #expect(await harness.coordinator.state == .idle)
        #expect(await harness.executor.executedSteps.count == 1)
        let errors = await overlay.states.filter { $0.0 == .error }
        #expect(errors.contains { $0.1 == PersonIntervention.stoppedAfterInputMessage() })
        await harness.coordinator.stop()
    }
}
