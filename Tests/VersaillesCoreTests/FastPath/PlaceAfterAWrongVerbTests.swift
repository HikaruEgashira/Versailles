import Foundation
import Testing
@testable import VersaillesCore

/// "Abre o Terminal na direita" written as "Abriu terminal na direita": with a place for the window after it, the verb is an order.
@Suite struct PlaceAfterAWrongVerbTests {
    private struct Catalog: FastPathApplicationResolving {
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            ["Terminal", "Calculadora", "Notas"].first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
                .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
        }
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    }
    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    /// The applications opened while the person still speaks.
    private func opened(_ text: String, origin: RequestOrigin = .shortcut) -> [String] {
        let clock = TestClock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { ["Terminal", "Calculadora", "Notas"] },
                                         now: { clock.instant })
        var requests = live.ingest(Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                              providerID: "parakeet-local", origin: origin))
        clock.instant += LiveSpeechSegmenter.stabilityDelay
        requests += live.poll()
        return requests.compactMap { $0.application?.displayName }
    }

    @Test(arguments: ["Abreu o terminal na direita.", "Abriu terminal na direita.", "Abriu o terminal na esquerda", "abri o terminal em cima à direita"])
    func aPlaceMakesItAnOrder(_ text: String) {
        #expect(opened(text) == ["Terminal"])
        #expect(opened(text, origin: .wakePhrase) == ["Terminal"])
    }

    @Test func theNextWindowGoesOnWithIt() {
        #expect(opened("Abriu o terminal na direita e a calculadora na esquerda") == ["Terminal", "Calculadora"])
    }

    /// Nobody called for these words.
    @Test func anOpenMicrophoneHearsThePast() {
        #expect(opened("Abriu o terminal na direita", origin: .openMicrophone) == [])
    }

    @Test(arguments: ["Abriu o terminal", "Abriu terminal na", "Abriu a loja na esquerda", "Abriu o terminal na direita ontem",
                      "Abriu o terminal na direita?", "Abriu o termina na direita", "Abril terminal na direita"])
    func withNoPlaceOrNoWholeNameItWaits(_ text: String) {
        #expect(opened(text) == [])
    }
}
