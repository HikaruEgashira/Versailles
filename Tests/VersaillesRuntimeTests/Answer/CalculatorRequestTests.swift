import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

private let browser = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
private let calculator = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 9)

private func typed(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                      providerID: FastPathEngine.typedProviderID)
}

private func sum(_ keys: String, app: String = "Calculadora") -> [Action] {
    [.openApplication(name: app), Action(line: "press escape")!, .typeText(text: keys, into: .focused)]
}

@Suite("A sum for the calculator, typed with no model")
struct CalculatorRequestTests {
    @Test(arguments: [
        ("abre a calculadora e calcula 90 vezes 52", "90*52="),
        ("Abre a calculadora. Calcula 90 vezes 52.", "90*52="),
        ("por favor abre a calculadora e faz a conta de 12 mais 7", "12+7="),
        ("abre a calculadora e quanto é 100 dividido por 8", "100/8="),
        ("abre a calculadora e calcula 1.200 menos 350", "1200-350="),
        ("abrir calculadora e calcule 1,5 vezes 4", "1,5*4="),
        ("abre a calculadora e calcula noventa vezes cinquenta e dois", "90*52="),
        ("calcula 90 vezes 52 na calculadora", "90*52="),
        ("quanto é 7 vezes 8 na calculadora?", "56"),
        ("abre a Calculadora e faz 12 vezes 8", "12*8="), ("abre a calculadora, faz 12 mais 8", "12+8="),
        ("abre a calculadora e faça 100 menos 8", "100-8="), ("faz 12 dividido por 8 na calculadora", "12/8="),
        ("abre a calculadora e faz doze vezes oito", "12*8="),
        // The result is to be told as well.
        ("abre a Calculadora e faz 12 vezes 8 e me diz quanto é", "12*8="), ("abre a calculadora e faz 12 vezes 8, quanto dá?", "12*8="),
        ("Abre a calculadora e calcula 90 vezes 52 e me fala o resultado.", "90*52="), ("calcula 90 vezes 52 na calculadora e me diz quanto deu", "90*52="),
    ])
    func read(_ said: String, _ keys: String) {
        let expected = keys == "56" ? "7*8=" : keys
        #expect(CalculatorRequest.read(said, locale: "pt-BR")?.keys == expected)
    }

    @Test(arguments: [
        "abre a calculadora", "calcula 90 vezes 52", "quanto é 90 vezes 52", "abre o Notas e calcula 90 vezes 52",
        "abre a calculadora e calcula o imposto do salário", "abre a calculadora e calcula 15% de 80",
        "abre a calculadora e calcula 2 mais 3 vezes 4", "abre a calculadora e manda 90 vezes 52 para a Ana",
        "calcula 90 vezes 52 na calculadora e manda para a Ana", "fecha a calculadora",
        // Something is left, or is to be told.
        "abre a calculadora e faz 12 vezes 8 e copia o resultado", "abre a calculadora e faz 12 vezes 8 e me diz quanto é e manda para a Ana",
        "abre a calculadora e calcula 10 dividido por 3 e me diz quanto é", "abre a calculadora e faz a conta de luz", "abre a calculadora e faz 3 vezes",
        "abre a calculadora e faz a mesma conta", "abre as Notas e faz 12 vezes 8", "faz 12 vezes 8", "não abre a calculadora e faz 12 vezes 8",
        // The display cuts the result: nobody could tell that it is the one.
        "abre a calculadora e faz 10 dividido por 3",
    ])
    func leftToTheModel(_ said: String) {
        #expect(CalculatorRequest.read(said, locale: "pt-BR") == nil)
    }

    @Test(arguments: [
        ("open Calculator and do 12 times 8", "12*8="), ("open the calculator and calculate 1,550 times 2", "1550*2="), ("do 12 plus 8 on the calculator", "12+8="),
        ("open Calculator and do 12 times 8 and tell me the result", "12*8="), ("open Calculator and do 12 times 8, how much is that?", "12*8="),
    ])
    func readInEnglish(_ said: String, _ keys: String) {
        #expect(CalculatorRequest.read(said, locale: "en-US")?.keys == keys)
    }

    @Test(arguments: [
        "open Calculator and do 12 times 8 and then add 3", "open Calculator and do 12 times 8 and send me the result", "open Calculator and do it 5 times",
        "open Calculator and do my taxes", "open Notes and do 12 times 8", "do 12 times 8",
    ])
    func leftToTheModelInEnglish(_ said: String) {
        #expect(CalculatorRequest.read(said, locale: "en-US") == nil)
    }

