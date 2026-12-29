import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

@Suite("A drag from one element to another")
struct DragByReferenceTests {
    private static func element(
        _ id: String, _ role: ElementRole = .row, _ name: String? = nil, _ frame: Rect?, isEnabled: Bool = true, parent: String? = nil, raw: String? = nil
    ) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id), role: role, rawRole: raw ?? "AX\(role.rawValue)", title: name, frame: frame, isEnabled: isEnabled,
            parent: parent.map(ElementID.init(rawValue:)), depth: parent == nil ? 0 : 1)
    }

    private static let note = Rect(x: 100, y: 100, width: 200, height: 20)
    private static let folder = Rect(x: 100, y: 140, width: 200, height: 20)
    private static let elements = [
        element("e1", .row, "contas.txt", note),
        element("e2", .staticText, "contas.txt", note, parent: "e1"),
        element("e3", .row, "Projetos", folder),
        element("e4", .button, "Enviar", Rect(x: 400, y: 100, width: 80, height: 20), isEnabled: false),
        element("e5", .row, "Fotos", nil),
        element("e6", .row, "Vídeos", Rect(x: 100, y: 180, width: 0, height: 0)),
        element("e7", .list, "Arquivos", Rect(x: 100, y: 100, width: 200, height: 400)),
        element("e8", .row, nil, Rect(x: 0, y: 300, width: 900, height: 20)),
        element("e9", .image, "pasta", Rect(x: 4, y: 302, width: 16, height: 16), parent: "e8"),
        element("e10", .staticText, " ", Rect(x: 22, y: 302, width: 4, height: 16), parent: "e8"),
        element("e11", .textField, "Notas antigas", Rect(x: 30, y: 302, width: 90, height: 16), parent: "e8"),
        element("e12", .staticText, "ontem", Rect(x: 400, y: 302, width: 60, height: 16), parent: "e8"),
        element("e13", .other, "Página", Rect(x: 0, y: 0, width: 900, height: 700), raw: "AXWebArea"),
    ]
    /// Half the size of the screen.
    private static let image = PlannerScreenImage(pixelWidth: 700, pixelHeight: 400, frameInPoints: Rect(x: 0, y: 0, width: 1400, height: 800))

    private func parse(_ line: String, image: PlannerScreenImage? = nil) async throws -> [PlannedStep] {
        try await PlannerTestFixtures.collect(StreamingPlanParser(screenImage: image).parse(
            PlannerTestFixtures.throwingGenerationStream([.textDelta(line + "\n")]),
            snapshot: PlannerTestFixtures.snapshot(elements: Self.elements), snapshotGeneration: 3))
    }

    private func ids(_ names: String...) -> [ElementID] { names.map(ElementID.init(rawValue:)) }

    @Test("It goes from the middle of the one to the middle of the other, and the step says which ones they are")
    func bothByReference() async throws {
        for (line, from, to) in [("drag @e1 @e3", Self.note, Self.folder), ("drag @e3 @e1", Self.folder, Self.note)] {
            let step = try #require(PlannerTestFixtures.actions(from: try await parse(line)).first)
            #expect(step.action == .drag(from: from.center, to: to.center))
            #expect(step.provenance == StepProvenance(referencedElementIDs: ids("e1", "e3"), snapshotGeneration: 3))
        }
    }

    @Test("A wide row is taken, and dropped on, by the words in it")
    func wideRow() async throws {
        let words = Rect(x: 30, y: 302, width: 90, height: 16).center
        #expect(PlannerTestFixtures.actions(from: try await parse("drag @e8 @e3")).map(\.action) == [.drag(from: words, to: Self.folder.center)])
        #expect(PlannerTestFixtures.actions(from: try await parse("drag @e1 @e8")).map(\.action) == [.drag(from: Self.note.center, to: words)])
    }

    @Test("One end may be a pixel of the image, and it needs the image")
    func onlyOneByReference() async throws {
        let step = try #require(PlannerTestFixtures.actions(from: try await parse("drag @e1 300,200", image: Self.image)).first)
        #expect(step.action == .drag(from: Self.note.center, to: Point(x: 600, y: 400)))
        #expect(step.provenance?.referencedElementIDs == ids("e1"))
        #expect(PlannerTestFixtures.lineErrors(from: try await parse("drag @e1 300,200")).count == 1)
    }

    @Test("A drag by two points names nothing")
    func byPoints() async throws {
        let step = try #require(PlannerTestFixtures.actions(from: try await parse("drag 10,10 300,200", image: Self.image)).first)
        #expect(step.action == .drag(from: Point(x: 20, y: 20), to: Point(x: 600, y: 400)))
        #expect(step.provenance?.referencedElementIDs == [])
    }

    @Test("What cannot be taken or dropped on goes back to the model with the reason", arguments: [
        ("drag @e1 @e99", "unknown"), ("drag @e4 @e3", "disabled"), ("drag @e1 @e4", "disabled"), ("drag @e1 @e5", "out of view"),
        ("drag @e6 @e3", "out of view"), ("drag @e1 @e7", "whole area"), ("drag @e1 @e13", "whole area"), ("drag @e1 @e1", "another"), ("drag @e1 @e2", "another"),
        ("drag @e1 focused", "another"), ("drag @e1", ""), ("drag @e1 to @e3", ""), ("drag @e1 @e3 @e4", ""), ("drag @e1 pasta", ""),
    ])
    func refused(_ line: String, _ reason: String) async throws {
        let steps = try await parse(line, image: Self.image)
        #expect(PlannerTestFixtures.actions(from: steps).isEmpty)
        let reasons = PlannerTestFixtures.lineErrors(from: steps).map(\.reason)
        #expect(reasons.count == 1 && (reason.isEmpty || reasons[0].contains(reason)), "\(reasons)")
    }

    @Test("What is drawn inside the item is what has to be there still, when the reading has it")
    func whatIsApproved() {
        let snapshot = PlannerTestFixtures.snapshot(elements: Self.elements), row = Self.elements[0], name = Self.elements[1], other = Self.elements[2]
        #expect(DragByReference.approved(row, under: name, in: snapshot) == name)
        #expect(DragByReference.approved(row, under: row, in: snapshot) == row)
        #expect(DragByReference.approved(row, under: other, in: snapshot) == row, "something else is over it: the executor finds that out")
        #expect(DragByReference.approved(row, under: nil, in: snapshot) == row)
        #expect(DragByReference.approved(nil, under: other, in: snapshot) == other)
        #expect(DragByReference.approved(nil, under: nil, in: snapshot) == nil)
    }

    @Test("A password field never answers for what the reading left out of it, by its kind or by what the observer found")
    func secretsDoNotAnswer() {
        let row = Self.elements[0], snapshot = PlannerTestFixtures.snapshot(elements: Self.elements)
        func answers(_ element: ScreenElement, secure: Set<ElementID> = []) -> Bool {
            DragByReference.answers(for: element, on: ObservationUpdate(snapshot: snapshot, generation: 3, metadata: ObservationMetadata(secureElementIDs: secure)))
        }
        #expect(answers(row))
        #expect(!answers(row, secure: Set(ids("e1"))))
        #expect(!answers(Self.element("e1", .textField, "Senha", Self.note, raw: "AXSecureTextField")))
        #expect(!answers(Self.elements[7]), "a row with no name of its own")
    }

    @Test("The fixed text tells the form, and no longer a drag only by points")
    func theGrammarTellsIt() {
        let request = PlannerPromptBuilder().makeRequest(transcript: PlannerTestFixtures.transcript("oi"), snapshot: PlannerTestFixtures.snapshot())
        guard case let .text(system)? = request.messages.first?.content.first else { Issue.record("no fixed text"); return }
        #expect(system.contains("\ndrag TARGET TARGET\n") && !system.contains("drag X,Y"))
    }

    @Test("Window, container, page, and loose text are never named as a drag destination on any system")
    func destinationRejectsAreasPagesAndLooseText() {
        let systems: [(HostSystem, AppRef, String, String, String)] = [
            (.mac, AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1), "Projetos", "Arrastar o item “x” para um destino desconhecido em Finder?", "Drag the item “x” to an unknown destination in Finder?"),
            (.windows, AppRef(bundleID: "explorer.exe", name: "Explorador de Arquivos", pid: 2), "Lixeira", "Arrastar o item “x” para um destino desconhecido no Explorador de Arquivos?", "Drag the item “x” to an unknown destination in File Explorer?"),
            (.linux, AppRef(bundleID: "org.gnome.Nautilus", name: "Arquivos", pid: 3), "Arquivos", "Arrastar o item “x” para um destino desconhecido em Arquivos?", "Drag the item “x” to an unknown destination in Arquivos?"),
        ]
        let drag = Action.drag(from: Point(x: 10, y: 10), to: Point(x: 200, y: 200))
        for (system, app, holderName, expectedPT, expectedEN) in systems {
            let page = ScreenElement(id: ElementID(rawValue: "p"), role: .other, rawRole: "AXWebArea", title: "Inbox - Gmail", frame: Self.folder, app: app)
            let rejected: [ScreenElement] = [
                ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", title: "Inbox - Gmail", frame: Self.folder, app: app),
                ScreenElement(id: ElementID(rawValue: "l"), role: .list, rawRole: "AXList", title: "Lista", frame: Self.folder, app: app),
                ScreenElement(id: ElementID(rawValue: "s"), role: .scrollArea, rawRole: "AXScrollArea", title: "Área", frame: Self.folder, app: app),
                ScreenElement(id: ElementID(rawValue: "g"), role: .group, rawRole: "AXGroup", title: "Grupo", frame: Self.folder, app: app),
                page,
                ScreenElement(id: ElementID(rawValue: "t"), role: .staticText, rawRole: "AXStaticText", title: "Um parágrafo da página", frame: Self.folder, parent: page.id, depth: 1, app: app),
                ScreenElement(id: ElementID(rawValue: "pa"), role: .other, rawRole: "AXParagraph", title: "Parágrafo solto", frame: Self.folder, parent: page.id, depth: 1, app: app),
                ScreenElement(id: ElementID(rawValue: "pl"), role: .other, rawRole: "paragraph", title: "Parágrafo Linux", frame: Self.folder, parent: page.id, depth: 1, app: app),
            ]
            let snapshot = AccessibilitySnapshot(app: app, elements: rejected, capturedAt: Date())
            for bad in rejected {
                let got = DragByReference.destination(approved: bad, named: bad, in: snapshot)
                #expect(got == nil, "\(system) \(bad.rawRole) \(bad.role): got \(String(describing: got))")
                let source = ScreenElement(id: ElementID(rawValue: "src"), role: .row, rawRole: "AXRow", label: "x", app: app)
                var context = SafetyContext(
                    target: TargetContext(app: app, windowTitle: nil, url: nil, element: source, isSecureTextField: false),
                    now: Date(timeIntervalSince1970: 1)
                )
                context.target.surroundings.dragDestination = got
                #expect(ConfirmationQuestion.text(for: drag, context: context, preferredLanguages: ["pt-BR"], on: system) == expectedPT)
                #expect(ConfirmationQuestion.text(for: drag, context: context, preferredLanguages: ["en-US"], on: system) == expectedEN)
            }
            // A text child inside a row resolves to the row holder.
            let row = ScreenElement(id: ElementID(rawValue: "r"), role: .row, rawRole: "AXRow", title: holderName, frame: Self.folder, app: app)
            let label = ScreenElement(id: ElementID(rawValue: "lbl"), role: .staticText, rawRole: "AXStaticText", title: holderName, frame: Self.folder, parent: row.id, depth: 1, app: app)
            let rowSnapshot = AccessibilitySnapshot(app: app, elements: [row, label], capturedAt: Date())
            #expect(DragByReference.destination(approved: label, named: nil, in: rowSnapshot)?.id == row.id)
            #expect(DragByReference.destination(approved: label, named: row, in: rowSnapshot)?.id == row.id)
            // Named button, tab, row, cell, image stay accepted.
            for role in [ElementRole.button, .tab, .row, .cell, .image] {
                let target = ScreenElement(id: ElementID(rawValue: "ok-\(role.rawValue)"), role: role, rawRole: "AX\(role.rawValue)", title: holderName, frame: Self.folder, app: app)
                let okSnapshot = AccessibilitySnapshot(app: app, elements: [target], capturedAt: Date())
                #expect(DragByReference.destination(approved: target, named: target, in: okSnapshot)?.id == target.id)
            }
        }
    }

    @Test("Returning nil for rejected drag destinations never refuses or asks differently in SafetyStepGate")
    func nilDragDestinationPreservesSafetyDecision() async {
        let systems: [(HostSystem, AppRef)] = [
            (.mac, AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1)),
            (.windows, AppRef(bundleID: "explorer.exe", name: "Explorador de Arquivos", pid: 2)),
            (.linux, AppRef(bundleID: "org.gnome.Nautilus", name: "Arquivos", pid: 3)),
        ]
        let drag = ActionStep(
            id: UUID(), action: .drag(from: Point(x: 10, y: 10), to: Point(x: 200, y: 200)), origin: .planner)
        for (system, app) in systems {
            let source = ScreenElement(id: ElementID(rawValue: "src"), role: .row, rawRole: "AXRow", label: "x", frame: Rect(x: 0, y: 0, width: 40, height: 20), app: app)
            let page = ScreenElement(id: ElementID(rawValue: "p"), role: .other, rawRole: "AXWebArea", title: "Inbox - Gmail", frame: Self.folder, app: app)
            let rejected: [ScreenElement] = [
                ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", title: "Inbox - Gmail", frame: Self.folder, app: app),
                ScreenElement(id: ElementID(rawValue: "l"), role: .list, rawRole: "AXList", title: "Lista", frame: Self.folder, app: app),
                ScreenElement(id: ElementID(rawValue: "s"), role: .scrollArea, rawRole: "AXScrollArea", title: "Área", frame: Self.folder, app: app),
                page,
                ScreenElement(id: ElementID(rawValue: "t"), role: .staticText, rawRole: "AXStaticText", title: "Um parágrafo da página", frame: Self.folder, parent: page.id, depth: 1, app: app),
                ScreenElement(id: ElementID(rawValue: "pa"), role: .other, rawRole: "AXParagraph", title: "Parágrafo solto", frame: Self.folder, parent: page.id, depth: 1, app: app),
                ScreenElement(id: ElementID(rawValue: "pl"), role: .other, rawRole: "paragraph", title: "Parágrafo Linux", frame: Self.folder, parent: page.id, depth: 1, app: app),
            ]
            let snapshot = AccessibilitySnapshot(app: app, elements: [source] + rejected, capturedAt: Date())
            let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(), system: system)
            for bad in rejected {
                var withBad = StepGateContext(
                    snapshot: snapshot, focusedApp: app, now: Date(timeIntervalSince1970: 1),
                    resolvedElement: source, userRequestText: "arrasta x para lá")
                withBad.dragDestination = bad
                var withNil = withBad
                withNil.dragDestination = DragByReference.destination(approved: bad, named: bad, in: snapshot)
                #expect(withNil.dragDestination == nil)
                let before = await gate.evaluate(step: drag, context: withBad)
                let after = await gate.evaluate(step: drag, context: withNil)
                switch (before, after) {
                case (.allow, .allow), (.block, .block):
                    break
                case let (.confirm(oldRequest, oldEval, oldVoice, oldTerms), .confirm(newRequest, newEval, newVoice, newTerms)):
                    #expect(oldRequest.risk == newRequest.risk)
                    #expect(oldEval?.verdict == newEval?.verdict)
                    #expect(oldEval?.risk == newEval?.risk)
                    #expect(oldEval?.reasons == newEval?.reasons)
                    #expect(oldEval?.requiresPhysicalConfirmation == newEval?.requiresPhysicalConfirmation)
                    #expect(oldEval?.voiceConfirmationAllowed == newEval?.voiceConfirmationAllowed)
                    #expect(oldEval?.sessionRememberAllowed == newEval?.sessionRememberAllowed)
                    #expect(oldVoice == newVoice)
                    #expect(oldTerms == newTerms)
                    #expect(newRequest.onScreen.contains("destino desconhecido") || newRequest.onScreen.contains("destino que não consegui ler")
                            || newRequest.onScreen.contains("unknown destination") || newRequest.onScreen.contains("destination I couldn't read"),
                            "\(system) \(bad.rawRole): \(newRequest.onScreen)")
                default:
                    Issue.record("\(system) \(bad.rawRole): decision changed from \(before) to \(after)")
                }
            }
        }
    }
}
