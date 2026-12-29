import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A new round never does again, right away, what the round before it did once.
@Suite("Repeated step guard")
struct RepeatedStepGuardTests {
    private func press(_ key: String, _ modifiers: Set<Modifier> = [.command]) -> Action { .press(try! KeyCombo(key: key, modifiers: modifiers)) }
    private func click(_ id: String) -> Action { .click(target: .element(ElementID(rawValue: id)), button: .left, count: 1) }
    private func button(_ name: String, _ role: ElementRole = .button) -> StepScene { StepScene(targetRole: role, targetName: name) }

    private func refuses(
        _ action: Action, _ scene: StepScene = StepScene(), after last: Action, _ lastScene: StepScene = StepScene(),
        changed: Bool = true, lastRound: Int = 0, typing: Bool = false, request: String = "faz isso"
    ) -> Bool {
        RepeatedStepGuard.refuses(
            action, scene: scene, focusTakesText: typing,
            after: .init(action: last, scene: lastScene, changedScreen: changed, round: lastRound), round: 1, request: request)
    }

    @Test func makingOpeningAndClosingOnce() {
        #expect(refuses(press("n"), after: press("n")))
        #expect(refuses(press("w"), after: press("w")))
        #expect(refuses(.openApplication(name: "Mapas"), after: .openApplication(name: "Mapas")))
        #expect(refuses(click("e9"), button("Nova Pasta"), after: click("e4"), button("Nova Pasta")))
        #expect(refuses(click("e9"), button("Junho", .tab), after: click("e4"), button("Junho", .tab)))
        #expect(!refuses(press("n"), after: press("n"), changed: false), "a lost shortcut may be tried again")
        #expect(!refuses(press("n"), after: press("t")))
        #expect(!refuses(press("n"), after: press("n"), lastRound: 1), "one answer repeats on purpose")
    }

    @Test(arguments: ["Enviar", "Send", "Publicar", "Comprar", "Buy now", "Apagar", "Delete"])
    func sendingPayingAndDeletingOnceWhateverTheScreenShows(_ name: String) {
        #expect(refuses(click("e9"), button(name), after: click("e4"), button(name), changed: false))
    }

