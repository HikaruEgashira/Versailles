import Foundation
import Testing
@testable import VersaillesCore

@Suite("Brightness, light and dark, Wi-Fi: closed without a model")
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
        ("aumenta o brilho", "brightness-up"), ("diminui o brilho", "brightness-down"), ("aumenta o brilho da tela", "brightness-up"),
        ("increase the brightness", "brightness-up"), ("decrease the brightness", "brightness-down"),
        ("increase screen brightness", "brightness-up"), ("abaixa o brilho", "brightness-down"), ("sobe o brilho", "brightness-up"),
        ("turn the brightness up", "brightness-up"), ("turn down the screen brightness", "brightness-down"),
        // A number is taken exactly.
        ("brilho em 30 por cento", "brightness-30"), ("coloca o brilho da tela no máximo", "brightness-100"),
        ("set the brightness to 45 percent", "brightness-45"), ("brilho na metade", "brightness-50"),
        ("abaixa o brilho para 20", "brightness-20"), ("turn the brightness up to 80", "brightness-80"),
        ("bota o brilho em 40", "brightness-40"), ("sobe o brilho pra 60", "brightness-60"), ("brilho 50", "brightness-50"),
        ("turn up the brightness to 80", "brightness-80"), ("put the brightness at 40", "brightness-40"),
        // Whose it is, the same in both languages.
        ("ativa o modo escuro do Windows", "dark-mode-on"), ("turn on dark mode on Windows", "dark-mode-on"),
        ("turn on dark mode on the Mac", "dark-mode-on"), ("turn on dark mode on Mac", "dark-mode-on"),
        ("turn off dark mode on my system", "dark-mode-off"), ("turn off dark mode on my Windows", "dark-mode-off"),
        ("liga o Wi-Fi", "wifi-on"), ("desliga o Wi-Fi", "wifi-off"), ("turn on Wi-Fi", "wifi-on"), ("turn off Wi-Fi", "wifi-off"),
        ("desliga o wifi do computador, por favor", "wifi-off"), ("turn the Wi-Fi off please", "wifi-off"), ("ative o wifi", "wifi-on"),
        ("enable Wi-Fi", "wifi-on"), ("disable Wi-Fi", "wifi-off"),
    ])
    func wholeRequestIsDoneHere(_ text: String, _ key: String) {
        let decision = Self.decide(text)
        #expect(decision.route == .local)
        #expect(decision.actionLines == ["press \(key)"])
    }

    @Test(arguments: [
        "aumenta o brilho dessa foto", "diminui o brilho da imagem", "aumenta o brilho do vídeo", "brilho dos olhos",
        "aumenta o brilho em 10", "aumenta o brilho em 10 por cento", "aumenta o brilho 10 por cento", "abaixa o brilho pra um valor menor",
        "brilho 20 da coleção", "brilho 2 da série", "brilho em 150", "pesquisa como aumentar o brilho",
        "increase the brightness of this photo", "brighten the image", "the brightness is too high", "brightness 20 of the collection",
        "increase the brightness by 10", "set brightness to 5.5", "increase the brightness?",
        "abre as configurações do Wi-Fi", "abre o Wi-Fi", "conecta no Wi-Fi", "qual é a senha do Wi-Fi", "tira o Wi-Fi",
        "põe o Wi-Fi", "desliga o Wi-Fi do celular", "liga o Wi-Fi da sala", "desliga o computador", "liga o ventilador",
        "desliga o Wi-Fi daqui a 10 minutos", "desliga o Wi-Fi e fecha o Safari", "não desliga o Wi-Fi", "como desligar o Wi-Fi",
        "liga o Wi-Fi?", "escreve desliga o Wi-Fi", "diz “desliga o Wi-Fi”", "ele disse para desligar o Wi-Fi",
        "manda mensagem dizendo liga o Wi-Fi", "open Wi-Fi settings", "connect to Wi-Fi", "what's the Wi-Fi password",
        "turn off Wi-Fi on my phone", "turn off the computer", "turn off Wi-Fi in ten minutes", "turn off Wi-Fi and close Safari",
        "don't turn off Wi-Fi", "how to turn off Wi-Fi", "is Wi-Fi on", "turn off Wi-Fi?", "type turn off Wi-Fi",
        "say \"turn off Wi-Fi\"", "he said to turn off the Wi-Fi",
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
        for setting: SystemSetting in [.volume(0), .volume(100), .brightness(.up), .brightness(.down), .brightness(.percent(100)),
                                       .darkMode(true), .darkMode(false), .wifi(true), .wifi(false)] {
            #expect(SystemSetting(key: setting.key) == setting)
        }
        for key in ["volume-101", "volume-05", "volume-", "brightness-", "dark-mode", "wifi"] {
            #expect(SystemSetting(key: key) == nil)
        }
    }
}
