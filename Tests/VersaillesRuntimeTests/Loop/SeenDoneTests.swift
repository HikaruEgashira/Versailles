import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Abre o app Editor de Texto e escreve bom dia": once the text is seen in its place, no model is asked whether it is.
@Suite("A request seen done asks for no last round", .timeLimit(.minutes(5)))
struct SeenDoneTests {
    // MARK: It ends there

    @Test("Written and read back", arguments: [
        ("abre o app Editor de Texto e escreve bom dia", "type \"bom dia\" @e2"),
        ("Abre o app Editor de Texto e escreve bom dia.", "click @e2\ntype \"Bom dia\" @e2"),
        ("open the app TextEdit and write good morning", "type \"Good morning\" @e2"),
    ])
    func written(_ request: String, _ answer: String) async {
        let run = await MacInFront(answers: [answer, "done"]).run(request)
        #expect(run.typed.count == 1)
        #expect(run.calls == 1)
        #expect(run.errors.isEmpty)
        #expect(run.log.contains { $0.contains("every part of the request was seen done") })
    }

    @Test("Three parts, the second one opened by the model")
    func writtenInTheSecond() async {
        let run = await MacInFront(answers: ["open \"Editor de Texto\"", "type \"reunião às dez\" @e2", "done"]).run("abre as Notas, abre o Editor de Texto e escreve reunião às dez")
        #expect(run.verbs == ["open", "open", "type"])
        #expect(run.calls == 2)
    }

    // "O app": "abre a Calculadora e faz…" is typed with no model (`CalculatorRequest`).
    @Test("The result came up on the display", arguments: [
        ("abre o app Calculadora e faz 12 vezes 8", "type \"12*8=\"", "\u{200E}96"),
        ("abre o app Calculadora e faz 12 vezes 8", "type \"12*8\"\npress return", "A exibição é 96"),
        ("open the app Calculator and do 1550 times 2", "type \"1550*2\"\nclick @e5", "3,100"),
        ("abre o app Calculadora e faz 29 dividido por 4", "type \"29/4=\"", "7,25"),
        ("abre o app Calculadora e faz 5 menos 8", "type \"5-8=\"", "−3"), ("faz 12 vezes 8", "type \"12*8=\"", "96"),
    ])
    func summed(_ request: String, _ answer: String, _ display: String) async {
        let run = await MacInFront(answers: [answer, "done"], show: { MacInFront.calculator($0, $1, result: display) }).run(request)
        #expect(run.calls == 1)
        #expect(run.errors.isEmpty)
    }

    @Test("Key by key, with the signs as the model writes them", arguments: [
        ("abre o app Calculadora e faz 12 vezes 8", "press 1\npress 2\npress *\npress 8\npress equal", "96"),
        ("open the app Calculator and do 12 times 8", "press 1\npress 2\npress times\npress 8\npress =", "96"),
        ("abre o app Calculadora e faz 12 vezes 8", "type \"12*8\"\npress enter", "96"),
        ("abre o app Calculadora e faz 3 vezes 3 vezes 3", "press 3\npress ×\npress 3\npress ×\npress 3\npress =", "27"),
    ])
    func summedKeyByKey(_ request: String, _ answer: String, _ display: String) async {
        await summed(request, answer, display)
    }

    @Test("What was named was pressed, or the page scrolled to its end", arguments: [
        ("abre o example.com e clica em Continuar", "click @e3"), ("open example.com and click Continuar", "click @e3"),
        ("abre o example.com e rola até o fim", "scroll @e1 bottom"),
    ])
    func pressed(_ request: String, _ answer: String) async {
        let run = await MacInFront(answers: [answer, "click @e3\ndone"], show: { _, done in MacInFront.site(done) }).run(request)
        #expect(run.verbs.count == 2)
        #expect(run.calls == 1)
    }

    @Test("One part, pressed by its place on the picture: it is not pressed again", arguments: ["clica em Continuar", "click the Continuar button"])
    func pressedByItsPlace(_ request: String) async {
        let site: @Sendable (Int?) -> AccessibilitySnapshot = { index in MacInFront.site(index == nil ? [] : [.click(target: .focused, button: .left, count: 1)]) }
        let model = TimedPlannerModel(rounds: [["click 150,215"], ["click @e3"], ["done"]], screen: site)
        #expect(await model.run(request).executedVerbs == ["click"])
        #expect(model.account.calls == 1)
        let beside = TimedPlannerModel(rounds: [["click 700,600"], ["click @e3"], ["done"]], screen: { index in index == 1 ? site(0) : site(nil) })
        #expect(await beside.run(request).executedVerbs == ["click", "click"], "that place has no such name")
    }

