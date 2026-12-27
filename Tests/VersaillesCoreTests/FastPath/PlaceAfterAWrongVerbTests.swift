import Foundation
import Testing
@testable import VersaillesCore

/// "Abre o Terminal na direita" written as "Abriu terminal na direita": the whole sentence says that the verb is an order. While
/// it is still being said it may be a complaint: "abriu o Notas na direita, eu pedi na esquerda".
@Suite struct PlaceAfterAWrongVerbTests {
    private struct Catalog: FastPathApplicationResolving {
        static let names = ["Terminal", "Calculadora", "Notas", "Safari"]
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
                .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
        }
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    }
    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    private static let engine = FastPathEngine(appResolver: Catalog())

    /// What is asked for with a pause after each word, and then with the whole sentence.
    private func asked(_ text: String, origin: RequestOrigin = .shortcut) -> (opened: [String], early: [String], final: [String]) {
        let clock = TestClock()
        var live = LiveSpeechCoordinator(fastPath: Self.engine, applicationNames: { Catalog.names }, now: { clock.instant })
        func heard(_ said: String, isFinal: Bool = false) -> Transcript {
            Transcript(id: UUID(), text: said, isFinal: isFinal, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "parakeet-local",
                       origin: origin, endsSegment: !isFinal)
        }
        func orders(_ requests: [LiveSpeechRequest]) -> [String] {
            requests.map {
                switch $0.kind {
                case let .immediate(order), let .clauseTurn(order), let .finalTurn(order): order.text
                default: "\($0.kind)"
                }
            }
        }
        let words = text.split(separator: " ")
        var early: [LiveSpeechRequest] = []
        for count in 1...words.count {
            early += live.ingest(heard(words.prefix(count).joined(separator: " "))) + live.poll()
            clock.instant += LiveSpeechSegmenter.pauseDelay
            early += live.poll()
        }
        return (early.compactMap { $0.application?.displayName }, orders(early), orders(live.ingest(heard(text, isFinal: true))))
    }

    @Test(arguments: [
        ("Abreu o terminal na direita.", "Abre o terminal na direita."), ("Abriu terminal na direita.", "Abre terminal na direita."),
        ("abri o terminal em cima à direita", "abre o terminal em cima à direita"), ("Abriu o terminal embaixo", "Abre o terminal embaixo"),
        ("Abriu o terminal em cima.", "Abre o terminal em cima."), ("Abriu o terminal na direita, por favor.", "Abre o terminal na direita, por favor."),
        ("Abriu o terminal na direita, tá.", "Abre o terminal na direita, tá."), ("Abriu o terminal na direita please", "Abre o terminal na direita please"),
        ("Abriu o terminal embaixo por favor", "Abre o terminal embaixo por favor"),
        ("Abriu o terminal na direita e a calculadora na esquerda.", "Abre o terminal na direita e a calculadora na esquerda."),
        ("Abriu o terminal na direita e abre a calculadora embaixo, por favor.", "Abre o terminal na direita e abre a calculadora embaixo, por favor."),
    ])
    func theWholeSentenceSaysItIsAnOrder(_ said: String, _ order: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase] {
            #expect(asked(said, origin: origin).final == [order])
            #expect(asked(said, origin: origin).opened == [], "not before the end")
        }
    }

    static let told = [", eu pedi na esquerda", " e travou", ", mas era o Safari", " e apagou tudo", " e enviou a mensagem", ". Ele fechou depois", " ontem",
                       " sozinho", " sem eu pedir", " em vez da esquerda", " da tela do João", " do Notas", "?", ", tá?", ", obrigado", " e a calculadora",
                       " e a calculadora na esquerda e travou", ", não, na esquerda", " de novo", " e abre o Safari"]

    @Test(arguments: ["Abriu o Notas na direita", "Abreu o Notas na direita", "Abri o Notas embaixo", "Abriu o Notas em cima"], told)
    func whatIsToldIsNoOrder(_ opening: String, _ rest: String) {
        let said = opening + rest
        for origin in [RequestOrigin.shortcut, .wakePhrase] {
            let heard = asked(said, origin: origin)
            #expect(!heard.opened.contains("Notas"), "\(said): \(heard.early)")
            #expect((heard.early + heard.final).allSatisfy { !$0.lowercased().contains("abre o notas") }, "\(said): \(heard.early) \(heard.final)")
        }
        let atAPause = RequestAtAPause(fastPath: Self.engine, applicationNames: { Catalog.names }, locale: "pt-BR")
        let words = said.split(separator: " ")
        for count in 1...words.count {
            let begun = words.prefix(count).joined(separator: " ")
            #expect(!atAPause.mayRun(begun), "\(begun)")
            #expect(atAPause.mayRunAlready(in: begun, after: [])?.lowercased().contains("notas") != true, "\(begun)")
        }
    }

    /// Somebody called so, other endings of the verb, no place or no whole name.
    @Test(arguments: ["Abreu, o terminal na direita", "Abriu, o terminal na direita", "Abrem o terminal na direita",
                      "Abria o terminal na direita", "Abres o terminal na direita", "Abril terminal na direita", "Abriu o terminal", "Abriu terminal na",
                      "Abriu a loja na esquerda", "Abriu o termina na direita", "Ele abriu o terminal na direita"])
    func theseStayAsTheyWereSaid(_ said: String) {
        #expect(asked(said).final == [said])
        #expect(asked(said).early == [])
    }

    /// Nobody called for these words.
    @Test func anOpenMicrophoneHearsThePast() {
        #expect(asked("Abriu o terminal na direita", origin: .openMicrophone).final == ["Abriu o terminal na direita"])
    }
}