    @Test("The English \"as\" is no plural", arguments: [("mark the first one as done", 1), ("save it as a draft", 1), ("apaga as notas", nil), ("apaga as 2 notas", 2)])
    func theEnglishAs(request: String, times: Int?) { #expect(RepeatedStepGuard.timesAsked(request) == times) }

    @Test func theDeleteKeyOutsideAText() {
        #expect(refuses(press("delete", []), after: press("delete", [])))
        #expect(!refuses(press("delete", []), after: press("delete", []), typing: true))
    }

    /// The next one of the list is under the focus by then.
    @Test("What deletes an item on Windows goes once too", arguments: ["forward-delete", "cmd+d", "ctrl+d", "cmd+delete", "cmd+option+delete"])
    func theKeysOfWindowsThatDelete(line: String) throws {
        let action = try #require(Action(line: "press \(line)"))
        func refuses(typing: Bool = false, on system: HostSystem) -> Bool {
            RepeatedStepGuard.refuses(
                action, scene: StepScene(), focusTakesText: typing, after: .init(action: action, scene: StepScene(), changedScreen: true, round: 0), round: 1,
                request: "apaga esse arquivo", on: system)
        }
        #expect(refuses(on: .windows))
        #expect(!refuses(typing: true, on: .windows))
        #expect(refuses(on: .mac) == line.hasSuffix("+delete"))
    }

    private func box(_ name: String, y: Double, _ role: ElementRole = .checkbox) -> StepScene {
        var scene = button(name, role)
        scene.targetFrame = Rect(x: 40, y: y, width: 16, height: 16)
        return scene
    }

    @Test("A box just pressed is told by its place: its name says its state", arguments: [ElementRole.checkbox, .radio])
    func aBoxOnce(_ role: ElementRole) {
        let marked = box("Marcar como concluído", y: 100, role), now = box("Marcar como pendente", y: 100, role)
        #expect(refuses(click("e9"), now, after: click("e4"), marked, request: "marca o primeiro como feito"))
        #expect(refuses(click("e9"), now, after: click("e4"), marked, request: "mark the first one as done"))
        #expect(!refuses(click("e9"), box("Marcar como concluído", y: 140, role), after: click("e4"), marked), "the box below")
        #expect(!refuses(click("e9"), now, after: click("e4"), marked, changed: false), "a lost click may be tried again")
        #expect(!refuses(click("e9"), now, after: click("e4"), marked, request: "marca os três primeiros"))
        #expect(!refuses(click("e9"), now, after: click("e4"), marked, request: "marca o arroz e o feijão"), "the list may have moved up")
        #expect(!refuses(click("e9"), button("Pagas", role), after: click("e4"), button("Pagas", role)), "no place, no proof")
    }

    private func type(_ text: String, _ id: String? = "e18") -> Action { .typeText(text: text, into: id.map { .element(ElementID(rawValue: $0)) }) }

    @Test func theSameTextInTheSameFieldOnce() {
        let field = box("Texto do post", y: 100, .textArea), request = "põe uma estrela no começo"
        #expect(refuses(type("⭐️ "), field, after: type("⭐️ ", "e20"), field, request: request))
        #expect(refuses(type("⭐️ ", nil), after: type("⭐️ ", nil), request: "put a star at the start"))
        #expect(!refuses(type("🌙 "), field, after: type("⭐️ "), field, request: request))
        #expect(!refuses(type("10"), box("", y: 160, .textField), after: type("10"), box("", y: 100, .textField), request: request), "another field")
        #expect(!refuses(type("⭐️ "), field, after: type("⭐️ "), field, changed: false, request: request))
        #expect(!refuses(type("⭐️ "), field, after: type("⭐️ "), field, request: "põe três estrelas no começo"))
        #expect(!refuses(type("⭐️ "), field, after: type("⭐️ "), field, request: "put two stars at the start"))
    }

    @Test("What was pasted is not pasted again", arguments: ["cola na nota", "copia o título e cola no Notas", "paste it in the note"])
    func pastedOnce(_ request: String) {
        #expect(refuses(press("v"), after: press("v"), request: request))
        #expect(!refuses(press("v"), after: press("v"), changed: false, request: request), "it went nowhere")
        #expect(!refuses(press("v"), after: click("e4"), request: request), "in another place")
        #expect(!refuses(press("v"), after: press("v"), request: "cola duas vezes") && !refuses(press("v"), after: press("v"), request: "paste it again"))
    }

    @Test func aTextOrABoxAgainInTheLoop() async {
        let typed = TimedPlannerModel(rounds: [["type \"⭐️ \" @e2"], ["type \"⭐️ \" @e2"], ["done"]], screen: Self.anotherWindow)
        let run = await typed.run("põe uma estrela no começo")
        #expect(run.typedTexts == ["⭐️ "])
        #expect(run.shownErrors.isEmpty)
        #expect(typed.plannerNotes.compactMap { $0 }.contains { $0.contains("did not run") && !$0.contains("⭐️") })
        let both = await TimedPlannerModel(rounds: [["type \"a\" @e2", "type \"a\" @e2"], ["done"]], screen: Self.anotherWindow).run("escreve duas vezes a")
        #expect(both.typedTexts == ["a", "a"])
    }

    @Test func whatIsRepeatedByNatureGoesOn() {
        #expect(!refuses(click("e9"), button("Próxima"), after: click("e4"), button("Próxima")))
        #expect(!refuses(press("tab", []), after: press("tab", [])))
        #expect(!refuses(press("return", []), after: press("return", [])))
        #expect(!refuses(click("e9"), StepScene(), after: click("e9"), StepScene()), "no name, no proof it is the same")
    }

    @Test(arguments: ["cria duas notas", "do it again", "mais uma", "fecha a primeira aba e a segunda", "delete this one and the next",
                      "responde a Ana e apaga os rascunhos", "apaga minhas notas antigas"])
    func askedForMoreThanOne(_ request: String) {
        #expect(!refuses(press("n"), after: press("n"), request: request))
    }

    @Test(arguments: ["delete the draft", "apaga o rascunho", "open a new tab", "manda a mensagem",
                      "open a tab with the hotel prices", "cria uma nota com as compras",
                      "abre uma aba e depois escreve oi", "cria uma nota e escreve os ingredientes", "abre o Mapas e o Safari",
                      "abre uma aba sobre o hotel mais barato", "cria um lembrete pra segunda", "create a note about my trips",
                      "cria uma nota e abre o Mapas"])
    func askedForOne(_ request: String) {
        #expect(refuses(press("n"), after: press("n"), request: request))
    }

    @Test(arguments: [
        ("abre duas abas", 2), ("cria 3 pastas", 3), ("cria doze notas", 12), ("abre uma aba três vezes", 3), ("apaga os dois rascunhos", 2),
        ("open two tabs", 2), ("delete both drafts", 2), ("apaga ambos", 2), ("mais duas abas", 2),
        ("abre uma aba e depois abre uma aba", 2), ("open a tab, then open a tab", 2), ("abre uma aba, abre uma aba e abre uma aba", 3),
        ("Versailles, abre uma aba e depois abre uma aba", 2), ("manda oi pra Ana e manda oi pro Caio", 2),
        ("apaga essa nota e apaga a próxima", 2),
        ("apaga esse e-mail e o próximo", 2), ("apaga esse e depois o seguinte", 2), ("delete this email and the next one", 2),
        ("apaga a primeira e a segunda", 2), ("apaga a primeira, a segunda e a terceira", 3), ("apaga a primeira a segunda e a terceira", 3),
        ("apaga a mensagem, a próxima e a seguinte", 3), ("apaga isso, e isso também", 2), ("apaga isso e isso também", 2),
        ("apaga esse, esse e esse", 3), ("fecha a aba da Ana e a próxima", 2), ("fecha essa aba e a próxima e abre o Mapas", 2),
        ("cria uma nota", 1), ("abre uma aba com os preços do hotel", 1), ("cria uma nota com as compras e as contas", 1),
        ("cria uma nota com o título novo e esse texto", 1), ("cria uma nota, por favor", 1),
    ])
    func howManyWereAsked(request: String, times: Int) {
        #expect(RepeatedStepGuard.timesAsked(request) == times)
    }

    @Test("Several with no number, or a number the guard cannot be sure of, has no limit", arguments: [
        "apaga os rascunhos", "apaga todos os e-mails", "delete the old drafts", "cria mais uma nota", "abre outra aba", "faz de novo",
        "apaga esse e os próximos", "abre uma aba com 3 textos", "apaga os e-mails das 2 pastas", "cria 3 pastas e 2 notas",
        "apaga duas notas de cada pasta", "abre duas abas e depois abre uma aba", "manda oi pra Ana e pro Caio", "aperta isso muitas vezes",
        "apaga 2 notas e fecha as janelas",
    ])
    func severalHaveNoLimit(_ request: String) {
        #expect(RepeatedStepGuard.timesAsked(request) == nil)
    }

    private func done(_ names: [(String, Bool)]) -> [RepeatedStepGuard.Worked] {
        names.enumerated().map { index, name in
            var scene = button(name.0)
            scene.isInDialog = name.1
            return .init(action: click("e\(index)"), scene: scene, changedScreen: true, round: index)
        }
    }

    private func refusesDelete(inDialog: Bool = false, after steps: [(String, Bool)], _ request: String) -> Bool {
        var scene = button("Apagar")
        scene.isInDialog = inDialog
        let worked = done(steps)
        return RepeatedStepGuard.refuses(click("e99"), scene: scene, focusTakesText: false, after: worked.last,
                                         before: worked.dropLast(), round: 99, request: request)
    }

    @Test func asManyAsAskedAndNoMore() {
        let two = "apaga esse e-mail e o próximo"
        #expect(!refusesDelete(after: [("Apagar", false)], two))
        #expect(refusesDelete(after: [("Apagar", false), ("Apagar", false)], two))
        #expect(refusesDelete(after: [("Apagar", false), ("Item 2", false), ("Apagar", false), ("Item 3", false)], two),
                "choosing a third one in between does not hide the count")
        #expect(!refusesDelete(after: Array(repeating: ("Apagar", false), count: 6), "apaga os rascunhos"))
    }

