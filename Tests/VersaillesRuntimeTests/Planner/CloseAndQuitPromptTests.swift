import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Planner prompt and hints for closing and quitting")
struct CloseAndQuitPromptTests {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)
    private static let calendar = Calendar(identifier: .gregorian)

    private func prompt(system: HostSystem, request: String = "fecha o Terminal") -> String {
        let config = PlannerPromptConfiguration(isWindows: system == .windows, isLinux: system == .linux)
        var builder = PlannerPromptBuilder(configuration: config)
        builder.calendar = Self.calendar
        var transcript = PlannerTestFixtures.transcript(request)
        transcript.updatedAt = Self.now
        return builder.makeRequest(transcript: transcript, snapshot: PlannerTestFixtures.snapshot()).messages
            .flatMap(\.content)
            .compactMap { part in if case let .text(text) = part { text } else { nil } }
            .joined(separator: "\n")
    }

    @Test("Windows and Linux tell the model quit-app and close-window instead of alt+f4 to close the app", arguments: [HostSystem.windows, .linux])
    func pcSystemPrompt(_ system: HostSystem) {
        let text = prompt(system: system)
        #expect(text.contains("quit-app"), "\(system) prompt must mention quit-app")
        #expect(text.contains("close-window"), "\(system) prompt must mention close-window")
        #expect(!text.contains("alt+f4 closes"), "\(system) prompt must not tell alt+f4 closes the app/window")
    }

    @Test("Request hints remind the model of program vs window on all three systems", arguments: HostSystem.allCases)
    func hints(_ system: HostSystem) {
        for request in ["fecha o Terminal", "fecha ele", "fecha a janela", "close Terminal", "quit the app", "close the window"] {
            let note = RequestHints.note(for: request, on: system, now: Self.now, calendar: Self.calendar)
            if system == .mac {
                #expect(note?.contains("cmd+q") == true && note?.contains("cmd+w") == true, "\(system) \(request): \(String(describing: note))")
            } else {
                #expect(note?.contains("quit-app") == true && note?.contains("close-window") == true, "\(system) \(request): \(String(describing: note))")
            }
        }
        for request in ["fecha ele", "fecha ela", "close it", "quit it"] {
            let note = RequestHints.note(for: request, on: system, now: Self.now, calendar: Self.calendar)
            #expect(note?.contains("do not quit") == true || note?.contains("never quit") == true,
                    "\(system) \(request) must not push to quitting when referring to an item inside an app: \(String(describing: note))")
        }
    }

    @Test("Planner closing a terminal the person asked to close is not asked about when closeOrQuit is off")
    func terminalNamedCloseAllowed() throws {
        let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 42)
        let step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: "q", modifiers: [.command])), origin: .planner)
        var target = TargetContext(app: terminal, windowTitle: "zsh", element: nil, isShellSurface: true)
        target.isNamedToClose = true
        let evaluation = SafetyGate().evaluate(
            step: step,
            context: SafetyContext(target: target, now: Self.now),
            taint: .contaminated(since: Self.now, reasons: [.externalInstructions]),
            asksBefore: [.deletePermanently, .passwordManagersAndInstallers],
            requestText: "fecha o Terminal",
            speaker: .person
        )
        #expect(evaluation.verdict == .allow, "\(evaluation.verdict) \(evaluation.reasons)")
    }

    @Test("Refusing a close still asks on a terminal")
    func terminalUnaskedCloseStillAsks() throws {
        let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 42)
        let step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: "q", modifiers: [.command])), origin: .planner)
        var target = TargetContext(app: terminal, windowTitle: "zsh", element: nil, isShellSurface: true)
        target.isNamedToClose = false
        let evaluation = SafetyGate().evaluate(
            step: step,
            context: SafetyContext(target: target, now: Self.now),
            taint: .contaminated(since: Self.now, reasons: [.externalInstructions]),
            asksBefore: [.deletePermanently, .passwordManagersAndInstallers],
            requestText: "não fecha o Terminal",
            speaker: .person
        )
        #expect(evaluation.verdict == .confirm, "\(evaluation.verdict) \(evaluation.reasons)")
    }
}
