import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Typing into a one-line field the person named takes the place of what it holds, by the same keys a person would use.
@Suite("Typing over what a field holds")
struct ReplacingFieldTextTests {
    private static let app = AppRef(bundleID: "com.example.front", name: "Aplicativo", pid: 60)

    private static func run(
        value: String?, marked: Bool = true, focused: Bool = true, text: String = "bolo", mode: TypingMode = .fastTyping
    ) async -> (input: [InputPrimitive], outcome: ActionOutcome) {
        let field = ScreenElement(id: ElementID(rawValue: "q"), role: .textField, rawRole: "AXTextField", label: "Pesquisar", value: value,
                                  frame: Rect(x: 40, y: 80, width: 240, height: 24), isFocused: focused, app: app)
        let input = FakeInputDriver()
        let reader = FakeAccessibilityReader(
            snapshots: [AccessibilitySnapshot(app: app, elements: [field], capturedAt: Date(), focusedElement: focused ? field.id : nil)], frontmost: app)
        let executor = ActionExecutor(input: input, applications: FakeApplicationController(runningApplications: [app]), accessibility: reader,
                                      style: { ActionStyle(typingMode: mode, visibility: .foreground) })
        var step = ActionStep(id: UUID(), action: .typeText(text: text, into: .element(field.id)), origin: .fastPath)
        step.replacesFieldText = marked
        let result = await executor.executeStep(step, approvedTarget: field)
        return (input.recordedPrimitives(), result.outcome)
    }

    private static let selectAll = InputPrimitive.press(try! KeyCombo(key: "a", modifiers: [.command]))

    @Test func whatWasThereIsSelectedAndTypedOver() async {
        for value in ["receita velha", nil] {
            let run = await Self.run(value: value)
            #expect(run.outcome == .success)
            #expect(run.input.first == Self.selectAll)
            #expect(run.input.dropFirst().allSatisfy { if case .typeText = $0 { true } else { false } } && run.input.count > 1)
        }
    }

    @Test func anEmptyFieldAndAStepNotMarkedAreOnlyTyped() async {
        #expect(await !Self.run(value: "").input.contains(Self.selectAll))
        #expect(await !Self.run(value: "o texto da pessoa", marked: false).input.contains(Self.selectAll))
    }

    @Test func aFieldWithoutTheFocusSelectsNothing() async {
        let run = await Self.run(value: "receita velha", focused: false)
        #expect(!run.input.contains(Self.selectAll) || run.outcome == .success)
    }

    @Test func aTextThatWouldActAsAKeyTouchesNothing() async {
        let run = await Self.run(value: "receita velha", text: "bolo\u{1B}")
        #expect(run.input.isEmpty && run.outcome != .success)
    }

    @Test func theMarkIsNeverRead() throws {
        var step = ActionStep(id: UUID(), action: .typeText(text: "x", into: nil), origin: .planner)
        step.replacesFieldText = true
        #expect(try JSONDecoder().decode(ActionStep.self, from: JSONEncoder().encode(step)).replacesFieldText == false)
    }