    @Test(arguments: [
        ("abre a Calculadora e faz 12 vezes 8 e me diz quanto é", "pt-BR", "12 × 8 = 96"),
        ("open Calculator and do 1550 times 2 and tell me the result", "en-US", "1,550 × 2 = 3,100"),
        ("abre a Calculadora e faz 12 vezes 8", "pt-BR", nil),
    ])
    func toldWhenAsked(_ said: String, _ locale: String, _ told: String?) {
        #expect(CalculatorRequest.read(said, locale: locale)?.told == told)
    }

    // MARK: The whole turn, with the real router and the real loop

    private static let screens: @Sendable (String, String) -> (@Sendable (AppRef, [Action]) -> AccessibilitySnapshot) = { result, old in
        { app, done in
            guard app != MacInFront.mail else { return MacInFront.editor(app, done) }
            // An old sum stays on the display until it is emptied.
            let isEmpty = done.contains { if case .press = $0 { true } else { false } }
            let typed = done.filter { if case .typeText = $0 { true } else { false } }
            return MacInFront.calculator(app, typed, result: result, before: isEmpty ? "0" : old)
        }
    }

    @Test("Done with no model once the display shows the result", arguments: [
        ("abre a Calculadora e faz 12 vezes 8", "12*8=", "96", "72"), ("abre a Calculadora e faz 12 vezes 8", "12*8=", "A exibição é 96", "A exibição é 0"),
        ("open Calculator and do 1550 times 2", "1550*2=", "3,100", "0"), ("abre a calculadora e calcula 12 vezes 8", "12*8=", "\u{200E}96", "0"),
        // The same sum was there before it.
        ("abre a Calculadora e faz 12 vezes 8", "12*8=", "96", "96"),
    ])
    func doneWithNoModel(_ request: String, _ keys: String, _ result: String, _ old: String) async {
        let run = await MacInFront(answers: ["done"], show: Self.screens(result, old)).run(request)
        #expect(run.verbs == ["open", "press", "type"])
        #expect(run.typed == [keys])
        #expect(run.calls == 0, "\(run.log)")
        #expect(run.errors.isEmpty)
    }

    @Test("Asked to be told, it is said once the display shows it", arguments: [
        ("abre a Calculadora e faz 12 vezes 8 e me diz quanto é", "96", "72", "12 × 8 = 96"),
        ("open Calculator and do 12 times 8 and tell me the result", "96", "0", "12 × 8 = 96"),
    ])
    func toldWithNoModel(_ request: String, _ result: String, _ old: String, _ told: String) async {
        let run = await MacInFront(answers: ["done"], show: Self.screens(result, old)).run(request)
        #expect(run.typed == ["12*8="])
        #expect(run.calls == 0, "\(run.log)")
        #expect(run.said.contains(told), "\(run.said)")
    }

    @Test func nothingIsToldOfAnotherNumberOnTheDisplay() async {
        let run = await MacInFront(answers: ["done"], show: Self.screens("160", "0")).run("abre a Calculadora e faz 12 vezes 8 e me diz quanto é")
        #expect(run.calls >= 1, "\(run.log)")
        #expect(!run.said.contains("12 × 8 = 96"), "\(run.said)")
    }

    /// The display already shows "0" after the Esc: a wait for a change would go to its ceiling.
    @Test func theSumGoesRightAfterTheEsc() async {
        var mac = MacInFront(answers: ["done"], show: Self.screens("96", "0"))
        let time = mac.time, pressed = Box(Duration.zero), typed = Box(Duration.zero)
        mac.reading = { if case .press = $0 { .milliseconds(455) } else { .zero } }
        mac.during = { action, _ in
            if case .press = action { pressed.value = time.elapsed }
            if case .typeText = action { typed.value = time.elapsed }
        }
        let run = await mac.run("abre a Calculadora e faz 12 vezes 8")
        #expect(run.verbs == ["open", "press", "type"])
        #expect(run.calls == 0, "\(run.log)")
        #expect(typed.value - pressed.value == .zero)
    }

    @Test func nothingIsTypedOnceAnotherApplicationCameForward() async {
        var mac = MacInFront(answers: ["done"], show: Self.screens("96", "0"))
        mac.systemFront = MacInFront.mail
        let run = await mac.run("abre a Calculadora e faz 12 vezes 8")
        #expect(run.verbs == ["open", "press"])
        #expect(run.typed.isEmpty)
        #expect(run.calls == 0, "\(run.log)")
    }

