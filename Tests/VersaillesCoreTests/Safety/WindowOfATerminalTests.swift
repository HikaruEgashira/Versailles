import Foundation
import Testing
@testable import VersaillesCore

/// "Abre o Terminal na metade direita" stopped at "Apertar ⌃→ no campo “shell”?". Moving the window writes nothing in it, so nothing is asked;
/// every other key there is still a key typed in a command line.
@Suite("The window of a terminal")
struct WindowOfATerminalTests {
    private static let ofTheWindow: [CommonCommand] = [.hideApp, .minimizeWindow, .maximizeWindow] + WindowPlace.allCases.map(\.command)

    private func verdict(
        _ action: Action, on system: HostSystem, origin: ActionOrigin = .planner, by speaker: RequestSpeaker = .person, taint: TaintState = .clean,
        focused: Bool = true, change: (inout TargetContext) -> Void = { _ in }
    ) -> SafetyVerdictKind {
        let app = system == .mac ? AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 4) : AppRef(bundleID: "windowsterminal.exe", name: "Terminal", pid: 4)
        let shell = ScreenElement(id: ElementID(rawValue: "e1"), role: .textArea, rawRole: "AXTextArea", label: "shell", isFocused: true, app: app)
        var target = TargetContext(app: app, windowTitle: "shell", element: focused ? shell : nil, isShellSurface: true)
        target.system = system
        change(&target)
        return SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: action, origin: origin), context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 0)),
            taint: taint, asksBefore: Set(ConfirmationCategory.allCases), requestText: "abre o Terminal na metade direita da tela", speaker: speaker).verdict
    }

    @Test("It is hidden, minimized, filled and placed with no question", arguments: ofTheWindow, HostSystem.allCases)
    func movesFreely(_ command: CommonCommand, _ system: HostSystem) throws {
        let keys = command.keys(on: system)
        #expect(keys.count == 1)
        let action = Action.press(try #require(keys.first)), read = TaintState.contaminated(since: Date(timeIntervalSince1970: 0), reasons: [.externalInstructions])
        for origin in [ActionOrigin.user, .fastPath, .planner] {
            for focused in [true, false] {
                #expect(verdict(action, on: system, origin: origin, focused: focused) == .allow, "\(origin), \(focused)")
                #expect(verdict(action, on: system, origin: origin, taint: read, focused: focused) == .allow, "\(origin), \(focused), screen read")
            }
        }
    }

    @Test("It still waits for the person where a page gave the order, or a password is being typed", arguments: ofTheWindow, HostSystem.allCases)
    func stillAsks(_ command: CommonCommand, _ system: HostSystem) throws {
        let action = Action.press(try #require(command.keys(on: system).first))
        #expect(verdict(action, on: system, origin: .untrusted) != .allow)
        #expect(verdict(action, on: system, focused: false, change: { $0.isSystemSecurityDialog = true }) != .allow)
        if system == .mac {
            #expect(verdict(action, on: system, focused: false, change: { $0.isFocusedElementSecure = true }) != .allow)
            #expect(verdict(action, on: system, taint: .contaminated(since: Date(timeIntervalSince1970: 0), reasons: [.injectionScore]), focused: false) != .allow)
        }
    }

    @Test("Keys that look like them are typed there, and ask", arguments: [
        KeyCombo(.left, [.control]), KeyCombo(.right, [.control]), KeyCombo(.left), KeyCombo(.right), KeyCombo(.left, [.function]), KeyCombo(.right, [.function]),
        KeyCombo(.left, [.control, .function, .shift]), KeyCombo(.right, [.control, .function, .option]), KeyCombo(.up, [.control, .function]),
        KeyCombo(.h, [.control]), KeyCombo(.m, [.control]), KeyCombo(.f, [.control]), KeyCombo(.m), KeyCombo(.h, [.command, .shift]), KeyCombo(.m, [.command, .option]),
        KeyCombo(.return), KeyCombo(.v, [.command]), KeyCombo(.c, [.control]), KeyCombo(.up), KeyCombo(.k, [.command]),
    ], HostSystem.allCases)
    func lookalikes(_ keys: KeyCombo, _ system: HostSystem) {
        for focused in [true, false] { #expect(verdict(.press(keys), on: system, focused: focused) != .allow, "\(focused)") }
    }

    /// Ctrl+M is a Return there, and the names a Mac gives these commands are keys of Ctrl.
    @Test("On Windows the keys of the Mac are keys, not commands", arguments: ofTheWindow.filter { $0.keys(on: .mac) != $0.keys(on: .windows) })
    func keysOfTheMacOnWindows(_ command: CommonCommand) throws {
        #expect(verdict(.press(try #require(command.keys(on: .mac).first)), on: .windows) != .allow)
    }

    @Test("Typing there asks as before")
    func typing() {
        for system in HostSystem.allCases {
            for text in ["ls", "rm -rf ~/projeto", "echo oi"] { #expect(verdict(.typeText(text: text, into: .focused), on: system) != .allow, "\(text)") }
        }
    }
}