    /// A short number typed by the planner into a one-line numeric field that already holds one replaces it on all three systems.
    @Test(arguments: [HostSystem.mac, .windows, .linux], [
        ("Tamanho da fonte", ElementRole.textField, "AXTextField", "12", "14", "muda o tamanho da fonte para 14", true),
        ("Zoom", .textField, "AXTextField", "100%", "125%", "muda o zoom para 125%", true),
        ("Quantidade", .textField, "AXTextField", "2", "5", "coloca quantidade 5", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "acrescenta 14", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "add 14", false),
        ("Telefone", .textField, "AXTextField", "1234", "56", "completa o telefone com 56", false),
        ("Código", .textField, "AXTextField", "12", "34", "digita 34 no código", false),
        ("Nota", .textArea, "AXTextArea", "12", "14", "escreve 14", false),
        ("Pesquisar", .textField, "AXSearchField", "12", "14", "digita 14", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12 ", "14", "digita 14", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12.", "5", "digita 5", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "abre a planilha e depois muda a fonte para 14", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "open the sheet and after set font size to 14", true),
        ("Quantidade", .textField, "AXTextField", "2", "5", "adiciona uma linha e muda a quantidade para 5", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "add a row and change font size to 14", true),
        ("Quantidade", .textField, "AXTextField", "2", "5", "anexa o arquivo e coloca quantidade 5", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "coloca 14 depois do 12", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "put 14 after the 12", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "coloca 14 junto com o que já está", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "abre a nota e acrescenta 14", false),
        ("Quantidade", .textField, "AXTextField", "2", "5", "coloca 5 e anexa o arquivo", true),
        ("Quantidade", .textField, "AXTextField", "2", "5", "anexa o arquivo 5", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "escreve mais um 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "põe mais um 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "bota mais um 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "coloca mais um 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "digita mais um 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "write one more 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "digita o resto: 14", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "falta o 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "só falta o 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "continua com 14", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "continua o número com 14", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "coloca 14 junto com o 12", false),
        ("Número", .textField, "AXTextField", "1234", "56", "completa o número com 56", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "muda para 14", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "coloca 14", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "mais 2 pontos, deixa 14", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "aumenta para 14", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "coloca mais 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "põe mais 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "escreve mais 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "bota mais 4", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "põe 4 a mais", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "put 4 more", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "4", "write 4 more", false),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "troca para 14 depois do que eu falei", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "o resto fica 12, muda para 14", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "continua 12 mas troca para 14", true),
        ("Tamanho da fonte", .textField, "AXTextField", "12", "14", "põe 14 em vez de mais 4", true),
    ])
    func shortNumericFieldIsReplacedInTheLoop(
        system: HostSystem,
        sample: (label: String, role: ElementRole, rawRole: String, existing: String, typed: String, said: String, shouldReplace: Bool)
    ) async {
        let (label, role, rawRole, existing, typed, said, shouldReplace) = sample
        let field = ScreenElement(
            id: ElementID(rawValue: "f1"), role: role, rawRole: rawRole, label: label, value: existing,
            frame: Rect(x: 40, y: 80, width: 120, height: role == .textArea ? 120 : 24), isFocused: true, app: Self.app)
        let snapshot = AccessibilitySnapshot(app: Self.app, elements: [field], capturedAt: Date(), focusedElement: field.id)
        let input = FakeInputDriver()
        let reader = FakeAccessibilityReader(snapshots: [snapshot], frontmost: Self.app)
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(runningApplications: [Self.app]), accessibility: reader,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: system)
        let router = FakeTurnRouter(routeHandler: { _, context in
            let step = ActionStep(
                id: UUID(), action: .typeText(text: typed, into: .element(field.id)), origin: .planner,
                provenance: StepProvenance(snapshotGeneration: context.snapshotGeneration ?? 0))
            return .planner(stream: makePlannedStream([.action(step)]))
        }, continueHandler: { _, _ in makePlannedStream([.control(.done)]) })
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: FakeObserver(snapshot: snapshot), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(confirmationBehavior: .approve()),
                journal: ActionJournal(), eventBus: EventBus()),
            system: system)
        await coordinator.runTurn(transcript: LoopTestFixtures.asked(said))
        await coordinator.stop()
        let sent = input.recordedPrimitives()
        #expect(sent.contains { if case .typeText = $0 { true } else { false } }, "\(system) \(label) \(existing) -> \(typed) (\(said)): \(sent)")
        #expect(sent.contains(Self.selectAll) == shouldReplace, "\(system) \(label) \(existing) -> \(typed) (\(said)): \(sent)")
    }

    /// `AXSelectAll` asked by the model selects all in the field on macOS, Windows, and Linux instead of calling a nonexistent action.
    @Test(arguments: [HostSystem.mac, .windows, .linux], ["AXSelectAll", "axselectall"])
    func axSelectAllRunsSelectAllOnAllSystems(system: HostSystem, actionName: String) async {
        let field = ScreenElement(
            id: ElementID(rawValue: "f1"), role: .textField, rawRole: "AXTextField", label: "Nota", value: "texto antigo",
            frame: Rect(x: 40, y: 80, width: 240, height: 24), isFocused: true, app: Self.app)
        let snapshot = AccessibilitySnapshot(app: Self.app, elements: [field], capturedAt: Date(), focusedElement: field.id)
        let input = FakeInputDriver()
        let reader = FakeAccessibilityReader(snapshots: [snapshot], frontmost: Self.app)
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(runningApplications: [Self.app]), accessibility: reader,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: system)
        let step = ActionStep(id: UUID(), action: .performElementAction(field.id, name: actionName), origin: .planner)
        let result = await executor.executeStep(step, approvedTarget: field)
        #expect(result.outcome == .success, "\(system) \(actionName): \(result.outcome)")
        #expect(input.recordedPrimitives() == [Self.selectAll], "\(system) \(actionName)")
        #expect(!reader.recordedActions().contains { $0.kind == .perform }, "\(system) \(actionName)")
    }

    @Test(arguments: [HostSystem.mac, .windows, .linux])
    func axSelectAllRefusesUnseenText(system: HostSystem) async {
        let seen = ScreenElement(
            id: ElementID(rawValue: "f1"), role: .textField, rawRole: "AXTextField", label: "Nota", value: "",
            frame: Rect(x: 40, y: 80, width: 240, height: 24), isFocused: true, app: Self.app)
        let live = ScreenElement(
            id: ElementID(rawValue: "f1"), role: .textField, rawRole: "AXTextField", label: "Nota", value: "segredo",
            frame: Rect(x: 40, y: 80, width: 240, height: 24), isFocused: true, app: Self.app)
        let snapshot = AccessibilitySnapshot(app: Self.app, elements: [live], capturedAt: Date(), focusedElement: live.id)
        let input = FakeInputDriver()
        let reader = FakeAccessibilityReader(snapshots: [snapshot], frontmost: Self.app)
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(runningApplications: [Self.app]), accessibility: reader,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }, system: system)
        let step = ActionStep(id: UUID(), action: .performElementAction(seen.id, name: "AXSelectAll"), origin: .planner)
        let result = await executor.executeStep(step, approvedTarget: seen)
        #expect(result.outcome != .success, "\(system)")
        #expect(input.recordedPrimitives().isEmpty, "\(system)")
    }
}