    /// The element the Esc was judged on is gone: the screen is read and the sum tried once more.
    @Test func aDisplayThatChangedWithTheEscIsReadAndTheSumTypedOnce() async {
        var mac = MacInFront(answers: ["done"], show: Self.screens("96", "0"))
        let tries = Box(0)
        mac.isGone = { action in
            guard case .typeText = action else { return false }
            tries.value += 1
            return tries.value == 1
        }
        let run = await mac.run("abre a Calculadora e faz 12 vezes 8")
        #expect(run.typed == ["12*8=", "12*8="])
        #expect(run.calls == 0, "\(run.log)")
        #expect(run.errors.isEmpty)
    }

    @Test("Another number, or none, on the display: it is not told as done, and the model goes on from there", arguments: [
        ("abre a Calculadora e faz 12 vezes 8", "8", "72"), ("abre a Calculadora e faz 12 vezes 8", "12 × 8", "0"), ("open Calculator and do 12 times 8", "Error", "0"),
        ("abre a calculadora e calcula 12 vezes 8", "160", "0"),
    ])
    func notOnTheDisplay(_ request: String, _ result: String, _ old: String) async {
        let run = await MacInFront(answers: ["done"], show: Self.screens(result, old)).run(request)
        #expect(run.typed.count == 1)
        #expect(run.calls >= 1, "\(run.log)")
    }

    /// Only a sum said with "calcula", as before: the display cuts it.
    @Test func aResultTheDisplayCutsIsTypedAsBefore() async {
        let run = await MacInFront(answers: ["done"], show: Self.screens("3,3333333", "0")).run("abre a calculadora e calcula 10 dividido por 3")
        #expect(run.typed == ["10/3="])
        #expect(run.calls == 0)
    }

    @Test func theRouterAsksNoModel() async throws {
        let decider = FakeDecisionProvider(answers: [:])
        let writer = FakeGeneratorProvider(
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            fallbackEvents: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))],
            canTurnThinkingOff: true)
        let engine = TurnRouterEngine(decisionProvider: decider, generator: writer, plannerSpeculationEnabled: false)
        let route = try await engine.route(
            transcript: typed("abre a calculadora e calcula 90 vezes 52"),
            context: RoutingContext(snapshot: AccessibilitySnapshot(app: browser, elements: [], capturedAt: Date()),
                                    sessionOpen: true))
        guard case let .local(steps, _) = route else {
            Issue.record("expected local steps, got \(route)")
            return
        }
        #expect(steps.map(\.action) == sum("90*52="))
        #expect(steps.allSatisfy { $0.origin == .fastPath })
    }

    /// The display has the keyboard and is not a text field.
    private static let display = ScreenElement(
        id: ElementID(rawValue: "d"), role: .scrollArea, rawRole: "AXScrollArea", isEnabled: true, isFocused: true,
        app: calculator)

    @Test(.timeLimit(.minutes(5))) func theWholeTurnIsThreeSteps() async {
        let executor = FakeStepExecutor()
        var screen = AccessibilitySnapshot(app: calculator, elements: [Self.display], capturedAt: Date())
        screen.focusedElement = Self.display.id
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(), gate: FakeStepGate(), executor: executor,
                observer: FakeObserver(snapshot: screen), voice: FakeVoiceIO(), overlay: FakeOverlay(),
                journal: ActionJournal(), eventBus: EventBus()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            timeSource: ManualTimeSource().source)
        await coordinator.runTurn(transcript: typed("abre a calculadora e calcula 90 vezes 52"))
        #expect(await executor.executedSteps.map(\.action) == sum("90*52="))
    }

    /// The display is not a text field: emptying it and typing the sum ask nothing.
    @Test(arguments: [ElementRole.scrollArea, .group])
    func theGateLetsTheSumThrough(_ role: ElementRole) {
        var display = Self.display
        display.role = role
        display.rawRole = role == .group ? "AXGroup" : "AXScrollArea"
        for action in sum("90*52=").dropFirst() {
            let step = ActionStep(id: UUID(), action: action, origin: .fastPath)
            let result = RiskClassifier.classify(
                step: step,
                context: SafetyContext(target: TargetContext(app: calculator, element: display), now: Date()))
            #expect(result.risk <= .low, "\(action): \(result.risk) \(result.reasons)")
        }
    }
}
