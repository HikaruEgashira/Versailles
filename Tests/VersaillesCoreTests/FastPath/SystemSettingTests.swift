import Foundation
import Testing
@testable import VersaillesCore

@Suite("Light and dark: closed without a model")
struct SystemSettingTests {
    private static func decide(_ text: String) -> FastPathDecision {
        FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                   providerID: FastPathEngine.typedProviderID),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private static func setting(_ text: String) -> SystemSetting? {
        decide(text).actions.lazy.compactMap { if case let .press(keys) = $0 { keys.systemSetting } else { nil } }.first
    }

    @Test(arguments: [
        // The survey's.
        ("ativa o modo escuro", "dark-mode-on"), ("liga o modo escuro", "dark-mode-on"), ("desativa o modo escuro", "dark-mode-off"),
        ("ativa o modo claro", "dark-mode-off"), ("turn on dark mode", "dark-mode-on"), ("turn off dark mode", "dark-mode-off"),
        ("turn on light mode", "dark-mode-off"), ("enable dark mode", "dark-mode-on"),
        // Other ways of saying the same.
        ("coloca no modo escuro", "dark-mode-on"), ("bota no modo escuro", "dark-mode-on"), ("muda para o tema claro", "dark-mode-off"),
        ("tira o modo escuro", "dark-mode-off"), ("tira do modo claro", "dark-mode-on"), ("desativa o modo claro", "dark-mode-on"),
        ("switch to light mode", "dark-mode-off"), ("turn dark mode on", "dark-mode-on"),
        ("ativa o modo escuro do computador, por favor", "dark-mode-on"), ("turn on dark mode please", "dark-mode-on"),
        // Whose it is, the same in both languages.
        ("ativa o modo escuro do Windows", "dark-mode-on"), ("turn on dark mode on Windows", "dark-mode-on"),
        ("turn on dark mode on the Mac", "dark-mode-on"), ("turn on dark mode on Mac", "dark-mode-on"),
        ("turn off dark mode on my system", "dark-mode-off"), ("turn off dark mode on my Windows", "dark-mode-off"),
    ])
    func wholeRequestIsDoneHere(_ text: String, _ key: String) {
        let decision = Self.decide(text)
        #expect(decision.route == .local)
        #expect(decision.actionLines == ["press \(key)"])
    }

    @Test(arguments: [
        "deixa o site escuro", "deixa o texto mais escuro", "modo escuro", "o que é modo escuro", "ativa o modo escuro do YouTube",
        "liga o modo escuro no site", "desativa o modo escuro dessa página", "tira o modo escuro do YouTube",
        "ativa o modo noturno da câmera", "ativa o modo de foco", "liga o modo avião", "não ativa o modo escuro",
        "como ativar o modo escuro", "você sabe ativar o modo escuro", "ativa o modo escuro?", "pode ativar o modo escuro?",
        "escreve ativa o modo escuro", "digita ativa o modo escuro", "pesquisa como ativar o modo escuro",
        "diz “ativa o modo escuro”", "ele disse para ativar o modo escuro", "o modo escuro está ligado",
        "ativa o modo escuro daqui a 10 minutos", "make the website dark", "dark mode", "what is dark mode",
        "turn on dark mode on YouTube", "enable dark mode for this site", "turn on night mode on the camera",
        "turn on airplane mode", "turn on the lights", "don't turn on dark mode", "how to turn on dark mode",
        "is dark mode on", "turn on dark mode?", "type enable dark mode", "write enable dark mode", "say \"turn on dark mode\"",
        "turn on dark mode on my phone", "put dark mode on",
    ])
    func whatOnlyLooksLikeItIsNotDoneHere(_ text: String) {
        #expect(Self.setting(text) == nil)
    }

    @Test func aKeyIsReadBackAsWritten() {
        for setting: SystemSetting in [.volume(0), .volume(100), .darkMode(true), .darkMode(false)] {
            #expect(SystemSetting(key: setting.key) == setting)
        }
        for key in ["volume-101", "volume-05", "volume-", "dark-mode"] {
            #expect(SystemSetting(key: key) == nil)
        }
    }
}