    @Test("The words go to the named application with no model")
    func writtenWithNoModel() async {
        let run = await MacInFront(answers: []).run("abre o Editor de Texto e escreve bom dia")
        #expect(run.typed == ["bom dia"])
        #expect(run.calls == 0)
        #expect(run.errors.isEmpty)
    }

    // MARK: The model is still asked

    @Test("The text was not read back where it went")
    func notReadBack() async {
        #expect(await MacInFront(answers: ["type \"bom dia\" @e2", "done"], readsBack: false).run("abre o app Editor de Texto e escreve bom dia").calls == 2)
    }

    @Test("Other words, only some of them, or more to do after them", arguments: [
        ("abre o app Editor de Texto e escreve bom dia pessoal", "bom dia"), ("abre o app Editor de Texto e escreve bom dia pra Ana", "bom dia"),
        ("abre o app Editor de Texto, escreve bom dia e salva", "bom dia"), ("abre o app Editor de Texto, escreve bom dia e copia tudo", "bom dia"),
        ("abre o app Editor de Texto e escreve bom dia, depois fecha", "bom dia"), ("open Notes, write good morning and send it to Ana", "good morning"),
        ("abre o app Editor de Texto e escreve bom dia em inglês", "good morning"), ("open Notes and write good morning twice", "good morning"),
        ("abre o Editor de Texto e escreve um número negativo -5", "5"), ("open Notes and write good morning twice", "good morning"), ("abre as Notas e escreve 3,5", "35"),
        ("abre o Editor de Texto, maximiza a janela e escreve bom dia", "bom dia"),
        ("abre o Editor de Texto e escreve bom dia e manda pra Ana", "bom dia"), ("abre o Editor de Texto, escreve bom dia e traduz tudo", "bom dia"),
        ("abre o Editor de Texto e escreve bom dia e depois faz um resumo", "bom dia"), ("open Notes and write three reasons to travel", "good morning"),
        ("abre o Editor de Texto e escreve bom dia e traduz em inglês", "good morning"), ("open Notes and write good morning twice", "good morning"),
        ("abre o Editor de Texto e faz um resumo e escreve bom dia", "bom dia"),
    ])
    func notTheWords(_ request: String, _ typed: String) async {
        let run = await MacInFront(answers: ["type \"\(typed)\" @e2", "done"]).run(request)
        #expect(run.typed == [typed])
        #expect(run.calls == 2)
    }

    @Test("A sheet to save is open over the text, the page still loads, the screen was not read to its end, or another application came to the front",
          arguments: ["sheet", "loading", "cut", "front", "search"])
    func somethingElseOnTheScreen(_ what: String) async {
        let run = await MacInFront(answers: ["type \"bom dia\" @e2", "done"], show: { app, done in
            var screen = MacInFront.editor(app, done)
            guard done.contains(where: { if case .typeText = $0 { true } else { false } }) else { return screen }
            switch what {
            case "sheet":
                screen.elements += [MacInFront.element("e8", .other, "AXSheet", nil, app: app), MacInFront.element("e9", .button, "AXButton", "Salvar", app: app)]
            case "cut": screen.truncated = true
            case "loading": screen.elements.append(MacInFront.element("e8", .staticText, "AXStaticText", "Carregando…", app: app))
            case "front": screen.app = MacInFront.mail
            default:
                screen.elements[1].role = .textField
                (screen.elements[1].rawRole, screen.elements[1].subrole, screen.elements[1].label) = ("AXTextField", "AXSearchField", "Buscar")
            }
            return screen
        }).run("abre o app Editor de Texto e escreve bom dia")
        #expect(run.typed == ["bom dia"])
        #expect(run.calls == 2)
    }

    @Test("Written in the title, with the text of the note still empty", arguments: ["type \"bom dia\" @e3", "click @e3\ntype \"bom dia\""])
    func notWhereTheTextGoes(_ answer: String) async {
        let run = await MacInFront(answers: [answer, "done"], show: { app, done in
            var screen = MacInFront.editor(app, done)
            var title = MacInFront.element("e3", .textField, "AXTextField", "Título", app: app)
            (title.value, title.isFocused, screen.elements[1].value) = (screen.elements[1].value, true, "")
            screen.elements[1].isFocused = false
            screen.elements.append(title)
            screen.focusedElement = title.id
            return screen
        }).run("abre as Notas e escreve bom dia e faz um resumo")
        #expect(run.typed == ["bom dia"])
        #expect(run.calls == 2)
    }

