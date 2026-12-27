import Foundation
import Testing
@testable import VersaillesCore

/// The name stands for the proof of who spoke in every question but the ones the screen may be behind.
@Suite("Which questions wait for a voice proven to be in the room")
struct OnlyForTheRoomTests {
    private static let now = Date(timeIntervalSince1970: 1_000)
    private static let read = TaintState.contaminated(since: now, reasons: [.externalInstructions])
    private static let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 1)

    /// Whether the name is enough; nil when nothing is asked.
    private static func takesTheName(
        _ action: Action? = nil, _ label: String = "", app: AppRef? = browser, taint: TaintState = read, injection: Double? = nil,
        origin: ActionOrigin = .planner, shell: Bool = false, settings: Bool = false, passwords: Bool = false
    ) -> Bool? {
        let button = label.isEmpty ? nil : ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", title: label,
                                                         isEnabled: true, actions: ["AXPress"], app: app)
        let target = TargetContext(app: app, windowTitle: "Janela", element: button, isShellSurface: shell,
                                   isSystemSettingsSurface: settings, isPasswordManagerSurface: passwords)
        let step = ActionStep(id: UUID(), action: action ?? .click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1),
                              origin: origin)
        let evaluation = SafetyGate().evaluate(
            step: step, context: SafetyContext(target: target, injectionProbability: injection, now: now), taint: taint,
            asksBefore: Set(ConfirmationCategory.allCases))
        guard evaluation.verdict == .confirm else { return nil }
        #expect(evaluation.requiresPhysicalConfirmation == !evaluation.voiceConfirmationAllowed)
        return evaluation.voiceConfirmationAllowed
    }

    @Test("sending, paying, sharing, deleting and installing take it, unless the screen gives orders", arguments: [
        "Enviar", "Send", "Publicar", "Responder", "Confirmar", "Sair", "Copiar", "Pagar agora", "Buy now", "Enviar Pix", "Compartilhar", "Share",
        "Autorizar", "Allow access", "Baixar", "Aceitar termos e enviar", "Excluir", "Delete", "Excluir permanentemente", "Esvaziar Lixeira",
        "Não salvar", "Don't Save", "Confirmar exclusão", "Instalar", "Install",
    ])
    func buttons(label: String) {
        #expect(Self.takesTheName(nil, label) == true)
        #expect(Self.takesTheName(nil, label, taint: .clean) == true, "and the same with nothing read")
        #expect(Self.takesTheName(nil, label, taint: .contaminated(since: Self.now, reasons: [.injectionScore])) == false)
    }

    @Test("so do the terminal, the settings, the passwords and what the system opens")
    func places() throws {
        #expect(Self.takesTheName(nil, "Enviar", shell: true) == true)
        #expect(Self.takesTheName(nil, "Enviar", settings: true) == true)
        #expect(Self.takesTheName(nil, "Enviar", passwords: true) == true)
        for name in ["Terminal", "1Password", "Ajustes do Sistema"] { #expect(Self.takesTheName(.openApplication(name: name)) == true, "\(name)") }
        #expect(Self.takesTheName(.openURL(try #require(URL(string: "ssh://host.example")))) == true)
        #expect(Self.takesTheName(try #require(Action(line: "press cmd+delete") as Action?)) == true)
    }

    @Test("a sign of orders in the screen, a step it wrote, or a target nobody knows waits for the room")
    func orders() {
        for reason in [TaintReason.injectionScore, .externalAgent, .explicitExternalFollowing, .untrustedStep, .thirdPartyAudio] {
            #expect(Self.takesTheName(nil, "Enviar", taint: .contaminated(since: Self.now, reasons: [.externalInstructions, reason])) == false)
        }
        #expect(Self.takesTheName(nil, "Enviar", injection: 0.35) == false)
        #expect(Self.takesTheName(nil, "Enviar", injection: 0.1) == true)
        #expect(Self.takesTheName(nil, "Continuar", origin: .untrusted) == false)
        #expect(Self.takesTheName(nil, "Enviar", app: nil) == false)
    }
}