    @Test("The answer to the dialog is part of the same deletion")
    func dialogsAreNotCounted() {
        #expect(!refusesDelete(inDialog: true, after: [("Apagar", false)], "apaga o rascunho"))
        #expect(refusesDelete(inDialog: true, after: [("Apagar", false), ("Apagar", true)], "apaga o rascunho"))
        #expect(refusesDelete(after: [("Apagar", false), ("Apagar", true)], "apaga o rascunho"))
        let two = "apaga esse e o próximo"
        let first = [("Apagar", false), ("Apagar", true)]
        #expect(!refusesDelete(after: first, two))
        #expect(!refusesDelete(inDialog: true, after: first + [("Apagar", false)], two))
        #expect(refusesDelete(after: first + first, two))
    }

    @Test(arguments: [("abre uma aba e depois abre uma aba", 2), ("open a tab, then open a tab", 2), ("abre três abas", 3), ("abre uma aba", 1)])
    func theLoopStopsAtTheCount(request: String, times: Int) async {
        let step = ["press cmd+t"]
        let model = TimedPlannerModel(rounds: Array(repeating: step, count: times + 1) + [["done"]], screen: Self.anotherWindow)
        let run = await model.run(request)
        #expect(run.executedVerbs.count == times)
        #expect(run.shownErrors.isEmpty)
    }

    @Test func aSingleAnswerWithMoreThanWasAskedIsCutToo() async {
        let model = TimedPlannerModel(rounds: [Array(repeating: "press cmd+t", count: 4), ["done"]], screen: Self.anotherWindow)
        let run = await model.run("abre duas abas")
        #expect(run.executedVerbs.count == 2)
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var history: [JournalEntry] = []
        func set(_ history: [JournalEntry]) { lock.withLock { self.history = history } }
        var last: JournalEntry? { lock.withLock { history.last } }
    }

    /// Every step leaves another window in front.
    private static let anotherWindow: @Sendable (Int?) -> AccessibilitySnapshot = { index in
        var snapshot = LoopTestFixtures.snapshot()
        snapshot.windowTitle = "Aba \(index.map { $0 + 1 } ?? 0)"
        return snapshot
    }