    @Test("A form with other fields, and a page that has one more: which of them was meant is not said", arguments: [
        ("abre as Notas e escreve Ana Souza e faz um resumo", ["Nome", "E-mail"], false), ("abre o example.com e escreve Ana Souza", ["Nome"], true),
    ])
    func oneOfSeveralFields(_ request: String, _ others: [String], _ isPage: Bool) async {
        let run = await MacInFront(answers: ["type \"Ana Souza\" @e2", "done"], show: { app, done in
            var screen = MacInFront.editor(app, done)
            if isPage, app == MacInFront.browser { screen.pageFingerprint = MacInFront.site(done).pageFingerprint }
            screen.elements += others.enumerated().map { MacInFront.element("e\($0.offset + 3)", .textField, "AXTextField", $0.element, app: app) }
            return screen
        }).run(request)
        #expect(run.typed == ["Ana Souza"])
        #expect(run.calls == 2)
    }

    @Test("A step after the text did not work")
    func failedAfterIt() async {
        let run = await MacInFront(answers: ["type \"bom dia\" @e2\nclick @e1", "done"], fails: { AfterStep.isClick($0) }).run("abre o app Editor de Texto e escreve bom dia e faz um resumo")
        #expect(run.typed == ["bom dia"])
        #expect(run.calls == 2)
    }

    @Test("The address did not open: another application, or the page from before, is still there", arguments: [
        ("abre o example.com e escreve bom dia", "type \"bom dia\" @e2", true), ("open example.com and click Continuar", "click @e3", false),
    ])
    func addressNotOpen(_ request: String, _ answer: String, _ isMail: Bool) async {
        let run = await MacInFront(answers: [answer, "done"], show: { _, done in
            isMail ? MacInFront.editor(MacInFront.mail, done) : MacInFront.site(done, at: "https://example.org/")
        }).run(request)
        #expect(run.calls == 2)
    }

    @Test("The result of another sum was on the calculator that only came to the front", arguments: ["faz 12 vezes 8", "do 12 times 8"])
    func resultFromBefore(_ request: String) async {
        let run = await MacInFront(answers: ["open \"Calculadora\"", "type \"12*8=\"\ndone"], show: { app, done in
            app == MacInFront.mail ? MacInFront.editor(app, done) : MacInFront.calculator(app, done, result: "96", before: "96")
        }).run(request)
        #expect(run.verbs == ["open", "type"])
    }

    @Test("Saved, with the sheet that asks where still open")
    func saveStillAsked() async {
        let run = await MacInFront(answers: ["type \"bom dia\" @e2\npress cmd+s", "click @e9\ndone"], show: { app, done in
            var screen = MacInFront.editor(app, done)
            if case .press? = done.last {
                screen.elements += [MacInFront.element("e8", .other, "AXSheet", nil, app: app), MacInFront.element("e9", .button, "AXButton", "Salvar", app: app, in: "e8")]
            }
            return screen
        }).run("abre o Editor de Texto, escreve bom dia e salva")
        #expect(run.verbs == ["open", "type", "press", "click"])
        #expect(run.calls == 2)
    }

    @Test("A copy that copied nothing", arguments: ["abre o Editor de Texto, seleciona tudo e copia", "open Notes, select all and copy it"])
    func copiedNothing(_ request: String) async {
        let run = await MacInFront(answers: ["press cmd+a\npress cmd+c", "press cmd+c\ndone", "done"], copies: 0).run(request)
        #expect(run.calls >= 2)
        #expect(run.errors.count == 1, "and the person is told")
    }

    @Test("No result yet, another one, one that was there before, or one the display cuts", arguments: [
        ("abre o app Calculadora e faz 12 vezes 8", "type \"12*8\"", "96", "0"), ("abre o app Calculadora e faz 12 vezes 8", "type \"12*9=\"", "108", "0"),
        ("abre o app Calculadora e faz 12 vezes 8", "type \"12*8=\"", "96", "96"), ("abre o app Calculadora e faz 10 dividido por 3", "type \"10/3=\"", "3,3333333", "0"),
        ("abre o app Calculadora e faz 12 vezes 8 e copia o resultado", "type \"12*8=\"", "96", "0"), ("open the app Calculator and do 12 times 8 and then add 3", "type \"12*8=\"", "96", "0"),
        ("abre o app Calculadora, me diz quanto é 12 vezes 8", "type \"12*8=\"", "96", "0"),
        ("open the app Calculator, tell me what is 12 times 8", "type \"12*8=\"", "96", "0"),
        ("abre o app Calculadora e faz 12 vezes 8, quanto dá?", "type \"12*8=\"", "96", "0"), ("abre o app Calculadora e faz 12 vezes 8 dá quanto", "type \"12*8=\"", "96", "0"),
        ("open the app Calculator and do 12 times 8, how much is that?", "type \"12*8=\"", "96", "0"),
    ])
    func notTheResult(_ request: String, _ answer: String, _ result: String, _ before: String) async {
        let run = await MacInFront(answers: [answer, "done"], show: { MacInFront.calculator($0, $1, result: result, before: before) }).run(request)
        #expect(run.calls == 2)
    }

