import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// "Abre a nota Mercado" with the note in the list in front: it opens with no model, and in any doubt nothing is pressed.
@Suite("Opening an item by its name")
struct ItemOpeningTests {
    private static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 501)
    private static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 504)
    private static let explorer = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 507)
    private static let stickyNotes = AppRef(bundleID: #"c:\program files\windowsapps\microsoft.microsoftstickynotes_1.0\microsoft.notes.exe"#, name: "Microsoft.Notes", pid: 508)
    private static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 503)
    private static let unknown = AppRef(bundleID: "com.example.mural", name: "Mural", pid: 505)

    private enum Kind { case lines, icons, fields }

    private struct Installed: FastPathApplicationResolving {
        private static let names = ["notes": "com.apple.Notes", "word": "com.microsoft.Word", "finder": "com.apple.finder"]
        func resolveApplication(named name: String) -> FastPathApplication? {
            Self.names[TextNormalizer.normalize(name)].map { FastPathApplication(displayName: name.capitalized, bundleID: $0) }
        }
        func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    }

    /// A window with one list of things called `names`, as notes and files are listed.
    private static func screen(_ app: AppRef, _ names: [String], as kind: Kind = .lines, isCut: Bool = false, asks: Bool = false, inAPage: Bool = false) -> AccessibilitySnapshot {
        var elements: [ScreenElement] = []
        func add(_ id: String, _ role: ElementRole, _ raw: String, in parent: String?, _ frame: Rect, label: String? = nil, value: String? = nil, isSelected: Bool = false) {
            elements.append(ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: label, value: value, frame: frame, isSelected: isSelected,
                                          parent: parent.map { ElementID(rawValue: $0) }, depth: parent.flatMap { holder in elements.first { $0.id.rawValue == holder }?.depth }.map { $0 + 1 } ?? 0, app: app))
        }
        add("window", .window, "AXWindow", in: nil, Rect(x: 0, y: 0, width: 1_200, height: 800), label: app.name)
        if inAPage { add("page", .group, "AXWebArea", in: "window", Rect(x: 0, y: 40, width: 1_200, height: 760)) }
        add("scroll", .scrollArea, "AXScrollArea", in: inAPage ? "page" : "window", Rect(x: 200, y: 40, width: 900, height: 700))
        add("list", .list, kind == .icons ? "AXList" : "AXTable", in: "scroll", Rect(x: 200, y: 40, width: 900, height: 700))
        for (index, name) in names.enumerated() {
            let frame = Rect(x: 210, y: Double(60 + index * 60), width: 800, height: 56)
            switch kind {
            case .icons: add("i\(index)", .image, "AXImage", in: "list", frame, label: name)
            case .lines, .fields:
                add("i\(index)", .row, "AXRow", in: "list", frame)
                add("i\(index).cell", .cell, "AXCell", in: "i\(index)", frame)
                add("i\(index).name", kind == .fields ? .textField : .staticText, kind == .fields ? "AXTextField" : "AXStaticText", in: "i\(index).cell",
                    Rect(x: 220, y: frame.minY + 6, width: 300, height: 18), value: kind == .fields ? "<hidden len=\(name.count)>" : name)
                add("i\(index).date", .staticText, "AXStaticText", in: "i\(index).cell", Rect(x: 600, y: frame.minY + 6, width: 80, height: 18), value: "14:50")
            }
        }
        if asks { add("sheet", .group, "AXSheet", in: "window", Rect(x: 400, y: 200, width: 400, height: 200), label: "aviso") }
        return AccessibilitySnapshot(app: app, windowTitle: app.name, elements: elements, capturedAt: Date(timeIntervalSince1970: 0), truncated: isCut)
    }

    /// A list of notes with `heading` over them, a line with nothing beside its name.
    private static func under(_ heading: String, _ names: [String]) -> AccessibilitySnapshot {
        var screen = screen(notes, [heading] + names)
        screen.elements.removeAll { $0.id.rawValue == "i0.date" }
        return screen
    }

    /// The turn over a first reading cut by its time, with the whole screen read next: the clicks, the calls to a model and the readings.
    private func turn(_ said: String, cut: AccessibilitySnapshot, whole: AccessibilitySnapshot) async -> (clicked: [Action], calls: Int, readings: Int) {
        let observer = FakeObserver(snapshot: cut, reobserveHandler: { _, index in ObservationUpdate(snapshot: whole, generation: UInt64(index + 2)) })
        let executor = FakeStepExecutor(), writer = ScriptedAnswers(["done"])
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(fastPath: FastPathEngine(appResolver: Installed(), system: .mac), generator: writer, plannerSpeculationEnabled: false),
                gate: FakeStepGate(), executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: FakeOverlay(),
                journal: ActionJournal(), eventBus: EventBus()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20)),
            system: .mac, timeSource: ManualTimeSource().source)
        var transcript = RoutingFixtures.transcript(said)
        transcript.origin = .typed
        await coordinator.runTurn(transcript: transcript)
        await coordinator.stop()
        // The reading that follows a step is not one before deciding.
        let readings = await observer.reobserveActions.filter { $0 == .wait(milliseconds: 0) }.count
        return (await executor.executedSteps.map(\.action), writer.calls, readings)
    }

    @Test("Half a screen is read whole before a model is asked", .timeLimit(.minutes(5)), arguments: [
        ("abre o arquivo lista de compras", AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 504), "lista de compras"),
        ("abre a nota Mercado", AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 501), "Mercado"),
    ])
    func readWholeBeforeAsking(_ said: String, _ app: AppRef, _ name: String) async {
        let kind: Kind = app == Self.finder ? .icons : .lines
        let cut = Self.screen(app, ["Viagem"], as: kind, isCut: true), whole = Self.screen(app, ["Viagem", name], as: kind)
        let run = await turn(said, cut: cut, whole: whole)
        #expect(run.clicked == [.click(target: .element(ElementID(rawValue: "i1")), button: .left, count: kind == .icons ? 2 : 1)])
        #expect(run.calls == 0)
        #expect(run.readings == 1)
    }

    @Test(.timeLimit(.minutes(5))) func anItemThatIsNotThereGoesToTheModelAfterOneReading() async {
        let cut = Self.screen(Self.finder, ["Viagem"], as: .icons, isCut: true), whole = Self.screen(Self.finder, ["Viagem", "Fotos"], as: .icons)
        let run = await turn("abre o arquivo lista de compras", cut: cut, whole: whole)
        #expect(run.clicked.isEmpty)
        #expect(run.calls == 1)
        #expect(run.readings == 1)
    }

    @Test(.timeLimit(.minutes(5))) func aWholeScreenIsNotReadAgain() async {
        let screen = Self.screen(Self.finder, ["Viagem"], as: .icons)
        let run = await turn("abre o arquivo lista de compras", cut: screen, whole: screen)
        #expect(run.calls == 1)
        #expect(run.readings == 0)
    }

    /// The item that is pressed and how many times.
    private func pressed(_ said: String, _ origin: RequestOrigin = .shortcut, on screen: AccessibilitySnapshot) -> String? {
        var transcript = RoutingFixtures.transcript(said)
        transcript.origin = origin
        guard let steps = DecisionBatchBuilder().localSteps(transcript: transcript, snapshot: screen, snapshotGeneration: nil) else { return nil }
        guard steps.count == 1, steps[0].origin == .planner, case let .click(.element(id), .left, count) = steps[0].action else { return "\(steps)" }
        return "\(id.rawValue) x\(count)"
    }

    @Test("The only note called so", arguments: [
        ("abre a nota Mercado", "i1 x1"), ("Versailles, abre a nota mercado, por favor", "i1 x1"), ("abre a nota Ideias soltas", "i2 x1"), ("abre a nota das ideias", "i2 x1"),
        ("open the note Mercado", "i1 x1"), ("open the Mercado note please", "i1 x1"), ("open the note called Viagem de julho", "i0 x1"),
    ])
    func aNote(_ said: String, _ expected: String) {
        #expect(pressed(said, on: Self.screen(Self.notes, ["Viagem de julho", "Mercado", "Ideias soltas"])) == expected, "\(said)")
    }

    @Test("A file and a folder, which open with two clicks", arguments: [
        ("abre a pasta Clientes", "i1 x2"), ("abre o arquivo Contrato", "i2 x2"), ("abre o arquivo contrato.pdf", "i2 x2"), ("abre o PDF do contrato", "i2 x2"), ("abre a planilha Gastos", "i3 x2"),
        ("open the Clientes folder", "i1 x2"), ("open the file Contrato.pdf", "i2 x2"), ("open the Gastos spreadsheet", "i3 x2"),
    ])
    func aFile(_ said: String, _ expected: String) {
        let names = ["Fotos da viagem", "Clientes", "Contrato.pdf", "Gastos.xlsx"]
        #expect(pressed(said, on: Self.screen(Self.finder, names, as: .icons)) == expected, "\(said)")
        #expect(pressed(said, on: Self.screen(Self.explorer, names)) == expected, "\(said)")
    }

    @Test func aNoteThatIsAWindowOfItsOwnOpensWithTwo() {
        #expect(pressed("abre a nota Mercado", on: Self.screen(Self.stickyNotes, ["Mercado", "Viagem"])) == "i0 x2")
    }

    @Test("In doubt nothing is pressed", arguments: [
        // Two of them, the kind of another thing, a folder by a part of its name, and none in sight.
        ("abre a nota do mercado", Self.screen(Self.notes, ["Mercado de sábado", "Mercado de domingo"])), ("open the mercado note", Self.screen(Self.notes, ["Mercado", "Mercado"])),
        ("abre o arquivo Mercado", Self.screen(Self.notes, ["Mercado"])), ("abre a nota Clientes", Self.screen(Self.finder, ["Clientes"], as: .icons)),
        ("abre a planilha Contrato", Self.screen(Self.finder, ["Contrato.pdf"], as: .icons)), ("abre a pasta de fotos", Self.screen(Self.finder, ["Fotos da viagem"], as: .icons)),
        ("abre a nota Dentista", Self.screen(Self.notes, ["Mercado", "Viagem"])),
        // The rest of the list may have another one, or this one is out of the window.
        ("abre a nota do mercado", Self.screen(Self.notes, ["Lista do mercado", "Viagem"], isCut: true)),
        ("abre a nota Dentista", Self.screen(Self.notes, (0..<14).map { "Nota \($0) antiga" } + ["Dentista"])),
        // Something is being asked, the name is one that the reading hides, and lists of what is not known.
        ("abre a nota Mercado", Self.screen(Self.notes, ["Mercado", "Viagem"], asks: true)), ("abre o arquivo Contrato", Self.screen(Self.finder, ["Contrato"], as: .fields)),
        ("abre a nota Mercado", Self.screen(Self.unknown, ["Mercado"])), ("abre o arquivo Contrato", Self.screen(Self.mail, ["Contrato"])),
        ("abre a nota Mercado", Self.screen(Self.notes, ["Mercado"], inAPage: true)),
        // The month over its notes, a gallery, where one click only chooses, and a file whose ending is hidden.
        ("abre a nota de novembro", Self.under("Novembro", ["Reunião de novembro", "Mercado"])), ("abre a nota Mercado", Self.screen(Self.notes, ["Mercado", "Viagem"], as: .icons)),
        ("abre o PDF do contrato", Self.screen(Self.explorer, ["Contrato", "Clientes"])), ("abre a planilha Gastos", Self.screen(Self.explorer, ["Gastos"])),
        // More is asked than to open it.
        ("abre a nota Mercado e apaga a primeira linha", Self.screen(Self.notes, ["Mercado"])), ("abre a nota Mercado?", Self.screen(Self.notes, ["Mercado"])),
        ("abre uma nota sobre o mercado", Self.screen(Self.notes, ["Mercado"])), ("abre a última nota", Self.screen(Self.notes, ["Última", "Mercado"])),
    ])
    func inDoubt(_ said: String, _ screen: AccessibilitySnapshot) { #expect(pressed(said, on: screen) == nil, "\(said)") }

    @Test("What was only heard in the room goes on as before, and the name of the assistant is enough")
    func whoCalled() {
        let screen = Self.screen(Self.notes, ["Mercado", "Viagem"])
        #expect(pressed("abre a nota Mercado", .openMicrophone, on: screen) == nil)
        #expect(pressed("Versailles, abre a nota Mercado", .openMicrophone, on: screen) == "i0 x1")
        #expect(pressed("ele disse abre a nota Mercado", on: screen) == nil && pressed("“abre a nota Mercado”", on: screen) == nil)
    }

    @Test("The whole name wins over a part of another one")
    func whole() { #expect(pressed("abre a nota Mercado", on: Self.screen(Self.notes, ["Lista do mercado", "Mercado"])) == "i1 x1") }

    @Test("Of two with the name, the fast model is asked which, and only then the one that reads the screen", arguments: ["abre a nota Mercado", "open the note Mercado"])
    func twoOfThem(_ said: String) async throws {
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))]), decider = FakeDecisionProvider()
        var transcript = RoutingFixtures.transcript(said)
        transcript.origin = .typed
        _ = try await TurnRouterEngine(decisionProvider: decider, generator: generator).route(
            transcript: transcript, snapshot: Self.screen(Self.notes, ["Mercado", "Mercado"]), screenImage: nil, context: RouterSessionContext(sessionOpen: true), speculated: nil)
        #expect(await decider.recordedRequests().count == 1)
    }

    @Test("No model is asked, and no application is looked for", arguments: [
        ("abre a nota Mercado", Self.notes), ("open the folder Mercado", Self.explorer), ("abre a pasta Mercado", Self.finder), ("open the Mercado note", Self.notes),
        ("open the Mercado document", Self.finder), ("open the Mercado folder", Self.explorer), ("open the Mercado file please", Self.explorer),
    ])
    func needsNoModel(_ said: String, _ app: AppRef) async throws {
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))]), decider = FakeDecisionProvider()
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: Installed()), decisionProvider: decider, generator: generator)
        var transcript = RoutingFixtures.transcript(said)
        transcript.origin = .typed
        for (names, isLocal) in [(["Viagem", "Mercado"], true), (["Viagem", "Dentista"], false)] {
            let decision = try await engine.route(transcript: transcript, snapshot: Self.screen(app, names, as: app == Self.finder ? .icons : .lines), screenImage: nil,
                                                  context: RouterSessionContext(sessionOpen: true), speculated: nil)
            let asked = await decider.recordedRequests().count + generator.recordedRequests().count
            if isLocal {
                guard case let .steps(steps, _, route) = decision else { Issue.record("not local"); return }
                #expect(route == .local && steps.count == 1 && asked == 0)
            } else {
                #expect(asked > 0, "\(said)")
            }
        }
    }
}
