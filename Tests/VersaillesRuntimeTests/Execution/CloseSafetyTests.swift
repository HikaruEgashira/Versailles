import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

@Suite("Close and TurnProgram safety across macOS, Windows and Linux")
struct CloseSafetyTests {
    private static func apps(for system: HostSystem) -> (browser: AppRef, mail: AppRef, files: AppRef, terminal: AppRef) {
        switch system {
        case .mac:
            (
                AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 10),
                AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 11),
                AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 12),
                AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 13)
            )
        case .windows:
            (
                AppRef(bundleID: #"c:\program files\google\chrome\application\chrome.exe"#, name: "Chrome", pid: 10),
                AppRef(bundleID: #"c:\program files\outlook\olk.exe"#, name: "Outlook", pid: 11),
                AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "File Explorer", pid: 12),
                AppRef(bundleID: #"c:\windows\system32\wt.exe"#, name: "Terminal", pid: 13)
            )
        case .linux:
            (
                AppRef(bundleID: "google-chrome", name: "Chrome", pid: 10),
                AppRef(bundleID: "org.gnome.Evolution", name: "Evolution", pid: 11),
                AppRef(bundleID: "org.gnome.Nautilus", name: "Files", pid: 12),
                AppRef(bundleID: "org.gnome.Ptyxis", name: "Terminal", pid: 13)
            )
        }
    }

    private static func element(
        _ role: ElementRole,
        rawRole: String? = nil,
        title: String? = nil,
        label: String? = nil,
        in app: AppRef
    ) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: "e1"), role: role, rawRole: rawRole ?? "AX\(role.rawValue.prefix(1).uppercased())\(role.rawValue.dropFirst())",
            title: title, label: label,
            frame: Rect(x: 10, y: 10, width: 80, height: 30), isEnabled: true, actions: ["AXPress"], app: app
        )
    }

    @Test("Opening an address, a folder, a tab/window/document shortcut, or clicking an item forgets the program",
          arguments: HostSystem.allCases)
    func openingInsideForgetsProgram(_ system: HostSystem) throws {
        let (browser, mail, files, terminal) = Self.apps(for: system)

        var urlTurn = TurnProgram()
        urlTurn.record(.openURL(URL(string: "https://youtube.com")!), resultApp: nil, front: browser, element: nil, system: system)
        #expect(urlTurn.single == nil, "\(system) openURL")

        var appThenURL = TurnProgram()
        appThenURL.record(.openApplication(name: browser.name), resultApp: browser, front: terminal, element: nil, system: system)
        appThenURL.record(.openURL(URL(string: "https://youtube.com")!), resultApp: nil, front: browser, element: nil, system: system)
        #expect(appThenURL.single == nil, "\(system) open app then URL")

        let shortcuts = system == .mac
            ? ["cmd+t", "cmd+n", "cmd+o", "cmd+shift+t", "cmd+shift+n"]
            : ["ctrl+t", "ctrl+n", "ctrl+o", "ctrl+shift+t", "ctrl+shift+n", "cmd+t", "cmd+n", "cmd+o"]
        for line in shortcuts {
            var turn = TurnProgram()
            turn.record(try #require(Action(line: "press \(line)", on: system)), resultApp: nil, front: browser, element: nil, system: system)
            #expect(turn.single == nil, "\(system) \(line)")
        }

        var openFile = TurnProgram()
        let fileRow = Self.element(.row, in: files)
        let openFileAction = system == .mac ? "press cmd+down" : "press return"
        openFile.record(try #require(Action(line: openFileAction, on: system)), resultApp: nil, front: files, element: fileRow, system: system)
        #expect(openFile.single == nil, "\(system) open file in file manager")

        for role in [ElementRole.link, .row, .cell, .tab, .menuItem, .menu] {
            var clickTurn = TurnProgram()
            let target = Self.element(role, in: mail)
            clickTurn.record(.click(target: .element(target.id), button: .left, count: 1), resultApp: nil, front: mail, element: target, system: system)
            #expect(clickTurn.single == nil, "\(system) click \(role)")

            var pressTurn = TurnProgram()
            pressTurn.record(.performElementAction(target.id, name: "AXPress"), resultApp: nil, front: mail, element: target, system: system)
            #expect(pressTurn.single == nil, "\(system) performElementAction \(role)")
        }

        var unknownClick = TurnProgram()
        unknownClick.record(.click(target: .point(Point(x: 20, y: 20)), button: .left, count: 1), resultApp: nil, front: mail, element: nil, system: system)
        #expect(unknownClick.single == nil, "\(system) click without element")

        var dockClick = TurnProgram()
        let dockItem = Self.element(.button, rawRole: "AXDockItem", in: files)
        dockClick.record(.click(target: .element(dockItem.id), button: .left, count: 1), resultApp: nil, front: files, element: dockItem, system: system)
        #expect(dockClick.single == nil, "\(system) dock item click")
    }

    @Test("Clicking an ordinary button or pressing Enter in a text field still keeps the program", arguments: HostSystem.allCases)
    func ordinaryButtonAndEnterKeepProgram(_ system: HostSystem) throws {
        let (_, _, _, terminal) = Self.apps(for: system)
        let button = Self.element(.button, title: "OK", in: terminal)
        var clickTurn = TurnProgram()
        clickTurn.record(.click(target: .element(button.id), button: .left, count: 1), resultApp: nil, front: terminal, element: button, system: system)
        #expect(clickTurn.single == terminal, "\(system) ordinary button click")

        let field = Self.element(.textField, in: terminal)
        var enterTurn = TurnProgram()
        enterTurn.record(try #require(Action(line: "press return", on: system)), resultApp: nil, front: terminal, element: field, system: system)
        #expect(enterTurn.single == terminal, "\(system) Enter in field")
    }

    @Test("Double clicks, popup buttons, unnamed elements and opening/creating buttons or images forget the program",
          arguments: HostSystem.allCases)
    func clickOpeningButtonsAndUnnamedForgetsProgram(_ system: HostSystem) {
        let (_, mail, _, _) = Self.apps(for: system)

        let ok = Self.element(.button, title: "OK", in: mail)
        var doubleClick = TurnProgram()
        doubleClick.record(.click(target: .element(ok.id), button: .left, count: 2), resultApp: nil, front: mail, element: ok, system: system)
        #expect(doubleClick.single == nil, "\(system) double click must forget")

        let popup = Self.element(.popUpButton, title: "Filtro", in: mail)
        var popupClick = TurnProgram()
        popupClick.record(.click(target: .element(popup.id), button: .left, count: 1), resultApp: nil, front: mail, element: popup, system: system)
        #expect(popupClick.single == nil, "\(system) popUpButton must forget")

        for unnamed in [
            Self.element(.button, in: mail),
            Self.element(.image, in: mail),
            Self.element(.button, title: "   ", in: mail),
        ] {
            var turn = TurnProgram()
            turn.record(.click(target: .element(unnamed.id), button: .left, count: 1), resultApp: nil, front: mail, element: unnamed, system: system)
            #expect(turn.single == nil, "\(system) unnamed \(unnamed.role) must forget")
        }

        let openingNames = [
            "Novo documento", "Nova nota", "Abrir", "ÁBRIR", "Criar", "Adicionar", "Escrever",
            "Compor", "Ver mais", "New", "Open", "Create", "Add", "Compose", "View",
        ]
        for role in [ElementRole.button, .image] {
            for name in openingNames {
                let target = Self.element(role, title: name, in: mail)
                var turn = TurnProgram()
                turn.record(.click(target: .element(target.id), button: .left, count: 1), resultApp: nil, front: mail, element: target, system: system)
                #expect(turn.single == nil, "\(system) \(role) '\(name)' must forget")
            }
        }

        let newDoc = Self.element(.button, title: "Novo documento", in: mail)
        var performNew = TurnProgram()
        performNew.record(.performElementAction(newDoc.id, name: "AXPress"), resultApp: nil, front: mail, element: newDoc, system: system)
        #expect(performNew.single == nil, "\(system) performElementAction on 'Novo documento' must forget")

        for name in ["Salvar", "Enviar", "OK", "Renovar", "Reabrir", "Review"] {
            let target = Self.element(.button, title: name, in: mail)
            var turn = TurnProgram()
            turn.record(.click(target: .element(target.id), button: .left, count: 1), resultApp: nil, front: mail, element: target, system: system)
            #expect(turn.single == mail, "\(system) ordinary button '\(name)' must keep mail")
        }
    }

    @Test("TurnRouterEngine builds its default plan parser for fastPath.system instead of HostSystem.current",
          arguments: HostSystem.allCases.filter { $0 != .current })
    func routerPassesSessionSystemToPlanParser(_ other: HostSystem) async throws {
        let (_, _, _, terminal) = Self.apps(for: other)
        let resolver = DefaultBrowserApplicationResolver(
            base: InstalledAppsCatalog(initialApps: [InstalledApp(displayName: terminal.name, bundleID: terminal.bundleID ?? terminal.name, path: "/apps/t")]),
            defaultBrowser: { nil },
            isRunning: { _ in true }
        )
        let snapshot = AccessibilitySnapshot(app: terminal, elements: [], capturedAt: Date())
        let cases: [(plan: String, expected: String)] = switch other {
        case .mac: [("press ctrl+fn+left\ndone\n", "press ctrl+fn+left")]
        case .windows: [("press ctrl+fn+left\ndone\n", "press window-left"), ("press quit-app\ndone\n", "press quit-app")]
        case .linux: [("press quit-app\ndone\n", "press quit-app")]
        }
        for (plan, expected) in cases {
            let engine = TurnRouterEngine(
                fastPath: FastPathEngine(appResolver: resolver, system: other),
                generator: FakeGeneratorProvider(events: [.textDelta(plan)]),
                plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: other == .windows, isLinux: other == .linux)),
                plannerSpeculationEnabled: false
            )
            let decision = try await engine.route(
                transcript: RoutingFixtures.transcript("Agora põe ali."),
                snapshot: snapshot,
                screenImage: nil,
                context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 1),
                speculated: nil
            )
            guard case let .planned(stream, _) = decision else {
                Issue.record("\(other) expected planned stream, got \(decision)")
                continue
            }
            var lines: [String] = []
            for try await planned in stream {
                if case let .action(step) = planned { lines.append(try step.action.line(on: other)) }
            }
            #expect(lines == [expected], "\(other) plan '\(plan.replacingOccurrences(of: "\n", with: "\\n"))' produced \(lines)")
        }
    }

    @Test("Fast close without openApplication keeps expectedApplication and refuses when focus changed before execution",
          arguments: HostSystem.allCases)
    func focusChangeAfterDecisionRefusesClose(_ system: HostSystem) async throws {
        let (browser, _, _, terminal) = Self.apps(for: system)
        let installed = [browser, terminal].map {
            InstalledApp(displayName: $0.name, bundleID: $0.bundleID ?? $0.name, path: "/apps/\($0.name)")
        }
        let resolver = DefaultBrowserApplicationResolver(
            base: InstalledAppsCatalog(initialApps: installed),
            defaultBrowser: { nil },
            isRunning: { _ in true }
        )
        let frontSnapshot = AccessibilitySnapshot(app: terminal, elements: [], capturedAt: Date())
        let otherSnapshot = AccessibilitySnapshot(app: browser, elements: [], capturedAt: Date())
        let engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: resolver, system: system),
            generator: FakeGeneratorProvider(events: [.textDelta("done\n")])
        )
        let decision = try await engine.route(
            transcript: RoutingFixtures.transcript("fecha o Terminal"),
            snapshot: frontSnapshot,
            screenImage: nil,
            context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 1),
            speculated: nil
        )
        guard case let .steps(steps, _, .local) = decision, let step = steps.first else {
            Issue.record("\(system) expected single local close step, got \(decision)")
            return
        }
        #expect(steps.count == 1)
        #expect(step.expectedApplication == terminal, "\(system) step must remember Terminal as expectedApplication")

        // Focus moves to the browser between decision and execution: nothing may be executed.
        let observer = FakeObserver(snapshot: otherSnapshot)
        let executor = FakeStepExecutor()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in .local(steps: [step]) },
                gate: FakeStepGate(),
                executor: executor,
                observer: observer,
                voice: FakeVoiceIO(),
                overlay: LoopFakeOverlay(),
                journal: ActionJournal(),
                eventBus: EventBus()
            ),
            applicationResolver: resolver,
            system: system
        )
        await coordinator.runTurn(transcript: RoutingFixtures.transcript("fecha o Terminal"))
        await coordinator.stop()
        #expect(await executor.executedSteps.isEmpty, "\(system) must not close the browser after focus changed")
    }

    @Test("After opening a URL or creating a new item, \"fecha ele\" is not kept locally and goes to the model",
          arguments: HostSystem.allCases)
    func afterOpeningInsideCloseItGoesToModel(_ system: HostSystem) async throws {
        let (browser, _, _, _) = Self.apps(for: system)
        let installed = [InstalledApp(displayName: browser.name, bundleID: browser.bundleID ?? browser.name, path: "/apps/\(browser.name)")]
        let resolver = DefaultBrowserApplicationResolver(
            base: InstalledAppsCatalog(initialApps: installed),
            defaultBrowser: { nil },
            isRunning: { _ in true }
        )
        let snapshot = AccessibilitySnapshot(app: browser, elements: [], capturedAt: Date())
        let firstActions: [Action] = [
            .openURL(URL(string: "https://youtube.com")!),
            try #require(Action(line: system == .mac ? "press cmd+n" : "press ctrl+n", on: system)),
            try #require(Action(line: system == .mac ? "press cmd+t" : "press ctrl+t", on: system)),
        ]
        for action in firstActions {
            let recent = RecentRequest()
            let observer = FakeObserver(snapshot: snapshot)
            let executor = FakeStepExecutor()
            let first = SessionCoordinator(
                dependencies: .init(
                    router: FakeTurnRouter { _, _ in .local(steps: [ActionStep(id: UUID(), action: action, origin: .fastPath)]) },
                    gate: FakeStepGate(), executor: executor, observer: observer,
                    voice: FakeVoiceIO(), overlay: LoopFakeOverlay(),
                    journal: ActionJournal(), eventBus: EventBus(), recentRequest: recent
                ),
                applicationResolver: resolver, system: system
            )
            await first.runTurn(transcript: RoutingFixtures.transcript("abre"))
            await first.stop()
            #expect(await executor.executedSteps.count == 1, "\(system) \(action) first turn must execute")
            #expect(recent.program(now: .now) == nil, "\(system) \(action) must not keep browser for \"fecha ele\"")

            let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
            let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: resolver, system: system), generator: generator)
            let second = SessionCoordinator(
                dependencies: .init(
                    router: InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
                    gate: FakeStepGate(), executor: executor, observer: observer,
                    voice: FakeVoiceIO(), overlay: LoopFakeOverlay(),
                    journal: ActionJournal(), eventBus: EventBus(), recentRequest: recent
                ),
                applicationResolver: resolver, system: system
            )
            await second.runTurn(transcript: RoutingFixtures.transcript("fecha ele"))
            await second.stop()
            #expect(generator.recordedRequests().count == 1, "\(system) \(action) -> \"fecha ele\" must go to the model")
            let pressed = await executor.executedSteps.compactMap { if case .press = $0.action { try? $0.action.line(on: system) } else { nil } }
            #expect(!pressed.contains("press cmd+q") && !pressed.contains("press quit-app"), "\(system) \(action): \(pressed)")
        }
    }

    @Test("ActionExecutor checks frontmost right before pressing cmd+q on macOS and passes approvedApplication on Windows/Linux")
    func executorGuardsCloseTarget() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var calls = 0
            func next(initial: AppRef, other: AppRef, switchOnCall: Int) -> AppRef {
                lock.withLock {
                    calls += 1
                    return calls >= switchOnCall ? other : initial
                }
            }
        }
        struct FrontSwitchingReader: AccessibilityReader {
            let base: FakeAccessibilityReader
            let initial: AppRef
            let next: AppRef
            let switchOnCall: Int
            let counter = Counter()

            private func current() -> AppRef { counter.next(initial: initial, other: next, switchOnCall: switchOnCall) }

            func frontmostApplication() async throws -> AppRef? { current() }
            func frontmostResolution() async throws -> FrontmostResolution { .external(current()) }
            func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
            func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
            func element(at point: Point, in app: AppRef) async throws -> ScreenElement? { try await base.element(at: point, in: app) }
            func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
            func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
            func focus(_ element: ElementID) async throws { try await base.focus(element) }
            func select(_ element: ElementID) async throws { try await base.select(element) }
            func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
        }

        let macBrowser = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 10)
        let macTerminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 13)
        for closeKey in [try KeyCombo(key: "q", modifiers: [.command]), try KeyCombo(key: "w", modifiers: [.command])] {
            let reader = FrontSwitchingReader(
                base: FakeAccessibilityReader(frontmost: macTerminal),
                initial: macTerminal,
                next: macBrowser,
                switchOnCall: 2
            )
            let input = FakeInputDriver()
            let apps = FakeApplicationController(runningApplications: [macTerminal, macBrowser])
            let macExecutor = ActionExecutor(input: input, applications: apps, accessibility: reader, system: .mac)
            let macStep = ActionStep(id: UUID(), action: .press(closeKey), origin: .fastPath)
            let macResult = await macExecutor.executeStep(macStep, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: macTerminal)
            #expect(macResult.outcome != ActionOutcome.success, "must fail when focus switched right before \(closeKey)")
            #expect(input.recordedPrimitives().isEmpty, "must press no key on the wrong program for \(closeKey)")
        }

        // Non-close shortcuts must not perform an extra frontmost check right before pressing.
        for key in [
            try KeyCombo(key: "c", modifiers: [.command]),
            try KeyCombo(key: "l", modifiers: [.command]),
            try KeyCombo(key: "volume-up", modifiers: []),
        ] {
            let reader = FrontSwitchingReader(
                base: FakeAccessibilityReader(frontmost: macTerminal),
                initial: macTerminal,
                next: macBrowser,
                switchOnCall: 2
            )
            let input = FakeInputDriver()
            let apps = FakeApplicationController(runningApplications: [macTerminal, macBrowser])
            let macExecutor = ActionExecutor(input: input, applications: apps, accessibility: reader, system: .mac)
            let step = ActionStep(id: UUID(), action: .press(key), origin: .fastPath)
            let result = await macExecutor.executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: macTerminal)
            #expect(result.outcome == ActionOutcome.success, "\(key) must not fail on a second frontmost read: \(result.outcome)")
            #expect(input.recordedPrimitives() == [.press(key)], "\(key)")
        }

        for system in [HostSystem.windows, .linux] {
            let (browser, _, _, terminal) = Self.apps(for: system)
            let pcReader = FakeAccessibilityReader(frontmost: browser)
            let pcApps = FakeApplicationController(runningApplications: [terminal, browser])
            let pcExecutor = ActionExecutor(input: FakeInputDriver(), applications: pcApps, accessibility: pcReader, system: system)
            let quitStep = ActionStep(id: UUID(), action: .press(KeyCombo(.quitApp)), origin: .fastPath)
            let result = await pcExecutor.executeStep(quitStep, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: terminal)
            #expect(result.outcome == ActionOutcome.success, "\(system) \(result.outcome)")
            #expect(pcApps.recordedCommands().map(\.command) == [.quitApp])
            #expect(pcApps.recordedCommands().map(\.application) == [terminal], "\(system) quit-app must receive Terminal, not the foreground browser")
        }
    }

    @Test("Closing a tab forgets the program on all three systems, while closing a window keeps it", arguments: HostSystem.allCases)
    func closingTabForgetsProgram(_ system: HostSystem) async throws {
        let (browser, _, _, terminal) = Self.apps(for: system)
        let tabKeys = system == .mac ? ["cmd+w"] : ["ctrl+w", "cmd+w", "ctrl+f4"]
        for line in tabKeys {
            var turn = TurnProgram()
            turn.record(try #require(Action(line: "press \(line)", on: system)), resultApp: nil, front: browser, element: nil, system: system)
            #expect(turn.single == nil, "\(system) \(line) in browser must forget the program")
        }

        // On Windows/Linux, explicit close-window in a browser keeps it when not a tab request.
        if system != .mac {
            var winTurn = TurnProgram()
            winTurn.record(.press(KeyCombo(.closeWindow)), resultApp: nil, front: browser, element: nil, system: system, closesTab: false)
            #expect(winTurn.single == browser, "\(system) close-window in browser without tab request keeps it")

            var tabWinTurn = TurnProgram()
            tabWinTurn.record(.press(KeyCombo(.closeWindow)), resultApp: nil, front: browser, element: nil, system: system, closesTab: true)
            #expect(tabWinTurn.single == nil, "\(system) close-window when closing a tab forgets it")
        }

        // Closing a tab in a non-browser also forgets the program when the request asks for a tab.
        var nonBrowserTab = TurnProgram()
        let key = try #require(Action(line: system == .mac ? "press cmd+w" : "press ctrl+w", on: system))
        nonBrowserTab.record(key, resultApp: nil, front: terminal, element: nil, system: system, closesTab: true)
        #expect(nonBrowserTab.single == nil, "\(system) tab close in terminal must forget it")

        // Clicking a tab's close button for a tab request forgets the program too.
        let button = Self.element(.button, in: browser)
        var clickTabClose = TurnProgram()
        clickTabClose.record(.click(target: .element(button.id), button: .left, count: 1), resultApp: nil, front: browser,
                             element: button, system: system, closesTab: true)
        #expect(clickTabClose.single == nil, "\(system) clicking tab close button must forget it")

        // End-to-end: "fecha a aba" -> "fecha ela" goes to the model and does not quit the browser.
        let installed = [InstalledApp(displayName: browser.name, bundleID: browser.bundleID ?? browser.name, path: "/apps/\(browser.name)")]
        let resolver = DefaultBrowserApplicationResolver(base: InstalledAppsCatalog(initialApps: installed), defaultBrowser: { nil }, isRunning: { _ in true })
        let snapshot = AccessibilitySnapshot(app: browser, elements: [], capturedAt: Date())
        let recent = RecentRequest()
        let executor = FakeStepExecutor()
        let closeTabAction = try #require(Action(line: system == .mac ? "press cmd+w" : "press ctrl+w", on: system))
        let first = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in
                    .local(steps: [ActionStep(id: UUID(), action: closeTabAction, origin: .fastPath)])
                },
                gate: FakeStepGate(), executor: executor, observer: FakeObserver(snapshot: snapshot),
                voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus(), recentRequest: recent
            ),
            applicationResolver: resolver, system: system
        )
        await first.runTurn(transcript: RoutingFixtures.transcript("fecha a aba"))
        await first.stop()
        let firstSteps = await executor.executedSteps
        #expect(firstSteps.count == 1, "\(system) \"fecha a aba\" first turn must execute, got \(firstSteps)")
        #expect(recent.program(now: .now) == nil, "\(system) after \"fecha a aba\" browser must not be kept")
        #expect(TurnProgram.isTabCloseRequest("fecha a aba") && TurnProgram.isTabCloseRequest("close the tab"))
        #expect(!TurnProgram.isTabCloseRequest("fecha a janela") && !TurnProgram.isTabCloseRequest("fecha o Terminal"))

        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: resolver, system: system), generator: generator)
        let second = SessionCoordinator(
            dependencies: .init(
                router: InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
                gate: FakeStepGate(), executor: executor, observer: FakeObserver(snapshot: snapshot),
                voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus(), recentRequest: recent
            ),
            applicationResolver: resolver, system: system
        )
        await second.runTurn(transcript: RoutingFixtures.transcript("fecha ela"))
        await second.stop()
        #expect(generator.recordedRequests().count == 1, "\(system) \"fecha ela\" after \"fecha a aba\" must go to the model")
    }

    @Test("Enter in a browser or outside a text field forgets the program on all three systems", arguments: HostSystem.allCases)
    func enterThatOpensForgetsProgram(_ system: HostSystem) async throws {
        let (browser, mail, files, terminal) = Self.apps(for: system)
        let searchBox = Self.element(.textField, in: browser)
        let returnKey = try #require(Action(line: "press return", on: system))

        var browserEnter = TurnProgram()
        browserEnter.record(.typeText(text: "gatos", into: .element(searchBox.id)), resultApp: nil, front: browser, element: searchBox, system: system)
        browserEnter.record(returnKey, resultApp: nil, front: browser, element: searchBox, system: system)
        #expect(browserEnter.single == nil, "\(system) search + Enter in browser must forget it")

        var browserTypedEnter = TurnProgram()
        browserTypedEnter.record(.typeText(text: "gatos\n", into: .element(searchBox.id)), resultApp: nil, front: browser, element: searchBox, system: system)
        #expect(browserTypedEnter.single == nil, "\(system) typeText with newline in browser must forget it")

        var mailNoField = TurnProgram()
        mailNoField.record(returnKey, resultApp: nil, front: mail, element: nil, system: system)
        #expect(mailNoField.single == nil, "\(system) Enter without element in mail must forget it")

        var mailRow = TurnProgram()
        mailRow.record(returnKey, resultApp: nil, front: mail, element: Self.element(.row, in: mail), system: system)
        #expect(mailRow.single == nil, "\(system) Enter on row in mail must forget it")

        var filesButton = TurnProgram()
        filesButton.record(returnKey, resultApp: nil, front: files, element: Self.element(.button, in: files), system: system)
        #expect(filesButton.single == nil, "\(system) Enter on button in file manager must forget it")

        var nonFieldTypedEnter = TurnProgram()
        nonFieldTypedEnter.record(.typeText(text: "x\n", into: .element(Self.element(.button, in: mail).id)), resultApp: nil, front: mail, element: Self.element(.button, in: mail), system: system)
        #expect(nonFieldTypedEnter.single == nil, "\(system) typeText with newline outside field must forget it")

        var terminalField = TurnProgram()
        terminalField.record(returnKey, resultApp: nil, front: terminal, element: Self.element(.textArea, in: terminal), system: system)
        #expect(terminalField.single == terminal, "\(system) Enter in terminal text area still keeps it")

        // End-to-end: searching in a browser followed by "fecha ele" goes to the model.
        let installed = [InstalledApp(displayName: browser.name, bundleID: browser.bundleID ?? browser.name, path: "/apps/\(browser.name)")]
        let resolver = DefaultBrowserApplicationResolver(base: InstalledAppsCatalog(initialApps: installed), defaultBrowser: { nil }, isRunning: { _ in true })
        let field = ScreenElement(
            id: ElementID(rawValue: "e1"), role: .textField, rawRole: "AXTextField", label: "Search",
            frame: Rect(x: 10, y: 10, width: 200, height: 30), isFocused: true, actions: ["AXPress"], app: browser
        )
        let snapshot = AccessibilitySnapshot(app: browser, elements: [field], capturedAt: Date(), focusedElement: field.id)
        let recent = RecentRequest()
        let executor = FakeStepExecutor()
        let journal = ActionJournal()
        let first = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in
                    .local(steps: [
                        ActionStep(id: UUID(), action: .typeText(text: "gatos", into: .element(field.id)), origin: .fastPath,
                                   provenance: StepProvenance(referencedElementIDs: [field.id], snapshotGeneration: 1)),
                        ActionStep(id: UUID(), action: returnKey, origin: .fastPath),
                    ])
                },
                gate: FakeStepGate(), executor: executor, observer: FakeObserver(snapshot: snapshot),
                voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: journal, eventBus: EventBus(), recentRequest: recent
            ),
            applicationResolver: resolver, system: system
        )
        await first.runTurn(transcript: RoutingFixtures.transcript("pesquisa gatos"))
        await first.stop()
        let firstSteps = await executor.executedSteps
        let firstLog = await journal.entries().map { "\($0)" }
        #expect(firstSteps.count == 2, "\(system) \"pesquisa gatos\" first turn must execute, got \(firstSteps.count): \(firstLog)")
        #expect(recent.program(now: .now) == nil, "\(system) after \"pesquisa gatos\" in browser, browser must not be kept")

        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: resolver, system: system), generator: generator)
        let second = SessionCoordinator(
            dependencies: .init(
                router: InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
                gate: FakeStepGate(), executor: executor, observer: FakeObserver(snapshot: snapshot),
                voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus(), recentRequest: recent
            ),
            applicationResolver: resolver, system: system
        )
        await second.runTurn(transcript: RoutingFixtures.transcript("fecha ele"))
        await second.stop()
        #expect(generator.recordedRequests().count == 1, "\(system) \"fecha ele\" after browser search must go to the model")
    }
}