    @Test("The page still loads, a question opened over it, nothing changed, or there is more to do", arguments: [
        ("abre o example.com e clica em Continuar", "loading"), ("abre o example.com e clica em Continuar", "dialog"), ("abre o example.com e entra no primeiro", "page"), ("abre o example.com e clica em Continuar", "same"),
        ("abre o example.com, clica em Continuar e preenche o nome", "page"), ("open example.com, click Continuar and accept it", "page"), ("abre o example.com e clica em Aceitar", "page"),
    ])
    func notThePress(_ request: String, _ after: String) async {
        let run = await MacInFront(answers: ["click @e3", "done"], show: { _, done in MacInFront.site(done, after: after) }).run(request)
        #expect(run.calls == 2)
    }

    @Test("A title to write as well has its own way, and what is not whole is not read", arguments: [
        "abre as Notas, cria uma nota chamada compras e escreve leite", "abre o Editor de Texto", "clica em Continuar", "para", "",
    ])
    func notRead(_ request: String) {
        #expect(MacInFront.engine(ScriptedAnswers([])).seenDone(LoopTestFixtures.asked(request)) == nil)
    }
}

/// A Mac with a few applications, the real router and the real loop. Only the model's answers and the screens are written here.
struct MacInFront {
    static let mail = LoopTestFixtures.sampleApp
    static let apps = [
        AppRef(bundleID: "com.apple.TextEdit", name: "Editor de Texto", pid: 71), AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 72),
        AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 73), AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 75),
    ]
    static let browser = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 74)

    struct Run {
        var verbs: [String], typed: [String], calls: Int, errors: [String], log: [String]
        /// What the pill showed as done or as the answer.
        var said: [String] = []
    }

    var answers: [String]
    /// The screen, by the application in front and what was done so far.
    var show: @Sendable (AppRef, [Action]) -> AccessibilitySnapshot = MacInFront.editor
    /// Whether the text typed is read back where it went.
    var readsBack = true
    /// How many times something was copied, which no step changes; nil when nobody can tell.
    var copies: Int?
    var fails: @Sendable (Action) -> Bool = { _ in false }
    var gate: any StepGate = FakeStepGate()
    /// Steps told by name on a screen the model has not seen (`StepByName`).
    var namesAhead = false
    /// What the person says next, to the question the first answer asks.
    var reply: String?
    /// The application in front when the request comes.
    var front = MacInFront.mail
    /// Cut from the same speech and run before the request.
    var spoken: [Transcript] = []
    /// As the app of each system, which knows the applications a request cites: windows are placed by that.
    var citesApps = false

    /// While each step runs, before anything of it is seen.
    var during: @Sendable (Action, SessionCoordinator) async -> Void = { _, _ in }
    /// The simulated clock of the turn, and what each reading of the screen after a step takes of it.
    var time = ManualTimeSource()
    var reading: @Sendable (Action) -> Duration = { _ in .zero }
    /// The application the system says is in front, whatever was read before.
    var systemFront: AppRef?
    /// The steps that find their element gone, with nothing done.
    var isGone: @Sendable (Action) -> Bool = { _ in false }
    /// Instead of `answers`.
    var writer: (any GeneratorProvider)?
    /// What the model was asked, in order.
    let asked = Box<[GenerationRequest]>([])

    /// The applications on this Mac, for whoever reads a name and for the gate.
    static var catalog: InstalledAppsCatalog {
        let names = ["TextEdit": "TextEdit", "calculator": "Calculator", "Notes": "Notes"]
        return InstalledAppsCatalog(initialApps: apps.map { app in
            InstalledApp(displayName: app.name, bundleID: app.bundleID ?? "", path: "/System/Applications/\(app.name).app",
                         alternateNames: names.filter { app.bundleID?.hasSuffix($0.key) == true }.map(\.value))
        })
    }

    static func engine(_ writer: any GeneratorProvider, namesAhead: Bool = false) -> TurnRouterEngine {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog, system: .mac), generator: writer,
                                      planParser: StreamingPlanParser(configuration: StreamingPlanParserConfiguration(namesAhead: namesAhead)), plannerSpeculationEnabled: false)
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60), firstTextBeforeNewTry: .seconds(60))
        return engine
    }

    // MARK: Screens

    static func element(_ id: String, _ role: ElementRole, _ raw: String, _ text: String?, at frame: Rect = Rect(x: 100, y: 200, width: 100, height: 30),
                        app: AppRef, in parent: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: role == .staticText ? nil : text, value: role == .staticText ? text : nil,
                      frame: frame, isEnabled: true, actions: role == .button ? ["AXPress"] : [], parent: parent.map(ElementID.init(rawValue:)), app: app)
    }

    private static func screen(_ app: AppRef, _ title: String, _ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: title, elements: elements, capturedAt: Date(), focusedElement: elements.first { $0.isFocused }?.id)
    }

    private static func page(_ address: String, _ title: String, _ elements: [ScreenElement]) -> AccessibilitySnapshot {
        var page = screen(browser, title, elements)
        page.pageFingerprint = URL(string: address).map(PageAddress.fingerprint)
        return page
    }

    /// One text, as long as what was typed.
    @Sendable static func editor(_ app: AppRef, _ done: [Action]) -> AccessibilitySnapshot {
        var text = element("e2", .textArea, "AXTextArea", nil, at: Rect(x: 0, y: 40, width: 900, height: 660), app: app)
        text.value = done.compactMap { if case let .typeText(text, _) = $0 { text } else { nil } }.joined()
        text.isFocused = true
        return screen(app, app.name, [element("e1", .group, "AXGroup", nil, app: app), text])
    }

    /// The display shows `result` once the sum is closed, by "=", Return or the key that says so.
    static func calculator(_ app: AppRef, _ done: [Action], result: String, before: String = "0") -> AccessibilitySnapshot {
        let isClosed = done.contains { action in
            switch action {
            case let .typeText(text, _): text.hasSuffix("=")
            case let .press(combo): ["return", "enter", "equal"].contains(combo.key) && combo.modifiers.isEmpty
            case .click: true
            default: false
            }
        }
        let keys = ["9", "6", "="].enumerated().map { element("e\($0.offset + 3)", .button, "AXButton", $0.element, at: Rect(x: Double($0.offset) * 50, y: 300, width: 40, height: 40), app: app) }
        var display = element("e2", .staticText, "AXStaticText", isClosed ? result : before, app: app)
        display.isFocused = true
        return screen(app, app.name, [display] + keys)
    }

    /// A page with a button, and what `after` says once it is pressed.
    @Sendable static func site(_ done: [Action], after: String = "page", at address: String = "https://example.com/") -> AccessibilitySnapshot {
        let isPressed = done.contains { if case .scroll = $0 { true } else { AfterStep.isClick($0) } }
        var elements = [
            element("e1", .group, "AXWebArea", nil, at: Rect(x: 0, y: 80, width: 1200, height: 800), app: browser), element("e2", .staticText, "AXStaticText", "Bem-vindo", app: browser),
            element("e3", .button, "AXButton", "Continuar", app: browser),
        ]
        guard isPressed, after != "same" else { return page(address, "Passo 1", elements) }
        switch after {
        case "loading": elements.append(element("e4", .staticText, "AXStaticText", "Carregando…", app: browser))
        case "dialog": elements += [element("e4", .other, "AXSheet", nil, app: browser), element("e5", .button, "AXButton", "Permitir", app: browser, in: "e4")]
        default: elements.append(element("e4", .staticText, "AXStaticText", "Seus dados", app: browser))
        }
        return page(address + "dados", after == "dialog" ? "Passo 1" : "Passo 2", elements)
    }

    // MARK: The turn

    func run(_ request: String) async -> Run {
        let front = Box(front), done = Box([Action]()), show = show, readsBack = readsBack, copies = copies, fails = fails, during = during
        let session = Box<SessionCoordinator?>(nil)
        let look: @Sendable (Int) -> ObservationUpdate = { index in
            let screen = show(front.value, done.value)
            return ObservationUpdate(snapshot: screen, elementsInvalidated: true, generation: UInt64(index + 2),
                                     metadata: ObservationMetadata(focusedApp: screen.app))
        }
        let time = time, reading = reading, isGone = isGone
        let observer = FakeObserver(snapshot: look(0).snapshot, reobserveHandler: { action, index in
            time.jump(by: reading(action))
            return look(index)
        })
        if let systemFront {
            await observer.answerFront(ObservationUpdate(snapshot: AccessibilitySnapshot(app: systemFront, elements: [], capturedAt: Date())))
        }
        let executor = FakeStepExecutor(customHandler: { step in
            if let session = session.value { await during(step.action, session) }
            if fails(step.action) { return ActionExecutionResult(step: step, outcome: .failed(reason: "gone"), duration: .zero) }
            if isGone(step.action) {
                var result = ActionExecutionResult(step: step, outcome: .failed(reason: "gone"), duration: .zero)
                result.targetChanged = true
                return result
            }
            var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            switch step.action {
            case let .openApplication(name):
                result.openedApplication = Self.apps.first { $0.name == name || $0.bundleID?.hasSuffix(name.lowercased()) == true }
                front.value = result.openedApplication ?? front.value
            case .openURL: front.value = Self.browser
            default: break
            }
            done.value.append(step.action)
            if case .typeText = step.action, readsBack, var field = look(0).snapshot.elements.first(where: \.isFocused) {
                // Held by the reader on its own: the id is not the one of the screen.
                field.id = ElementID(rawValue: "pin-1")
                result.writtenField = field
            }
            return result
        })
        let scripted = ScriptedAnswers(answers, asked: asked), overlay = LoopFakeOverlay(), log = RetestLogLines()
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let changes: (@Sendable () -> Int)? = copies.map { count in { @Sendable in count } }
        var engine = Self.engine(writer ?? scripted, namesAhead: namesAhead)
        if citesApps { engine.citedApplications = CitedApplicationFinder(applications: Self.catalog, openBundleIDs: { Set(Self.apps.compactMap(\.bundleID)) }) }
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                // As the app of each system hands it to the loop, and not the engine by itself.
                router: InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }), gate: gate, executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus(), userActivity: activity, diagnostics: log.append, clipboardChanges: changes),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20), reopenListeningOnAsk: false),
            applicationResolver: Self.catalog, system: .mac, timeSource: time.source)
        session.value = coordinator
        defer { session.value = nil }
        // A copy that did not come is waited for: what sleeps is woken, and never the turn's own limit.
        let clock = Task { while !Task.isCancelled { if !time.advanceToNextWake(within: .seconds(1)) { await Task.yield() } } }
        var transcript = LoopTestFixtures.asked(request)
        if ["open ", "click ", "do ", "and", "make ", "pay "].contains(where: request.hasPrefix) { transcript.locale = "en-US" }
        for clause in spoken { await coordinator.runTurn(transcript: clause) }
        // It began to be said with the first words.
        if let first = spoken.first { transcript.startedAt = first.startedAt.addingTimeInterval(-1) }
        await coordinator.runTurn(transcript: transcript)
        if let reply { await coordinator.runTurn(transcript: LoopTestFixtures.asked(reply)) }
        await coordinator.stop()
        clock.cancel()
        let steps = await executor.executedSteps.map(\.action)
        return Run(
            verbs: steps.map { LoopDiagnostics.verb(of: $0) }, typed: steps.compactMap { if case let .typeText(text, _) = $0 { text } else { nil } },
            calls: scripted.calls, errors: await overlay.states.filter { $0.0 == .error }.compactMap(\.1), log: log.lines,
            said: await overlay.states.filter { $0.0 != .error }.compactMap(\.1))
    }
}

/// One answer per call, the last one again after them.
final class ScriptedAnswers: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "writer")
    let kind = ProviderKind.generator
    let displayName = "Scripted"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
    let canTurnThinkingOff = true
    private let answers: [String]
    private let count = Box(0)

    private let asked: Box<[GenerationRequest]>
    init(_ answers: [String], asked: Box<[GenerationRequest]> = Box([])) { (self.answers, self.asked) = (answers, asked) }
    var calls: Int { count.value }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let index = count.value
        count.value += 1
        asked.value.append(request)
        let answer = answers.isEmpty ? "done" : answers[min(index, answers.count - 1)]
        return AsyncThrowingStream { continuation in
            continuation.yield(.textDelta(answer + "\n"))
            continuation.yield(.finished(GenerationUsage(model: "scripted", total: .zero)))
            continuation.finish()
        }
    }
}
