import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("Multi-step openings, full screen, and setValue read back end without a last round", .timeLimit(.minutes(5)))
struct SeenDoneSequenceTests {
    private static let mail = LoopTestFixtures.sampleApp
    private static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 73)
    private static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 74)
    private static let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 76)
    private static let settingsApp = AppRef(bundleID: "com.apple.systempreferences", name: "Ajustes", pid: 78)

    private static let apps = [notes, safari, chrome, settingsApp]

    private static var catalog: InstalledAppsCatalog {
        InstalledAppsCatalog(initialApps: apps.map { app in
            let alts: [String] = switch app.name {
            case "Notas": ["Notes"]
            case "Ajustes": ["System Settings", "Configurações"]
            default: []
            }
            return InstalledApp(displayName: app.name, bundleID: app.bundleID ?? "", path: "/Applications/\(app.name).app", alternateNames: alts)
        })
    }

    private func run(
        _ request: String,
        answers: [String],
        settings: Set<SystemSettingKind> = Set(SystemSettingKind.allCases),
        fails: @escaping @Sendable (Action) -> Bool = { _ in false },
        show: @escaping @Sendable (AppRef, [Action]) -> AccessibilitySnapshot
    ) async -> MacInFront.Run {
        let front = Box(Self.mail)
        let done = Box([Action]())
        let look: @Sendable (Int) -> ObservationUpdate = { index in
            let screen = show(front.value, done.value)
            return ObservationUpdate(snapshot: screen, elementsInvalidated: true, generation: UInt64(index + 2),
                                     metadata: ObservationMetadata(focusedApp: screen.app))
        }
        let observer = FakeObserver(snapshot: look(0).snapshot, reobserveHandler: { _, index in look(index) })
        let executor = FakeStepExecutor(customHandler: { step in
            if fails(step.action) {
                return ActionExecutionResult(step: step, outcome: .failed(reason: "failed"), duration: .zero)
            }
            var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            switch step.action {
            case let .openApplication(name):
                result.openedApplication = Self.apps.first {
                    $0.name.caseInsensitiveCompare(name) == .orderedSame
                        || (name.caseInsensitiveCompare("Chrome") == .orderedSame && $0.bundleID == Self.chrome.bundleID)
                }
                front.value = result.openedApplication ?? front.value
            case .openURL:
                front.value = front.value == Self.chrome ? Self.chrome : Self.safari
            default: break
            }
            done.value.append(step.action)
            if case .typeText = step.action, var field = look(0).snapshot.elements.first(where: \.isFocused) {
                field.id = ElementID(rawValue: "pin-1")
                result.writtenField = field
            }
            return result
        })
        let scripted = ScriptedAnswers(answers)
        let overlay = LoopFakeOverlay()
        let log = RetestLogLines()
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: Self.catalog, system: .mac),
            generator: scripted,
            planParser: StreamingPlanParser(configuration: StreamingPlanParserConfiguration(namesAhead: false)),
            plannerSpeculationEnabled: false,
            settings: settings
        )
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
                gate: FakeStepGate(),
                executor: executor,
                observer: observer,
                voice: FakeVoiceIO(),
                overlay: overlay,
                journal: ActionJournal(),
                eventBus: EventBus(),
                userActivity: activity,
                diagnostics: log.append
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20), reopenListeningOnAsk: false),
            applicationResolver: Self.catalog,
            system: .mac
        )
        await coordinator.runTurn(transcript: LoopTestFixtures.asked(request))
        await coordinator.stop()
        let steps = await executor.executedSteps.map(\.action)
        return MacInFront.Run(
            verbs: steps.map(LoopDiagnostics.verb),
            typed: steps.compactMap { if case let .typeText(t, _) = $0 { t } else { nil } },
            calls: scripted.calls,
            errors: await overlay.states.filter { $0.0 == .error }.compactMap(\.1),
            log: log.lines
        )
    }

    private static func browserScreen(_ app: AppRef, _ done: [Action], url: String = "https://example.com/") -> AccessibilitySnapshot {
        let openedTab = done.contains { if case let .press(combo) = $0 { combo.key == "t" } else { false } }
        let openedURL = done.contains { if case .openURL = $0 { true } else { false } }
        var elements = [MacInFront.element("e1", .group, "AXWebArea", nil, at: Rect(x: 0, y: 80, width: 1200, height: 800), app: app)]
        if openedTab { elements.append(MacInFront.element("e2", .tab, "AXTab", openedURL ? "Example" : "Nova guia", app: app)) }
        if openedURL {
            elements.append(MacInFront.element("e3", .staticText, "AXStaticText", "Example Domain", app: app))
            var snap = MacInFront.screen(app, "Example", elements)
            snap.pageFingerprint = URL(string: url).map(PageAddress.fingerprint(of:))
            return snap
        }
        return MacInFront.screen(app, openedTab ? "Nova guia" : app.name, elements)
    }

    // MARK: Opening -> new tab -> URL

    @Test("Three parts opening a browser, a new tab, and a URL end without a last round", arguments: [
        ("abre o Safari, abre uma aba nova e abre o example.com", false),
        ("abre o Chrome, abre uma aba nova e abre o example.com", true),
    ])
    func threePartTabAndURL(_ request: String, _ isChrome: Bool) async {
        let browser = isChrome ? Self.chrome : Self.safari
        let run = await run(request, answers: ["open-url https://example.com", "done"]) { app, done in
            app == browser ? Self.browserScreen(app, done) : MacInFront.editor(app, done)
        }
        #expect(run.calls == 1, "\(request): \(run.verbs) \(run.log)")
        #expect(run.errors.isEmpty)
        #expect(run.log.contains { $0.contains("every part of the request was seen done") })
    }

    @Test("Three parts opening a browser, a new tab, and a URL ask the model when another browser opens or the tab fails",
          arguments: ["wrong-browser", "tab-failed"])
    func threePartTabFalseCases(_ what: String) async {
        let run = await run(
            "abre o Safari, abre uma aba nova e abre o example.com",
            answers: ["open-url https://example.com", "done"],
            fails: { what == "tab-failed" && LoopDiagnostics.verb(of: $0) == "press" }
        ) { app, done in
            let openedURL = done.contains { if case .openURL = $0 { true } else { false } }
            if what == "wrong-browser", openedURL {
                return Self.browserScreen(Self.chrome, done)
            }
            return app == Self.safari ? Self.browserScreen(app, done) : MacInFront.editor(app, done)
        }
        #expect(!run.log.contains { $0.contains("every part of the request was seen done") }, "\(what): \(run.log)")
    }

    // MARK: Opening -> new note -> text (direct SeenDone check)

    @Test("Three parts opening Notes, creating a new note, and writing text finish only when the new note is confirmed")
    func threePartNoteWriteSeenDone() throws {
        let engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: Self.catalog, system: .mac),
            generator: ScriptedAnswers([]),
            planParser: StreamingPlanParser(configuration: StreamingPlanParserConfiguration(namesAhead: false)),
            plannerSpeculationEnabled: false,
            settings: Set(SystemSettingKind.allCases)
        )
        let parts = try #require(engine.seenDone(LoopTestFixtures.asked("abre as Notas, cria uma nota e escreve comprar leite")))
        let before = MacInFront.editor(Self.notes, [])
        let after = MacInFront.editor(Self.notes, [.typeText(text: "comprar leite", into: nil)])
        let worked = [RepeatedStepGuard.Worked(action: .typeText(text: "comprar leite", into: .element(ElementID(rawValue: "e2"))),
                                               scene: StepScene(), changedScreen: true, round: 0, byModel: true)]
        let local: [Action] = [.openApplication(name: "Notas"), .press(try KeyCombo(key: "n", modifiers: [.command]))]
        var field = after.elements[1]
        field.id = ElementID(rawValue: "pin-1")

        #expect(parts.isDone(.init(local: local, worked: worked, written: field, opened: Self.notes,
                                   newItem: Self.notes, before: before, now: after)))
        // Missing new-item confirmation
        #expect(!parts.isDone(.init(local: local, worked: worked, written: field, opened: Self.notes,
                                    newItem: nil, before: before, now: after)))
        // Middle shortcut missing
        #expect(!parts.isDone(.init(local: [.openApplication(name: "Notas")], worked: worked, written: field, opened: Self.notes,
                                    newItem: Self.notes, before: before, now: after)))
        // Written in a single-line title field
        var titleField = field
        titleField.role = .textField
        titleField.rawRole = "AXTextField"
        #expect(!parts.isDone(.init(local: local, worked: worked, written: titleField, opened: Self.notes,
                                    newItem: Self.notes, before: before, now: after)))
        // Wrong app in front
        let wrongApp = MacInFront.editor(Self.chrome, [.typeText(text: "comprar leite", into: nil)])
        #expect(!parts.isDone(.init(local: local, worked: worked, written: field, opened: Self.notes,
                                    newItem: Self.notes, before: before, now: wrongApp)))
        // Dialog open
        var dialog = after
        dialog.elements += [MacInFront.element("e8", .other, "AXSheet", nil, app: Self.notes),
                            MacInFront.element("e9", .button, "AXButton", "Salvar", app: Self.notes, in: "e8")]
        #expect(!parts.isDone(.init(local: local, worked: worked, written: field, opened: Self.notes,
                                    newItem: Self.notes, before: before, now: dialog)))
        // Loading
        var loading = after
        loading.elements.append(MacInFront.element("e8", .staticText, "AXStaticText", "Carregando…", app: Self.notes))
        #expect(!parts.isDone(.init(local: local, worked: worked, written: field, opened: Self.notes,
                                    newItem: Self.notes, before: before, now: loading)))
    }

    // MARK: URL -> full screen

    @Test("Opening a page and entering full screen ends without a last round", arguments: [
        "click @e3",
        "press f",
    ])
    func urlThenFullScreen(_ answer: String) async {
        let run = await run("abre o example.com e coloca em tela cheia", answers: [answer, "done"]) { _, done in
            let toggled = done.contains { action in
                if AfterStep.isClick(action) { return true }
                if case let .press(combo) = action { return combo.key == "f" }
                return false
            }
            var web = MacInFront.element("e1", .group, "AXWebArea", nil, at: Rect(x: 0, y: 80, width: 1200, height: 800), app: Self.safari)
            web.isFocused = true
            let button = MacInFront.element("e3", .button, "AXButton", toggled ? "Sair da tela cheia" : "Tela cheia",
                                            at: Rect(x: 500, y: 500, width: 40, height: 40), app: Self.safari)
            var snap = MacInFront.screen(Self.safari, "Video", [web, button])
            snap.pageFingerprint = URL(string: "https://example.com/").map(PageAddress.fingerprint(of:))
            return snap
        }
        #expect(run.calls == 1, "\(answer): \(run.verbs) \(run.log)")
        #expect(run.errors.isEmpty)
        #expect(run.log.contains { $0.contains("every part of the request was seen done") })
    }

    @Test("Full screen that stayed off, opened a dialog, is still loading, changed apps, or lost its button asks the model",
          arguments: ["still-enter", "dialog", "loading", "wrong-app", "no-toggle"])
    func urlThenFullScreenFalseCases(_ what: String) async {
        let run = await run("abre o example.com e coloca em tela cheia", answers: ["click @e3", "done"]) { _, done in
            let clicked = done.contains { AfterStep.isClick($0) }
            let app = what == "wrong-app" && clicked ? Self.chrome : Self.safari
            let web = MacInFront.element("e1", .group, "AXWebArea", nil, at: Rect(x: 0, y: 80, width: 1200, height: 800), app: app)
            let label = (!clicked || what == "still-enter") ? "Tela cheia" : "Sair da tela cheia"
            var elements = [web]
            if !(what == "no-toggle" && clicked) {
                elements.append(MacInFront.element("e3", .button, "AXButton", label, at: Rect(x: 500, y: 500, width: 40, height: 40), app: app))
            }
            if what == "dialog", clicked {
                elements += [MacInFront.element("e4", .other, "AXSheet", nil, app: app),
                             MacInFront.element("e5", .button, "AXButton", "Permitir", app: app, in: "e4")]
            }
            if what == "loading", clicked {
                elements.append(MacInFront.element("e4", .staticText, "AXStaticText", "Carregando…", app: app))
            }
            var snap = MacInFront.screen(app, "Video", elements)
            snap.pageFingerprint = URL(string: "https://example.com/").map(PageAddress.fingerprint(of:))
            return snap
        }
        #expect(run.calls == 2, "\(what): \(run.log)")
        #expect(!run.log.contains { $0.contains("every part of the request was seen done") })
    }

    // MARK: Opening -> slider / checkbox setValue read back

    @Test("Setting a slider or checkbox via setValue or click read back from screen ends without a last round", arguments: [
        ("abre os Ajustes e coloca o brilho em 80", "set-value @e2 \"80\""),
        ("abre os Ajustes e ativa o modo escuro", "set-value @e4 \"1\""),
        ("abre os Ajustes e ativa o modo escuro", "click @e4"),
    ])
    func openingThenSettingReadBack(_ request: String, _ answer: String) async {
        let run = await run(request, answers: [answer, "done"], settings: []) { app, done in
            guard app == Self.settingsApp else { return MacInFront.editor(app, done) }
            let bright = done.compactMap { if case let .setValue(id, v) = $0, id.rawValue == "e2" { v } else { nil } }.last ?? "50"
            let dark = done.contains { action in
                if case let .setValue(id, v) = action, id.rawValue == "e4" { return v == "1" }
                return AfterStep.isClick(action)
            }
            var s1 = MacInFront.element("e2", .slider, "AXSlider", "Brilho", app: app); s1.value = bright
            var s2 = MacInFront.element("e3", .slider, "AXSlider", "Volume", app: app); s2.value = "20"
            var c1 = MacInFront.element("e4", .checkbox, "AXCheckBox", "Modo escuro", app: app); c1.value = dark ? "1" : "0"; c1.isSelected = dark
            return MacInFront.screen(app, "Ajustes", [s1, s2, c1])
        }
        #expect(run.calls == 1, "\(request) / \(answer): \(run.verbs) \(run.log)")
        #expect(run.errors.isEmpty)
        #expect(run.log.contains { $0.contains("every part of the request was seen done") })
    }

    @Test("Slider setValue that stayed unchanged, landed wrong, changed another slider, opened a dialog, loaded, changed app, or was ambiguous asks the model",
          arguments: ["unchanged", "wrong-value", "wrong-slider", "dialog", "loading", "wrong-app", "ambiguous"])
    func openingThenSliderFalseCases(_ what: String) async {
        let run = await run("abre os Ajustes e coloca o brilho em 80", answers: ["set-value @e2 \"80\"", "done"], settings: []) { app, done in
            guard app == Self.settingsApp else { return MacInFront.editor(app, done) }
            let acted = done.contains { if case .setValue = $0 { true } else { false } }
            let shownApp = what == "wrong-app" && acted ? Self.chrome : app
            let bright = (acted && !["unchanged", "wrong-value", "wrong-slider"].contains(what)) ? "80" : (what == "wrong-value" && acted ? "60" : "50")
            let volume = what == "wrong-slider" && acted ? "80" : "20"
            var s1 = MacInFront.element("e2", .slider, "AXSlider", "Brilho", app: shownApp); s1.value = bright
            var s2 = MacInFront.element("e3", .slider, "AXSlider", what == "ambiguous" ? "Brilho" : "Volume", app: shownApp); s2.value = volume
            var elements = [s1, s2]
            if what == "dialog", acted {
                elements += [MacInFront.element("e8", .other, "AXSheet", nil, app: shownApp),
                             MacInFront.element("e9", .button, "AXButton", "Confirmar", app: shownApp, in: "e8")]
            }
            if what == "loading", acted {
                elements.append(MacInFront.element("e8", .staticText, "AXStaticText", "Carregando…", app: shownApp))
            }
            return MacInFront.screen(shownApp, "Ajustes", elements)
        }
        #expect(run.calls == 2, "\(what): \(run.log)")
        #expect(!run.log.contains { $0.contains("every part of the request was seen done") })
    }
}
