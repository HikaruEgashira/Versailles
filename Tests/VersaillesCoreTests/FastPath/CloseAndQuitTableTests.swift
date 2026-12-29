import Foundation
import Testing
@testable import VersaillesCore

private struct TableApps: FastPathApplicationResolving {
    static let terminal = FastPathApplication(displayName: "Terminal", bundleID: "com.apple.Terminal")
    static let winTerminal = FastPathApplication(displayName: "Terminal", bundleID: #"c:\windows\system32\wt.exe"#)
    static let linuxTerminal = FastPathApplication(displayName: "Terminal", bundleID: "org.gnome.Ptyxis")
    static let safari = FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari")
    static let chrome = FastPathApplication(displayName: "Google Chrome", bundleID: "com.google.Chrome")
    static let winChrome = FastPathApplication(displayName: "Google Chrome", bundleID: #"c:\program files\google\chrome\application\chrome.exe"#)
    static let linuxChrome = FastPathApplication(displayName: "Google Chrome", bundleID: "google-chrome")
    static let macFiles = FastPathApplication(displayName: "Finder", bundleID: "com.apple.finder")
    static let winFiles = FastPathApplication(displayName: "File Explorer", bundleID: #"c:\windows\explorer.exe"#)
    static let linuxFiles = FastPathApplication(displayName: "Files", bundleID: "org.gnome.Nautilus")

    var apps: [String: FastPathApplication]
    var running: Set<String>
    var front: String?

    static func forSystem(_ system: HostSystem, front: String? = nil, running: Set<String>? = nil) -> TableApps {
        let terminal: FastPathApplication
        let browser: FastPathApplication
        let files: FastPathApplication
        switch system {
        case .mac: (terminal, browser, files) = (Self.terminal, Self.chrome, Self.macFiles)
        case .windows: (terminal, browser, files) = (Self.winTerminal, Self.winChrome, Self.winFiles)
        case .linux: (terminal, browser, files) = (Self.linuxTerminal, Self.linuxChrome, Self.linuxFiles)
        }
        let map: [String: FastPathApplication] = [
            "terminal": terminal, "chrome": browser, "google chrome": browser, "safari": Self.safari,
            "finder": files, "explorer": files, "file explorer": files, "explorador": files,
            "files": files, "arquivos": files,
        ]
        return TableApps(apps: map, running: running ?? Set(map.values.map(\.bundleID)), front: front)
    }

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { running.contains(bundleID) }
    func frontBundleID() -> String? { front }
}

@Suite("Close and quit table across macOS, Windows and Linux")
struct CloseAndQuitTableTests {
    private static let otherMac = AppRef(bundleID: "com.example.other", name: "Other", pid: 9)

    private func evaluate(
        _ text: String, on system: HostSystem, front: AppRef? = otherMac, running: Set<String>? = nil, frontBundle: String? = nil
    ) -> FastPathDecision {
        let now = Date()
        let apps = TableApps.forSystem(system, front: frontBundle, running: running)
        let locale = text.hasPrefix("close") || text.hasPrefix("quit") || text.hasPrefix("don't") ? "en-US" : "pt-BR"
        return FastPathEngine(appResolver: apps, system: system).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now,
                                   updatedAt: now, providerID: FastPathEngine.typedProviderID),
            sessionOpen: true,
            snapshot: front.map { AccessibilitySnapshot(app: $0, elements: [], capturedAt: now) },
            lastActionLine: nil
        )
    }

    private func lines(_ decision: FastPathDecision, on system: HostSystem) -> [String] {
        decision.actions.compactMap { try? $0.line(on: system) }
    }

    private func quitLine(on system: HostSystem) -> String { system == .mac ? "press cmd+q" : "press quit-app" }
    private func closeWindowLine(on system: HostSystem) -> String { system == .mac ? "press cmd+w" : "press close-window" }

    @Test("Closing or quitting a named program ends it, and skips opening when already in front", arguments: HostSystem.allCases)
    func namedProgram(_ system: HostSystem) {
        let terminal = TableApps.forSystem(system).resolveExactApplication(named: "terminal")!
        let phrases = ["fecha o Terminal", "encerra o Terminal", "sai do Terminal", "close Terminal", "quit Terminal"]
        for text in phrases {
            let behind = evaluate(text, on: system)
            #expect(behind.route == .local, "\(system) \(text): \(behind.route)")
            #expect(lines(behind, on: system) == ["open \"Terminal\"", quitLine(on: system)], "\(system) \(text): \(lines(behind, on: system))")

            let inFront = evaluate(text, on: system, front: AppRef(bundleID: terminal.bundleID, name: terminal.displayName, pid: 10))
            #expect(inFront.route == .local, "\(system) front \(text): \(inFront.route)")
            #expect(lines(inFront, on: system) == [quitLine(on: system)], "\(system) front \(text): \(lines(inFront, on: system))")

            let noSnapshot = evaluate(text, on: system, front: nil, frontBundle: terminal.bundleID)
            #expect(lines(noSnapshot, on: system) == ["open \"Terminal\"", quitLine(on: system)], "\(system) noSnapshot \(text): \(lines(noSnapshot, on: system))")
        }
    }

    @Test("Closing the program or app in front quits it without a model", arguments: HostSystem.allCases)
    func genericProgram(_ system: HostSystem) {
        let phrases = [
            "fecha o programa", "fecha o app", "fecha o aplicativo", "fecha esse programa", "fecha esse app",
            "encerra o programa", "encerra o app", "close the app", "close the program", "quit the app", "quit the program",
        ]
        for text in phrases {
            let decision = evaluate(text, on: system)
            #expect(decision.route == .local, "\(system) \(text): \(decision.route)")
            #expect(lines(decision, on: system) == [quitLine(on: system)], "\(system) \(text): \(lines(decision, on: system))")
        }
    }

    @Test("Closing only the window closes just that window", arguments: HostSystem.allCases)
    func closeTheWindow(_ system: HostSystem) {
        for text in ["fecha a janela", "fecha essa janela", "close the window", "close this window"] {
            let decision = evaluate(text, on: system)
            #expect(decision.route == .local, "\(system) \(text): \(decision.route)")
            #expect(lines(decision, on: system) == [closeWindowLine(on: system)], "\(system) \(text): \(lines(decision, on: system))")
        }
    }

    @Test("Closing the window of a named program closes its window in use, never quitting it", arguments: HostSystem.allCases)
    func windowOfProgram(_ system: HostSystem) {
        let terminal = TableApps.forSystem(system).resolveExactApplication(named: "terminal")!
        for text in ["fecha a janela do Terminal", "close the Terminal window", "close the window of Terminal"] {
            let behind = evaluate(text, on: system)
            #expect(behind.route == .local, "\(system) \(text): \(behind.route)")
            #expect(lines(behind, on: system) == ["open \"Terminal\"", closeWindowLine(on: system)], "\(system) \(text): \(lines(behind, on: system))")

            let inFront = evaluate(text, on: system, front: AppRef(bundleID: terminal.bundleID, name: terminal.displayName, pid: 10))
            #expect(inFront.route == .local, "\(system) front \(text): \(inFront.route)")
            #expect(lines(inFront, on: system) == [closeWindowLine(on: system)], "\(system) front \(text): \(lines(inFront, on: system))")
        }
        let stopped = evaluate("fecha a janela do Terminal", on: system, running: [])
        #expect(stopped.route == .local && stopped.actions.isEmpty)
        if case .applicationNotRunning? = stopped.clarification {} else { Issue.record("\(system): \(String(describing: stopped.clarification))") }

        let room = evaluate("fecha a janela do quarto", on: system)
        #expect(room.route != .local, "\(system) room window: \(room.route) \(lines(room, on: system))")
    }

    @Test("Closing a tab still uses cmd+w on all three systems", arguments: HostSystem.allCases)
    func closeTab(_ system: HostSystem) {
        for text in ["fecha a aba", "fecha essa aba", "fecha a guia", "close the tab", "close this tab"] {
            let decision = evaluate(text, on: system)
            #expect(decision.route == .local, "\(system) \(text): \(decision.route)")
            #expect(lines(decision, on: system) == ["press cmd+w"], "\(system) \(text): \(lines(decision, on: system))")
        }
    }

    @Test("File managers never quit: only their window closes", arguments: HostSystem.allCases)
    func fileManagers(_ system: HostSystem) {
        let files: FastPathApplication
        let spoken: [String]
        switch system {
        case .mac: (files, spoken) = (TableApps.macFiles, ["fecha o Finder", "sai do Finder", "quit Finder"])
        case .windows: (files, spoken) = (TableApps.winFiles, ["fecha o Explorer", "sai do Explorer", "close File Explorer"])
        case .linux: (files, spoken) = (TableApps.linuxFiles, ["fecha o Files", "fecha o Arquivos", "quit Files"])
        }
        for text in spoken {
            let behind = evaluate(text, on: system)
            #expect(behind.route == .local, "\(system) \(text): \(behind.route)")
            #expect(lines(behind, on: system) == ["open \"\(files.displayName)\"", closeWindowLine(on: system)], "\(system) \(text): \(lines(behind, on: system))")

            let inFront = evaluate(text, on: system, front: AppRef(bundleID: files.bundleID, name: files.displayName, pid: 11))
            #expect(lines(inFront, on: system) == [closeWindowLine(on: system)], "\(system) front \(text): \(lines(inFront, on: system))")
        }
        for text in ["fecha o programa", "close the app"] {
            let inFront = evaluate(text, on: system, front: AppRef(bundleID: files.bundleID, name: files.displayName, pid: 11))
            #expect(lines(inFront, on: system) == [closeWindowLine(on: system)], "\(system) generic in files \(text): \(lines(inFront, on: system))")
        }
    }

    @Test("Negations and screen notices never quit or close the window locally", arguments: HostSystem.allCases)
    func mustNotQuit(_ system: HostSystem) {
        for text in ["não fecha o Terminal", "don't close Terminal", "fecha o aviso", "fecha a mensagem", "fecha isso"] {
            let decision = evaluate(text, on: system)
            #expect(decision.actions.isEmpty, "\(system) \(text): \(lines(decision, on: system))")
        }
    }

    @Test("Windows and Linux close commands mean cmd+w and cmd+q to the safety gate")
    func gateMeaning() throws {
        let app = AppRef(bundleID: "org.gnome.Ptyxis", name: "Terminal", pid: 4)
        for system in [HostSystem.windows, .linux] {
            let close = try #require(Action(line: "press close-window", on: system))
            let quit = try #require(Action(line: "press quit-app", on: system))
            var target = TargetContext(app: app, element: nil)
            target.system = system
            #expect(target.naming(close) == .press(try KeyCombo(key: "w", modifiers: [.command])))
            var target2 = TargetContext(app: app, element: nil)
            target2.system = system
            #expect(target2.naming(quit) == .press(try KeyCombo(key: "q", modifiers: [.command])))
            #expect(Action(line: "press close-window", on: .mac) == nil)
            #expect(Action(line: "press quit-app", on: .mac) == nil)
        }
    }
}
