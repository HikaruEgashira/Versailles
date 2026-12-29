import Foundation
import Testing
@testable import VersaillesCore

private struct Catalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == "notas" ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

private func decide(_ text: String) -> FastPathDecision {
    let now = Date()
    return FastPathEngine(appResolver: Catalog()).evaluate(
        transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                               providerID: FastPathEngine.typedProviderID),
        sessionOpen: true, snapshot: nil, lastActionLine: nil)
}

@Suite("Player commands: closed without a model")
struct PlayerCommandWordsTests {
    @Test(arguments: [
        ("coloca o volume em 20 por cento", 20), ("volume em 50", 50), ("põe o som na metade", 50),
        ("set the volume to 30 percent", 30), ("volume no máximo", 100), ("volume no zero", 0),
        ("põe o volume em trinta e cinco", 35), ("set volume to half", 50), ("volume em 1%", 1),
        ("aumenta o volume para 80", 80), ("abaixa o volume pra 20", 20), ("diminui o som para 30", 30), ("bota o volume em 30", 30),
        ("sobe o volume pra 60", 60), ("volume 50", 50), ("turn the volume up to 80", 80), ("turn the volume down to 20", 20),
        ("turn up the volume to 80", 80), ("raise the volume to 20", 20), ("lower the volume to 20", 20), ("put the volume at 40", 40),
    ])
    func exactVolumeStaysLocal(_ text: String, _ value: Int) {
        let decision = decide(text)
        #expect(decision.route == .local)
        #expect(decision.actions == [.press(KeyCombo(.volume(value)))])
        #expect(decision.actionLines == ["press volume-\(value)"])
    }

    @Test(arguments: [
        "volume 20 da coleção", "põe 20 por cento de desconto", "volume em 101", "volume em -5",
        "volume em 20?", "“volume em 50”", "set volume to 5.5", "type set volume to 30 percent",
        "set the volume to 40 on the video", "volume em 20 e fecha a janela", "aumenta uns dez por cento",
        "aumenta o volume uns dez por cento", "aumenta 10 por cento", "aumenta o volume 10 por cento", "aumenta o volume em 10",
        "abaixa o volume pra um valor menor", "turn the volume up by 10", "volume 2 da série", "aumenta o volume do vídeo para 80",
    ])
    func otherNumbersDoNotSetVolume(_ text: String) {
        #expect(!decide(text).actions.contains { if case let .press(keys) = $0 { keys.systemSetting != nil } else { false } })
    }

    @Test(arguments: [
        ("dá play na música", ScreenIntent.media(.play)), ("dá um play no vídeo", .media(.play)),
        ("aperta o play no vídeo", .media(.play)), ("dá pause no vídeo", .media(.pause)),
        ("próximo vídeo", .media(.next)), ("próxima música", .media(.next)), ("próximo", .media(.next)),
        ("pula essa música", .media(.next)), ("vai para o próximo vídeo", .media(.next)), ("next song", .media(.next)),
        ("toca a próxima", .media(.next)), ("anterior", .media(.previous)), ("música anterior", .media(.previous)),
        ("volta para o vídeo anterior", .media(.previous)), ("previous track", .media(.previous)), ("volta a música", .media(.previous)),
        ("aumenta o volume", .volume(steps: 2)), ("abaixa o volume", .volume(steps: -2)),
        ("aumenta um pouco o som", .volume(steps: 1)), ("abaixa bastante o volume do vídeo", .volume(steps: -4)),
        ("turn the volume up", .volume(steps: 2)), ("turn down the volume", .volume(steps: -2)),
        ("muta", .mute), ("muta o som", .mute), ("tira o som", .mute), ("coloca no mudo", .mute),
        ("mute the sound", .mute),
        ("pula 10 segundos", .skip(seconds: 10)), ("volta 30 segundos", .skip(seconds: -30)),
        ("avança 15 segundos", .skip(seconds: 15)), ("volta dez segundos no vídeo", .skip(seconds: -10)),
        ("pula um minuto", .skip(seconds: 60)), ("skip back 10 seconds", .skip(seconds: -10)),
        ("go back 30 seconds", .skip(seconds: -30)), ("vai 10 segundos pra frente", .skip(seconds: 10)),
        // Said roughly, it is that number.
        ("volta uns vinte segundos", .skip(seconds: -20)), ("Avança uns dois minutos", .skip(seconds: 120)), ("volta mais ou menos um minuto", .skip(seconds: -60)),
        ("go back about ten seconds", .skip(seconds: -10)), ("skip like 30 seconds", .skip(seconds: 30)), ("uns dez segundos pra frente", .skip(seconds: 10)), ("avança tipo uns trinta segundos", .skip(seconds: 30)),
        ("aumenta o volume uns dez por cento", .volume(steps: 2)), ("abaixa o som vinte por cento", .volume(steps: -3)), ("turn the volume up about 10 percent", .volume(steps: 2)),
    ])
    func theCommandIsLocal(_ text: String, _ intent: ScreenIntent) {
        let decision = decide(text)
        #expect(decision.route == .local)
        #expect(decision.intent == intent)
        #expect(decision.actions.isEmpty)
    }

