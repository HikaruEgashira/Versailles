import Foundation
import Testing
@testable import VersaillesCore

/// The recognizer read a sound that ends in a voice still going (`Transcript.lastWordMayGoOn`).
@Suite struct LiveSpeechCutWordTests {
    private struct Catalog: FastPathApplicationResolving {
        var names: [String]
        func application(_ name: String) -> FastPathApplication? { FastPathApplication(displayName: name, bundleID: "com.example.\(name)") }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }.flatMap(application)
        }
        /// "man" and "calcu" are near enough of a name to be read as it.
        func resolveApplication(named name: String) -> FastPathApplication? {
            resolveExactApplication(named: ["man": "Mail", "calcu": "Calculadora"][name] ?? name)
        }
        func isApplicationNameContinued(_ name: String) -> Bool? {
            names.contains { TextNormalizer.normalize($0).hasPrefix(TextNormalizer.normalize(name) + " ") }
        }
    }
    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }
    private static let installed = ["Mail", "Terminal", "Calculadora", "Calendário", "Notas", "Google Chrome"]

    private struct Speech {
        let clock = TestClock()
        var live: LiveSpeechCoordinator
        init(_ names: [String]) {
            let clock = clock
            live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog(names: names)), applicationNames: { names }, now: { clock.instant })
        }
        /// What is asked for once `text` rested.
        mutating func hear(_ text: String, cut: Bool = true, paused: Bool = false, for rest: Duration = LiveSpeechSegmenter.stabilityDelay) -> [String] {
            var partial = Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                     providerID: "parakeet-local", endsSegment: paused)
            partial.lastWordMayGoOn = cut
            let requests = live.ingest(partial)
            clock.instant += rest
            return (requests + live.poll()).compactMap { if case let .immediate(order) = $0.kind { order.text } else { nil } }
        }
    }

    /// Measured on 26/12/2026: "volta para o to", with "po" still to come, was read as "volta para o fim".
    @Test func theEndReadInACutWordDoesNotScroll() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Volta para o fim.") == [])
        #expect(speech.hear("Volta para o topo.", cut: false, paused: true).count == 1)
    }

    @Test(arguments: ["Abre o man", "Abre o calcu", "Vai para o topo", "Rola até o fim", "Pausa"])
    func aRequestThatEndsInAWordThatMayGoOnWaits(_ said: String) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said) == [])
    }

    @Test(arguments: ["Abre o man", "Vai para o topo", "Rola até o fim"])
    func thePauseEndsTheWord(_ said: String) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said) == [])
        #expect(speech.hear(said, cut: false, paused: true).count == 1)
        var quiet = Speech(Self.installed)
        #expect(quiet.hear(said, for: LiveSpeechSegmenter.pauseDelay).count == 1, "no new word for that long is a pause too")
    }

    @Test(arguments: ["Rola para baixo", "Rola para cima", "Vai para o fim da página", "Pausa a música", "Pause the video", "Abre o Notas", "Abre o Calendário", "Versailles abre o Google Chrome"])
    func aWholeWordActsAtOnce(_ said: String) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said).count == 1)
    }

    @Test func aNameThatAnotherOneBeginsWithWaits() {
        var speech = Speech(Self.installed + ["Notability", "Mailspring"])
        #expect(speech.hear("Abre o Mail") == [])
        #expect(speech.hear("Abre o Mail e rola para baixo").count == 2, "another request came after it")
        var notes = Speech(Self.installed + ["Notability"])
        #expect(notes.hear("Abre o Notas").count == 1, "Notability does not begin with Notas")
    }

    /// The sentence of the video, in one breath.
    @Test func aSideActsAtOnce() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Abre o Terminal na").count == 1)
        #expect(speech.hear("Abre o Terminal na direita").count == 1)
        #expect(speech.hear("Abre o Terminal na direita e depois abre a Calculadora na").count == 1)
        #expect(speech.hear("Abre o Terminal na direita e depois abre a Calculadora na esquerda").count == 1)
    }

    /// Nothing after the "e" can be read as a request yet.
    @Test(arguments: [("Abre o Notas e", "Abre o Notas"), ("Abre o Google Chrome e cri", "Abre o Google Chrome"), ("Open Notas and create", "Open Notas"),
                      ("Pausa a música e além", "Pausa a música"), ("Aumenta o volume e a", "Aumenta o volume"), ("Rola para baixo e", "Rola para baixo"),
                      ("Coloca em tela cheia e pa", "Coloca em tela cheia"), ("Vai para o topo e", "Vai para o topo")])
    func anotherRequestBegunEndsTheOneBefore(_ said: (all: String, first: String)) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said.all) == [said.first])
    }

    @Test func theOtherRequestRunsWhenItIsRead() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Abre o Notas e") == ["Abre o Notas"])
        #expect(speech.hear("Abre o Notas e rola para") == [])
        #expect(speech.hear("Abre o Notas e rola para baixo") == ["rola para baixo"])
    }

    @Test(arguments: ["Avança vinte e", "Toca a música e", "Abre o not e", "Aumenta o volume em vinte e", "Fecha o Notas e", "Escreve bom dia e", "Abre a loja e", "e"])
    func whatMayGoOnAfterTheJointWaits(_ said: String) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said) == [])
    }

    /// A name with the joint inside.
    @Test func aNameThatGoesOnAfterTheJointWaits() {
        var speech = Speech(Self.installed + ["Notas e Listas"])
        #expect(speech.hear("Abre o Notas e") == [])
    }

    @Test func aRecognizerThatDoesNotSayActsAsBefore() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Vai para o topo", cut: false).count == 1)
    }

    @Test func onlyTheMacsRecognizersRestForLess() {
        #expect(["apple-speech", "parakeet-local", "windows-parakeet"].map(LiveSpeechSegmenter.stabilityDelay(writtenBy:))
            == [.milliseconds(150), .milliseconds(150), .milliseconds(300)])
    }

    @Test func theMarkIsNeverWrittenDown() throws {
        var partial = Transcript(id: UUID(), text: "abre", isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "parakeet-local")
        partial.lastWordMayGoOn = true
        #expect(try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(partial)).lastWordMayGoOn == false)
    }
}