    @Test("What was done is told to the next round by name and effect, for this turn only")
    func scenesReachTheRouter() async throws {
        let seen = Seen()
        let observer = FakeObserver(snapshot: Self.anotherWindow(nil), reobserveHandler: { _, index in
            ObservationUpdate(snapshot: Self.anotherWindow(index), elementsInvalidated: true, generation: UInt64(index + 2))
        })
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(ActionStep(id: UUID(), action: .typeText(text: "oi", into: nil), origin: .planner))])) },
            continueHandler: { _, context in
                seen.set(context.history)
                return makePlannedStream([.control(.done)])
            })
        let harness = LoopTestHarness(observer: observer, router: router, executor: FakeStepExecutor())
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("escreve oi"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        let entry = try #require(seen.last)
        #expect(entry.scene?.windowTitle == "Aba 0")
        #expect(await harness.journal.entries().allSatisfy { $0.scene == nil }, "the journal itself never holds it")
        await harness.coordinator.stop()
    }

    @Test("The second new item is refused, the model is told, and what is left still runs")
    func refusedInTheLoop() async {
        let model = TimedPlannerModel(rounds: [["press cmd+t"], ["press cmd+t", "type \"oi\""], ["type \"oi\"", "done"]], screen: Self.anotherWindow)
        let run = await model.run("abre uma aba nova e escreve oi")
        #expect(run.executedVerbs == ["press", "type"])
        #expect(run.typedTexts == ["oi"])
        #expect(run.shownErrors.isEmpty)
        #expect(model.plannerNotes.compactMap { $0 }.contains { $0.contains("press cmd+t did not run") })
    }

    @Test("A model that insists ends the turn; the step never runs twice")
    func insisting() async {
        let model = TimedPlannerModel(rounds: [["press cmd+t"], ["press cmd+t"], ["press cmd+t"], ["press cmd+t"]], screen: Self.anotherWindow)
        let run = await model.run("abre uma aba nova")
        #expect(run.executedVerbs == ["press"])
        #expect(model.account.calls == 3)
    }

    @Test("The person is told when a second refusal ends the request, and only then")
    func toldAtTheEnd() async {
        let again = { @Sendable in makePlannedStream([.action(ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "t", modifiers: [.command])), origin: .planner))]) }
        for insists in [true, false] {
            let observer = FakeObserver(snapshot: Self.anotherWindow(nil), reobserveHandler: { _, index in
                ObservationUpdate(snapshot: Self.anotherWindow(index), elementsInvalidated: true, generation: UInt64(index + 2))
            })
            let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: again()) }, continueHandler: { _, context in
                insists || context.plannerNote == nil ? again() : makePlannedStream([.control(.done)])
            })
            let harness = LoopTestHarness(observer: observer, router: router, executor: FakeStepExecutor())
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre uma aba nova"))
            #expect(await harness.executor.executedSteps.count == 1)
            #expect(await harness.overlay.states.contains { $0.1 == SpokenMessages.repeatedOnce() } == insists)
            await harness.coordinator.stop()
        }
    }

    // MARK: A measure is no count, and one key over and over

    @Test("A number with its unit is not how many times", arguments: [
        ("pula 10 segundos", 1), ("pula dez segundos", 1), ("avança 2 minutos", 1), ("avança 1h30", 1), ("volta 2 horas e 30 minutos", 1), ("skip 10 seconds", 1),
        ("pula 10s", 1), ("espera 10 ou 15 segundos", 1), ("aumenta o brilho 10%", 1), ("aumenta 10 por cento", 1), ("gira 90 graus", 1), ("rotate 90 degrees", 1),
        ("paga 50 reais pra Ana", 1), ("paga R$ 1.250,50 pra Ana", 1), ("pay $20", 1), ("paga 20 dólares", 1),
        ("cria um lembrete pra daqui a 10 minutos", 1), ("pula 10 segundos três vezes", 3), ("cria 3 lembretes de 5 minutos", 3),
    ])
    func measures(request: String, times: Int) { #expect(RepeatedStepGuard.timesAsked(request) == times) }

    @Test("Lines and pages may be made or deleted one by one: no limit", arguments: ["apaga 3 linhas", "cria 3 páginas", "desce 5 páginas", "delete 2 lines"])
    func linesAndPages(_ request: String) { #expect(RepeatedStepGuard.timesAsked(request) == nil) }

    private static func same(_ key: String, _ rounds: Int) -> [[String]] { Array(repeating: ["press \(key)"], count: rounds) + [["done"]] }

    @Test("The same key alone in three rounds ends the request in silence", arguments: [("pula 10 segundos", "right"), ("avança o vídeo", "right"), ("desce mais", "page-down")])
    func theSameKeyOverAndOver(request: String, key: String) async {
        let model = TimedPlannerModel(rounds: Self.same(key, 7), screen: Self.anotherWindow)
        let run = await model.run(request)
        #expect(run.executedVerbs.count == 3)
        #expect(run.shownErrors.isEmpty)
    }

    @Test("As many as the words say", arguments: [("aperta a seta 5 vezes", "right", 5), ("desce 5 páginas", "page-down", 5), ("pula 2 páginas", "page-down", 3)])
    func asManyAsSaid(request: String, key: String, times: Int) async {
        let run = await TimedPlannerModel(rounds: Self.same(key, times), screen: Self.anotherWindow).run(request)
        #expect(run.executedVerbs.count == times)
    }

    @Test("Another key, another step in the answer, or a shortcut, is not the same key alone", arguments: [
        [["press right"], ["press right"], ["press left"], ["press right"], ["press right"]],
        [["press right"], ["press right", "press tab"], ["press right"], ["press right"]],
        [["press ctrl+tab"], ["press ctrl+tab"], ["press ctrl+tab"], ["press ctrl+tab"]],
    ])
    func otherWorkGoesOn(rounds: [[String]]) async {
        let run = await TimedPlannerModel(rounds: rounds + [["done"]], screen: Self.anotherWindow).run("arruma isso")
        #expect(run.executedVerbs.count == rounds.flatMap { $0 }.count)
    }

    /// Trying different values in the same wrong field, directly or with Return between them, is refused on all three systems.
    @Test(arguments: [HostSystem.mac, .windows, .linux], [false, true])
    func differentValuesInTheSameFieldAreRefused(system: HostSystem, withReturn: Bool) {
        let field = box("Hora", y: 100, .textField)
        let first = RepeatedStepGuard.Worked(action: type("16:30", "e2"), scene: field, changedScreen: true, round: 0)
        let before = withReturn ? [first] : []
        let last = withReturn
            ? RepeatedStepGuard.Worked(action: press("return", []), scene: field, changedScreen: true, round: 0)
            : first
        #expect(RepeatedStepGuard.refuses(
            type("17:30", "e2"), scene: field, focusTakesText: true, after: last, before: before, round: 1,
            request: "marca a reunião às 17:30", fieldValue: "16:30", on: system), "\(system) withReturn=\(withReturn)")
    }

    /// A list/table filled line by line, another action in between, or a correction said by the person still runs.
    @Test func differentValuesThatMustStillRun() {
        let textField = box("Item", y: 100, .textField)
        let textArea = box("Nota", y: 100, .textArea)
        let cell = box("B2", y: 100, .cell)
        let first = RepeatedStepGuard.Worked(action: type("16:30", "e2"), scene: textField, changedScreen: true, round: 0)
        let enter = RepeatedStepGuard.Worked(action: press("return", []), scene: textField, changedScreen: true, round: 0)
        let tab = RepeatedStepGuard.Worked(action: press("tab", []), scene: textField, changedScreen: true, round: 0)
        // List requested with several items.
        #expect(!RepeatedStepGuard.refuses(
            type("pão", "e2"), scene: textField, focusTakesText: true, after: enter, before: [first], round: 1,
            request: "adiciona leite e pão", fieldValue: "16:30"))
        // Multi-line area and table cell.
        let areaFirst = RepeatedStepGuard.Worked(action: type("16:30", "e2"), scene: textArea, changedScreen: true, round: 0)
        let cellFirst = RepeatedStepGuard.Worked(action: type("16:30", "e2"), scene: cell, changedScreen: true, round: 0)
        let areaRefused = RepeatedStepGuard.refuses(
            type("17:30", "e2"), scene: textArea, focusTakesText: true, after: areaFirst, before: [], round: 1, request: "escreve 17:30", fieldValue: "16:30")
        let cellRefused = RepeatedStepGuard.refuses(
            type("17:30", "e2"), scene: cell, focusTakesText: true, after: cellFirst, before: [], round: 1, request: "coloca 17:30", fieldValue: "16:30")
        #expect(!areaRefused)
        #expect(!cellRefused)
        // Another step between them (Tab moves to another field).
        let tabRefused = RepeatedStepGuard.refuses(
            type("17:30", "e2"), scene: textField, focusTakesText: true, after: tab, before: [first], round: 1,
            request: "marca a reunião às 17:30", fieldValue: "16:30")
        #expect(!tabRefused)
        // A correction said by the person.
        let correctionRefused = RepeatedStepGuard.refuses(
            type("17:30", "e2"), scene: textField, focusTakesText: true, after: enter, before: [first], round: 1,
            request: "coloca 16:30, não, 17:30", fieldValue: "16:30")
        #expect(!correctionRefused)
        // A field that refused the first value and shows an error.
        let errorRefused = RepeatedStepGuard.refuses(
            type("17:30", "e2"), scene: textField, focusTakesText: true, after: enter, before: [first], round: 1,
            request: "marca a reunião às 17:30", fieldValue: "16:30", fieldShowsError: true)
        #expect(!errorRefused)
        // A first typing that never changed the screen.
        let unchanged = RepeatedStepGuard.Worked(action: type("16:30", "e2"), scene: textField, changedScreen: false, round: 0)
        let retryRefused = RepeatedStepGuard.refuses(
            type("17:30", "e2"), scene: textField, focusTakesText: true, after: unchanged, before: [], round: 1,
            request: "marca a reunião às 17:30", fieldValue: "16:30")
        #expect(!retryRefused)
        let errorScreen = AccessibilitySnapshot(
            app: LoopTestFixtures.sampleApp,
            elements: [ScreenElement(id: ElementID(rawValue: "err"), role: .staticText, rawRole: "AXStaticText", value: "Horário inválido", depth: 1)],
            capturedAt: Date())
        #expect(RepeatedStepGuard.screenShowsError(errorScreen))
        #expect(!RepeatedStepGuard.screenShowsError(LoopTestFixtures.snapshot()))
        // Search and multi-query requests in the same field must run.
        let secondSearchMilk = RepeatedStepGuard.refuses(
            type("café", "e2"), scene: textField, focusTakesText: true, after: enter, before: [first], round: 1,
            request: "procura leite, depois café", fieldValue: "16:30")
        let secondSearchXY = RepeatedStepGuard.refuses(
            type("Y", "e2"), scene: textField, focusTakesText: true, after: enter, before: [first], round: 1,
            request: "pesquisa X e depois Y", fieldValue: "16:30")
        #expect(!secondSearchMilk)
        #expect(!secondSearchXY)
    }

    /// Retrying a search or a browser address bar across macOS, Windows and Linux must still run.
    @Test(arguments: [
        (HostSystem.mac, "com.apple.Safari", ElementRole.textField, "AXSearchField", "Pesquisar", false),
        (.windows, "chrome.exe", .comboBox, "AXComboBox", "Barra de endereços e de pesquisa", false),
        (.linux, "google-chrome", .textField, "AXTextField", "Address and search bar", false),
        (.linux, "firefox", .textField, "AXTextField", "Location", false),
        (.mac, "com.apple.AddressBook", .textField, "AXSearchField", "Buscar", false),
        (.windows, "outlook.exe", .textField, "AXTextField", "Pesquisar", false),
    ])
    func searchAndAddressBarsAllowDifferentValues(
        system: HostSystem, bundleID: String, role: ElementRole, rawRole: String, label: String, insidePage: Bool
    ) {
        let app = AppRef(bundleID: bundleID, name: bundleID, pid: 50)
        let web = ScreenElement(id: ElementID(rawValue: "web"), role: .group, rawRole: "AXWebArea", depth: 1, app: app)
        let bar = ScreenElement(
            id: ElementID(rawValue: "bar"), role: role, rawRole: rawRole, label: label,
            frame: Rect(x: 40, y: 40, width: 400, height: 28), isEnabled: true, parent: insidePage ? web.id : nil, depth: 2, app: app)
        let snapshot = AccessibilitySnapshot(app: app, elements: insidePage ? [web, bar] : [bar], capturedAt: Date(), focusedElement: bar.id)
        let scene = box(label, y: 40, role)
        let first = RepeatedStepGuard.Worked(action: type("João Silva", "bar"), scene: scene, changedScreen: true, round: 0)
        let enter = RepeatedStepGuard.Worked(action: press("return", []), scene: scene, changedScreen: true, round: 0)
        let allowed = RepeatedStepGuard.isSearchOrAddressBar(target: bar, in: snapshot, on: system)
        #expect(allowed, "\(system) \(bundleID) \(label)")
        let refused = RepeatedStepGuard.refuses(
            type("João", "bar"), scene: scene, focusTakesText: true, after: enter, before: [first], round: 1,
            request: "procura o João Silva nos contatos", fieldValue: "João Silva", isSearchOrAddressBar: allowed, on: system)
        #expect(!refused, "\(system) \(bundleID) \(label)")
    }

    /// A shipping address field inside a web page or inside Contacts is not the browser's address bar.
    @Test func regularAddressFieldsStayProtected() {
        let browser = AppRef(bundleID: "com.google.Chrome", name: "Chrome", pid: 60)
        let web = ScreenElement(id: ElementID(rawValue: "web"), role: .group, rawRole: "AXWebArea", depth: 1, app: browser)
        let formField = ScreenElement(
            id: ElementID(rawValue: "addr"), role: .textField, rawRole: "AXTextField", label: "Endereço",
            frame: Rect(x: 40, y: 200, width: 300, height: 24), isEnabled: true, parent: web.id, depth: 2, app: browser)
        let webSnapshot = AccessibilitySnapshot(app: browser, elements: [web, formField], capturedAt: Date(), focusedElement: formField.id)
        #expect(!RepeatedStepGuard.isSearchOrAddressBar(target: formField, in: webSnapshot, on: .mac))

        let contacts = AppRef(bundleID: "com.apple.AddressBook", name: "Contatos", pid: 61)
        let contactAddr = ScreenElement(
            id: ElementID(rawValue: "addr"), role: .textField, rawRole: "AXTextField", label: "Endereço",
            frame: Rect(x: 40, y: 200, width: 300, height: 24), isEnabled: true, depth: 1, app: contacts)
        let contactsSnapshot = AccessibilitySnapshot(app: contacts, elements: [contactAddr], capturedAt: Date(), focusedElement: contactAddr.id)
        #expect(!RepeatedStepGuard.isSearchOrAddressBar(target: contactAddr, in: contactsSnapshot, on: .mac))
    }

    /// Scanning the screen for errors, reading field value and inspecting search/address bars only run when the guard sees a second, different value in the same single-line field.
    @Test func screenErrorAndSearchChecksAreDeferredUntilNeeded() {
        let field = box("Hora", y: 100, .textField)
        let otherField = box("Nome", y: 160, .textField)
        let buttonScene = button("Nova Pasta")
        let first = RepeatedStepGuard.Worked(action: type("16:30", "e2"), scene: field, changedScreen: true, round: 0)
        let enter = RepeatedStepGuard.Worked(action: press("return", []), scene: field, changedScreen: true, round: 0)
        let opened = RepeatedStepGuard.Worked(action: click("e1"), scene: buttonScene, changedScreen: true, round: 0)

        func countReads(
            _ action: Action, scene: StepScene, after last: RepeatedStepGuard.Worked?, before: [RepeatedStepGuard.Worked] = [],
            round: Int = 1, request: String = "marca a reunião às 17:30",
            fieldValue: String? = "16:30", isSearch: Bool = false, showsError: Bool = false
        ) -> (refusal: RepeatedStepGuard.Refusal?, valueReads: Int, searchReads: Int, errorReads: Int) {
            var valueReads = 0
            var searchReads = 0
            var errorReads = 0
            func readValue() -> String? { valueReads += 1; return fieldValue }
            func readSearch() -> Bool { searchReads += 1; return isSearch }
            func readError() -> Bool { errorReads += 1; return showsError }
            let result = RepeatedStepGuard.refusal(
                action, scene: scene, focusTakesText: true, after: last, before: before, round: round,
                request: request, fieldValue: readValue(), fieldShowsError: readError(), isSearchOrAddressBar: readSearch())
            return (result, valueReads, searchReads, errorReads)
        }

        // Click and scroll: zero reads.
        let clicked = countReads(click("e9"), scene: buttonScene, after: opened)
        #expect(clicked.refusal == .repeated)
        #expect(clicked.valueReads == 0 && clicked.searchReads == 0 && clicked.errorReads == 0)

        let scrolled = countReads(.scroll(target: .element(ElementID(rawValue: "e1")), dx: 0, dy: -200), scene: StepScene(), after: first)
        #expect(scrolled.refusal == nil)
        #expect(scrolled.valueReads == 0 && scrolled.searchReads == 0 && scrolled.errorReads == 0)

        // First typing (empty history or after a click), same value, different field, or same round: zero reads.
        let firstWithNoHistory = countReads(type("16:30", "e2"), scene: field, after: nil)
        #expect(firstWithNoHistory.valueReads == 0 && firstWithNoHistory.searchReads == 0 && firstWithNoHistory.errorReads == 0)

        let firstAfterClick = countReads(type("16:30", "e2"), scene: field, after: opened)
        #expect(firstAfterClick.valueReads == 0 && firstAfterClick.searchReads == 0 && firstAfterClick.errorReads == 0)

        let sameValue = countReads(type("16:30", "e2"), scene: field, after: first)
        #expect(sameValue.refusal == .repeated)
        #expect(sameValue.valueReads == 0 && sameValue.searchReads == 0 && sameValue.errorReads == 0)

        let otherTarget = countReads(type("Ana", "e3"), scene: otherField, after: first)
        #expect(otherTarget.valueReads == 0 && otherTarget.searchReads == 0 && otherTarget.errorReads == 0)

        let sameRound = countReads(type("17:30", "e2"), scene: field, after: first, round: 0)
        #expect(sameRound.valueReads == 0 && sameRound.searchReads == 0 && sameRound.errorReads == 0)

        // Multi-line area and table cell: zero reads.
        let area = box("Nota", y: 100, .textArea)
        let areaFirst = RepeatedStepGuard.Worked(action: type("16:30", "e2"), scene: area, changedScreen: true, round: 0)
        let areaCheck = countReads(type("17:30", "e2"), scene: area, after: areaFirst)
        #expect(areaCheck.valueReads == 0 && areaCheck.searchReads == 0 && areaCheck.errorReads == 0)

        // Cleared field: stops right after checking field value (no search or error scan).
        let cleared = countReads(type("17:30", "e2"), scene: field, after: enter, before: [first], fieldValue: "")
        #expect(cleared.refusal == nil)
        #expect(cleared.valueReads == 1 && cleared.searchReads == 0 && cleared.errorReads == 0)

        // Different value in the same single-line field: search bar checked once and skips the screen error scan.
        let searchRetry = countReads(type("17:30", "e2"), scene: field, after: enter, before: [first], isSearch: true)
        #expect(searchRetry.refusal == nil)
        #expect(searchRetry.valueReads == 1 && searchRetry.searchReads == 1 && searchRetry.errorReads == 0)

        // Regular field: each check runs exactly once and reports .differentValue or nil.
        let refused = countReads(type("17:30", "e2"), scene: field, after: enter, before: [first])
        #expect(refused.refusal == .differentValue)
        #expect(refused.valueReads == 1 && refused.searchReads == 1 && refused.errorReads == 1)

        let errorAllowed = countReads(type("17:30", "e2"), scene: field, after: enter, before: [first], showsError: true)
        #expect(errorAllowed.refusal == nil)
        #expect(errorAllowed.valueReads == 1 && errorAllowed.searchReads == 1 && errorAllowed.errorReads == 1)
    }

    @Test func fieldStillShowsRecognizesReformattedValuesOnly() {
        #expect(RepeatedStepGuard.fieldStillShows("oi", in: "oi"))
        #expect(RepeatedStepGuard.fieldStillShows("16:30", in: "16:30:00"))
        #expect(RepeatedStepGuard.fieldStillShows("9:05", in: "09:05"))
        #expect(RepeatedStepGuard.fieldStillShows("16:30", in: "4:30 PM"))
        #expect(RepeatedStepGuard.fieldStillShows("12", in: "12,00"))
        #expect(RepeatedStepGuard.fieldStillShows("12", in: "12%"))
        #expect(RepeatedStepGuard.fieldStillShows("12", in: "12 px"))
        #expect(RepeatedStepGuard.fieldStillShows("1250", in: "1.250,00"))
        #expect(RepeatedStepGuard.fieldStillShows("1250", in: "1,250.00"))
        #expect(RepeatedStepGuard.fieldStillShows("11999998888", in: "(11) 99999-8888"))
        #expect(!RepeatedStepGuard.fieldStillShows("oi", in: ""))
        #expect(!RepeatedStepGuard.fieldStillShows("oi", in: nil))
        #expect(!RepeatedStepGuard.fieldStillShows("oi", in: "tchau"))
        #expect(!RepeatedStepGuard.fieldStillShows("12", in: "1214"))
        #expect(!RepeatedStepGuard.fieldStillShows("1", in: "2"))
        #expect(!RepeatedStepGuard.fieldStillShows("12,5", in: "125"))
        #expect(!RepeatedStepGuard.fieldStillShows("16:30", in: "17:30"))
    }

    /// A single-line chat or item field that clears after Enter (or holds something else) must accept the next value.
    @Test(arguments: [
        ("Mensagem", "manda oi e depois manda tchau", "oi", "tchau", ""),
        ("Item", "coloca 1 e 2", "1", "2", ""),
        ("Mensagem", "manda oi e depois manda tchau", "oi", "tchau", "outra coisa"),
    ])
    func chatAndItemFieldsThatClearRunTheSecondValue(
        label: String, request: String, firstText: String, secondText: String, valueAfterEnter: String
    ) async {
        let screen: @Sendable (Int?) -> AccessibilitySnapshot = { index in
            var snapshot = Self.anotherWindow(index)
            snapshot.elements = snapshot.elements.filter { $0.id.rawValue != "e2" } + [ScreenElement(
                id: ElementID(rawValue: "e2"), role: .textField, rawRole: "AXTextField", label: label, value: valueAfterEnter,
                frame: Rect(x: 40, y: 100, width: 200, height: 24), isFocused: true, app: snapshot.app)]
            return snapshot
        }
        let model = TimedPlannerModel(
            rounds: [["type \"\(firstText)\" @e2", "press return"], ["type \"\(secondText)\" @e2", "press return"], ["done"]],
            screen: screen)
        let run = await model.run(request)
        #expect(run.typedTexts == [firstText, secondText], "\(label) (\(request))")
    }

    /// Portuguese "no" ("em o") after a comma is not the English correction word "no".
    @Test func portugueseNoIsNotACorrection() {
        let field = box("Tamanho", y: 100, .textField)
        let first = RepeatedStepGuard.Worked(action: type("12", "e2"), scene: field, changedScreen: true, round: 0)
        let enter = RepeatedStepGuard.Worked(action: press("return", []), scene: field, changedScreen: true, round: 0)
        let ptDirect = RepeatedStepGuard.isDifferentValueInSameField(
            type("14", "e2"), scene: field, after: enter, before: [first], round: 1,
            request: "muda a fonte no título, põe 14", fieldValue: "12")
        let ptNoBeforeValue = RepeatedStepGuard.isDifferentValueInSameField(
            type("20", "e2"), scene: field, after: enter, before: [first], round: 1,
            request: "muda o valor, no 14 coloca 20", fieldValue: "12")
        let ptRefused = RepeatedStepGuard.refuses(
            type("grande", "e2"), scene: field, focusTakesText: true, after: enter, before: [first], round: 1,
            request: "muda a fonte no título, deixa grande", fieldValue: "12")
        let isolatedNo = RepeatedStepGuard.isDifferentValueInSameField(
            type("14", "e2"), scene: field, after: enter, before: [first], round: 1,
            request: "no, 14", fieldValue: "12")
        let englishNo = RepeatedStepGuard.isDifferentValueInSameField(
            type("14", "e2"), scene: field, after: enter, before: [first], round: 1,
            request: "set font size to 12, no, 14", fieldValue: "12")
        let englishCommaNo = RepeatedStepGuard.isDifferentValueInSameField(
            type("14", "e2"), scene: field, after: enter, before: [first], round: 1,
            request: "put 12, no 14", fieldValue: "12")
        #expect(ptDirect)
        #expect(ptNoBeforeValue)
        #expect(ptRefused)
        #expect(!isolatedNo)
        #expect(!englishNo)
        #expect(!englishCommaNo)
    }

    @Test func retryingASearchInTheLoopRunsBothQueries() async {
        let screen: @Sendable (Int?) -> AccessibilitySnapshot = { index in
            var snapshot = Self.anotherWindow(index)
            snapshot.elements = snapshot.elements.filter { $0.id.rawValue != "e2" } + [ScreenElement(
                id: ElementID(rawValue: "e2"), role: .textField, rawRole: "AXSearchField", label: "Pesquisar contatos", value: "",
                frame: Rect(x: 40, y: 100, width: 200, height: 24), isFocused: true, app: snapshot.app)]
            return snapshot
        }
        let model = TimedPlannerModel(
            rounds: [["type \"João Silva\" @e2", "press return"], ["type \"João\" @e2", "press return"], ["done"]],
            screen: screen)
        let run = await model.run("procura o João Silva nos contatos")
        #expect(run.typedTexts == ["João Silva", "João"])
    }

    @Test func differentValuesInTheSameFieldInTheLoop() async {
        let screen: @Sendable (Int?) -> AccessibilitySnapshot = { index in
            var snapshot = Self.anotherWindow(index)
            snapshot.elements = snapshot.elements.filter { $0.id.rawValue != "e2" } + [ScreenElement(
                id: ElementID(rawValue: "e2"), role: .textField, rawRole: "AXTextField", label: "Hora", value: "16:30",
                frame: Rect(x: 40, y: 100, width: 120, height: 24), isFocused: true, app: snapshot.app)]
            return snapshot
        }
        let model = TimedPlannerModel(
            rounds: [["type \"16:30\" @e2", "press return"], ["type \"17:30\" @e2", "press return"], ["done"]],
            screen: screen)
        let run = await model.run("muda o horário para 17:30")
        #expect(run.typedTexts == ["16:30"])
        #expect(model.plannerNotes.compactMap { $0 }.contains { $0.contains("did not run") && !$0.contains("17:30") })
    }

    @Test("toggle buttons cannot be repeated in the same request", arguments: [
        "Mudo", "Mute", "Unmute", "Ativar som", "Desativar som", "Silenciar",
        "Play", "Pause", "Pausar", "Tela cheia", "Full screen", "Legendas", "Captions",
        "Modo escuro", "Dark mode", "Toggle", "Alternar", "Shuffle", "Repeat",
    ])
    func toggleButtonsRefuseRepeat(_ name: String) {
        let toggle = button(name)
        let first = RepeatedStepGuard.Worked(action: click("e1"), scene: toggle, changedScreen: false, round: 0)
        let other = RepeatedStepGuard.Worked(action: click("e2"), scene: button("Outro"), changedScreen: true, round: 1)
        #expect(RepeatedStepGuard.refusal(
            click("e9"), scene: toggle, focusTakesText: false, after: first, round: 1,
            request: "bota o som de volta") == .toggle, "\(name) right after with unchanged screen")
        #expect(RepeatedStepGuard.refusal(
            click("e9"), scene: toggle, focusTakesText: false, after: other, before: [first], round: 2,
            request: "bota o som de volta") == .toggle, "\(name) with another step in between")
        #expect(RepeatedStepGuard.note(for: click("e9"), request: "bota o som de volta", isToggle: true)
            .lowercased().contains("toggle"))
    }

    @Test("explicitly asking twice for a toggle allows two clicks and refuses the third")
    func toggleAllowsExplicitCount() {
        let mute = button("Mudo")
        let first = RepeatedStepGuard.Worked(action: click("e1"), scene: mute, changedScreen: false, round: 0)
        let second = RepeatedStepGuard.Worked(action: click("e2"), scene: mute, changedScreen: false, round: 1)
        #expect(RepeatedStepGuard.refusal(
            click("e3"), scene: mute, focusTakesText: false, after: first, round: 1,
            request: "clica duas vezes em mudo") == nil)
        #expect(RepeatedStepGuard.refusal(
            click("e4"), scene: mute, focusTakesText: false, after: second, before: [first], round: 2,
            request: "clica duas vezes em mudo") == .toggle)
    }

    @Test("counters and navigation buttons stay repeatable", arguments: [
        "+", "-", "−", "Aumentar", "Diminuir", "Increase", "Decrease",
        "Próximo", "Próxima", "Next", "Anterior", "Previous", "Avançar", "Go forward", "Seguinte",
    ])
    func countersAndNavigationStayRepeatable(_ name: String) {
        let control = button(name)
        let first = RepeatedStepGuard.Worked(action: click("e1"), scene: control, changedScreen: true, round: 0)
        #expect(RepeatedStepGuard.refusal(
            click("e9"), scene: control, focusTakesText: false, after: first, round: 1,
            request: "avança") == nil, "\(name)")
        for ax in ["AXIncrement", "AXDecrement"] {
            let step = Action.performElementAction(ElementID(rawValue: "e1"), name: ax)
            let worked = RepeatedStepGuard.Worked(action: step, scene: button("Volume", .slider), changedScreen: true, round: 0)
            #expect(RepeatedStepGuard.refusal(
                step, scene: button("Volume", .slider), focusTakesText: false, after: worked, round: 1,
                request: "ajusta o volume") == nil, "\(ax)")
        }
    }

    @Test("repeating mute in the loop sends the toggle note back instead of clicking again")
    func muteToggleRefusedInTheLoop() async {
        let screen: @Sendable (Int?) -> AccessibilitySnapshot = { index in
            var snapshot = Self.anotherWindow(index)
            snapshot.elements = snapshot.elements + [ScreenElement(
                id: ElementID(rawValue: "e9"), role: .button, rawRole: "AXButton", label: "Mudo",
                frame: Rect(x: 100, y: 100, width: 40, height: 30), isEnabled: true, actions: ["AXPress"], app: snapshot.app)]
            return snapshot
        }
        let model = TimedPlannerModel(
            rounds: Array(repeating: ["click @e9"], count: 6) + [["done"]],
            screen: screen)
        let run = await model.run("bota o som de volta")
        #expect(run.executedVerbs == ["click"])
        #expect(model.plannerNotes.compactMap { $0 }.contains { $0.contains("did not run") && $0.lowercased().contains("toggle") })
    }

    @Test("same-named toggle buttons at different places both run; same place stays refused", arguments: [
        "Play", "Ativar", "Curtir", "Seguir",
    ])
    func toggleAtDifferentPlacesRuns(_ name: String) {
        var bar = button(name)
        bar.targetFrame = Rect(x: 100, y: 700, width: 40, height: 30)
        var row = button(name)
        row.targetFrame = Rect(x: 300, y: 240, width: 40, height: 30)
        let first = RepeatedStepGuard.Worked(action: click("e1"), scene: bar, changedScreen: true, round: 0)
        let search = RepeatedStepGuard.Worked(action: click("e2"), scene: button("Buscar"), changedScreen: true, round: 1)
        #expect(RepeatedStepGuard.refusal(
            click("e9"), scene: row, focusTakesText: false, after: search, before: [first], round: 2,
            request: "toca a playlist X") == nil, "\(name) at different place")
        #expect(RepeatedStepGuard.refusal(
            click("e9"), scene: bar, focusTakesText: false, after: search, before: [first], round: 2,
            request: "toca a playlist X") == .toggle, "\(name) at same place with another step in between")
    }

    @Test("Seguir and Deixar de seguir are toggles when repeated at the same place")
    func followAndUnfollowPortugueseToggles() {
        for name in ["Seguir", "Deixar de seguir", "Parar de seguir"] {
            var btn = button(name)
            btn.targetFrame = Rect(x: 400, y: 200, width: 80, height: 30)
            let first = RepeatedStepGuard.Worked(action: click("e1"), scene: btn, changedScreen: false, round: 0)
            #expect(RepeatedStepGuard.refusal(
                click("e2"), scene: btn, focusTakesText: false, after: first, round: 1,
                request: "segue essa conta") == .toggle, "\(name)")
        }
    }

    @Test("Play in player bar followed by Play in search result runs in the loop")
    func playBarThenPlayResultRunsInLoop() async {
        let screen: @Sendable (Int?) -> AccessibilitySnapshot = { index in
            var snapshot = Self.anotherWindow(index)
            snapshot.elements.append(ScreenElement(
                id: ElementID(rawValue: "e9"), role: .button, rawRole: "AXButton", label: "Play",
                frame: Rect(x: 100, y: 700, width: 40, height: 30), isEnabled: true, actions: ["AXPress"], app: snapshot.app))
            if index != nil {
                snapshot.elements.append(ScreenElement(
                    id: ElementID(rawValue: "e10"), role: .button, rawRole: "AXButton", label: "Play",
                    frame: Rect(x: 300, y: 240, width: 40, height: 30), isEnabled: true, actions: ["AXPress"], app: snapshot.app))
            }
            return snapshot
        }
        let model = TimedPlannerModel(
            rounds: [["click @e9"], ["click @e10"], ["done"]],
            screen: screen)
        let run = await model.run("toca a playlist X")
        #expect(run.executedVerbs == ["click", "click"])
    }

    @Test("moving the window between two clicks on Mudo still refuses the repeat")
    func muteAfterWindowMovesStillRefused() async {
        let screen: @Sendable (Int?) -> AccessibilitySnapshot = { index in
            var snapshot = Self.anotherWindow(index)
            let moved = index != nil
            let winX = moved ? 300.0 : 100.0
            let winY = moved ? 200.0 : 100.0
            snapshot.elements = [
                ScreenElement(id: ElementID(rawValue: "w1"), role: .window, rawRole: "AXWindow", title: "Player",
                              frame: Rect(x: winX, y: winY, width: 600, height: 400), app: snapshot.app),
                ScreenElement(id: ElementID(rawValue: "e9"), role: .button, rawRole: "AXButton", label: "Mudo",
                              frame: Rect(x: winX + 40, y: winY + 60, width: 40, height: 30), isEnabled: true, actions: ["AXPress"], app: snapshot.app),
            ]
            return snapshot
        }
        let model = TimedPlannerModel(
            rounds: [["click @e9"], ["click @e9"], ["done"]],
            screen: screen)
        let run = await model.run("bota o som de volta")
        #expect(run.executedVerbs == ["click"])
        #expect(model.plannerNotes.compactMap { $0 }.contains { $0.contains("did not run") && $0.lowercased().contains("toggle") })
    }
}