    @Test(arguments: [
        "muta a conversa", "muta o microfone", "vai para o próximo", "próximo passo do projeto", "próxima página",
        "baixa a música", "o volume está muito alto", "espera um segundo", "30 segundos", "vai 10 segundos",
        "baixa o áudio", "baixa o áudio do vídeo",
        "mais uns dez segundos", "faltam uns vinte segundos", "volta umas três músicas", "aumenta uns dez por cento", "abaixa o volume pra uns 20 por cento", "like ten seconds",
    ])
    func otherRequestsAreNotPlayerCommands(_ text: String) {
        #expect(decide(text).intent == nil)
    }

    @Test("home-style media commands while something plays", arguments: [
        ("abaixa, abaixa!", ScreenIntent.volume(steps: -4)),
        ("lower it, lower it!", .volume(steps: -4)),
        ("para aí que o telefone está tocando", .media(.pause)),
        ("stop, the phone is ringing", .media(.pause)),
        ("desliga isso bem de mansinho", .mute),
        ("turn it off softly", .mute),
    ])
    func homeStyleMediaCommands(_ text: String, _ intent: ScreenIntent) {
        let decision = decide(text)
        #expect(decision.route == .local && decision.intent == intent, "\(text): \(decision)")
        #expect(OpenMicrophoneFilter.isForTheAssistant(text, route: decision.route), "assistant: \(text)")
        #expect(!OpenMicrophoneFilter.isForTheRoom(text, after: .init()), "room: \(text)")
    }

    @Test("similar home phrases that must not become media commands", arguments: [
        "abaixa a cabeça", "baixa, baixa!", "para de gritar que o telefone está tocando",
        "desliga o fogão bem de mansinho", "desliga isso", "abaixa o vidro", "sobe, sobe!",
        "lower your voice", "turn it off", "stop yelling, the phone is ringing",
        "turn off the stove softly", "download, download", "lower the lid",
    ])
    func similarHomePhrasesAreNotMediaCommands(_ text: String) {
        #expect(decide(text).intent == nil, "\(text): \(String(describing: decide(text).intent))")
    }

    @Test("phone-ringing pauses stop a running request and only pause media at rest", arguments: [
        "para aí que o telefone está tocando",
        "para, o telefone está tocando",
        "para, o telefone tá tocando",
        "stop, the phone is ringing",
    ])
    func phonePauseStopsOnlyWhenAtWork(_ text: String) {
        let normalized = TextNormalizer.normalize(text)
        #expect(StopPhrases.isStop(normalized: normalized, config: .default, isAtWork: true), "at work: \(text)")
        #expect(!StopPhrases.isStop(normalized: normalized, config: .default, isAtWork: false), "at rest: \(text)")
    }

    @Test("overheard phone sentence does not become a bare stop or media pause without the name")
    func overheardPhoneSentenceDoesNotStopBare() {
        let text = "para que o meu telefone está tocando"
        #expect(!StopPhrases.stopsTheAssistant(text))
        #expect(!MediaCommands.isMediaPause(words: TextNormalizer.words(TextNormalizer.normalize(text))))
        #expect(decide(text).intent == nil)
    }

    @Test(arguments: [
        ("volta para o Notas e pausa a música", ScreenIntent.media(.pause)),
        ("pausa o vídeo e volta para o Notas", .media(.pause)),
        ("abre o Notas e depois aumenta o volume", .volume(steps: 2)),
        ("volta pro Notas e muta", .mute),
    ])
    func openingAnAppAndASystemKeyCloseTogether(_ text: String, _ intent: ScreenIntent) {
        let decision = decide(text)
        #expect(decision.route == .local)
        #expect(decision.intent == intent)
        #expect(decision.actions.count == 1)
        guard case .openApplication = decision.actions.first else {
            Issue.record("expected the app to open, got \(decision.actions)")
            return
        }
    }

    @Test(arguments: [
        ("volume em 50 e abre o Notas", ["volume-50", "Notas"]), ("volume em 50, e abre o Notas", ["volume-50", "Notas"]),
        ("abre o Notas e põe o volume em 50", ["Notas", "volume-50"]), ("set the volume to 50, and open Notas", ["volume-50", "Notas"]),
        ("open Notas and set the volume to 50", ["Notas", "volume-50"]),
    ])
    func theVolumeAndAnAppCloseTogether(_ text: String, _ asked: [String]) {
        let decision = decide(text)
        #expect(decision.route == .local && decision.remainder == nil)
        #expect(decision.actions.map { action in
            switch action {
            case let .press(keys): keys.key
            case let .openApplication(name): name
            default: ""
            }
        } == asked)
    }

    @Test(arguments: [
        "volume em 50 e abre o Notas e escreve oi", "não põe o volume em 50 e abre o Notas", "volume 20 da coleção e abre o Notas",
        "abre o Notas e aumenta o volume em 10", "abre o Notas e põe o volume em 50?", "escreve volume em 50 e abre o Notas",
    ])
    func whatOnlyLooksLikeThemIsNotDoneTogether(_ text: String) {
        #expect(!decide(text).actions.contains { if case let .press(keys) = $0 { keys.systemSetting != nil } else { false } })
    }

    @Test(arguments: [
        "volta para o Notas e coloca em tela cheia", "abre o Notas e dá play na música",
        "volta para o Notas e pula 10 segundos", "abre o Notas e escreve uma lista",
    ])
    func whatNeedsTheNewScreenStaysWithThePlanner(_ text: String) {
        #expect(decide(text).intent == nil)
    }
}
