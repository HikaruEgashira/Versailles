import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// The router of the app has what the Mac's `InvokedRouter` has. What it leaves out falls to a default of the protocol, which
/// no compiler tells.
@Suite struct WindowsInvokedRouterTests {
    private static let front = AppRef(bundleID: "org.example.Ardia", name: "Ardia", pid: 4_242)
    private static let screen = AccessibilitySnapshot(app: front, elements: [], capturedAt: Date(timeIntervalSince1970: 0))

    private struct Applications: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            TextNormalizer.normalize(name) == "ardia" ? FastPathApplication(displayName: "Ardia", bundleID: "org.example.Ardia") : nil
        }
    }

    private struct WindowMenu: MenuCommandPressing {
        func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome { .notPressed }
        func pressMenuItem(
            titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
        ) async -> MenuCommandOutcome { .pressed }
    }

    private func router(_ generator: FakeGeneratorProvider? = nil, menu: WindowMenu? = nil) -> WindowsInvokedRouter {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: Applications()), generator: generator)
        engine.citedApplications = CitedApplicationFinder(applications: Applications(), openBundleIDs: { ["org.example.Ardia"] })
        engine.menuCommand = menu
        return WindowsInvokedRouter(engine: engine, agent: AgentProcessIdentity(pids: [1], bundleIDPrefixes: ["dev.versailles"]))
    }

    @Test("A window that was put in its half leaves nothing to run, and nothing to explain", arguments: [
        "põe o Ardia na esquerda", "põe essa janela na direita", "put Ardia on the left",
    ])
    func placesTheFrontWindow(_ request: String) async throws {
        let now = Date(timeIntervalSince1970: 0)
        let transcript = Transcript(id: UUID(), text: request, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                    providerID: FastPathEngine.typedProviderID, origin: .typed)
        let route = try await router(menu: WindowMenu()).route(
            transcript: transcript, context: RoutingContext(snapshot: Self.screen, sessionOpen: true))
        guard case let .local(steps, reply) = route else { Issue.record("not local: \(route)"); return }
        #expect(steps.isEmpty && reply == nil)
    }

    @Test("What is left after opening something takes the way with no model, through the app's router",
          arguments: ["coloca em tela cheia", "avança 10 segundos", "skip ahead 10 seconds in the video"])
    func leftoverHasALocalPath(_ words: String) throws {
        let app: any TurnRouter = router()
        let leftovers = try #require(app as? any LeftoverRouting)
        let now = Date(timeIntervalSince1970: 0)
        #expect(leftovers.hasLocalPath(Transcript(id: UUID(), text: words, isFinal: true, locale: "pt-BR", startedAt: now,
                                                  updatedAt: now, providerID: FastPathEngine.typedProviderID, origin: .typed)))
    }

    @Test("What is told names what there is on this system")
    func namesWhatThereIs() {
        #expect(WindowsOverlay.asCalledHere("Conecte um em Ajustes › Provedores.") == "Conecte um em Configurações › Provedores.")
        #expect(WindowsOverlay.asCalledHere("No celular, abra Ajustes › Wi-Fi.") == "No celular, abra Ajustes › Wi-Fi.")
        for language in ["pt-BR", "en-US"] {
            for place in WindowPlace.allCases { #expect(!SpokenMessages.windowNotPlaced(place, preferredLanguages: [language]).contains("macOS")) }
        }
    }

    @Test("A text there is can be written again, gone on with and corrected by the text model")
    func writesAgain() async throws {
        func words(_ stream: (WindowsInvokedRouter) -> AsyncThrowingStream<String, Error>?) async throws -> String? {
            let generator = FakeGeneratorProvider(events: [.textDelta("O mar é azul."), .finished(GenerationUsage(model: "fake", total: .zero))])
            guard let stream = stream(router(generator)) else { return nil }
            var text = ""
            for try await piece in stream { text += piece }
            return text
        }
        let old = "O mar e azul."
        #expect(try await words { $0.directTextStream(instruction: "mais curto", rewriting: old, goingOn: false, locale: "pt-BR") } == "O mar é azul.")
        #expect(try await words { $0.directTextStream(instruction: "continua", rewriting: old, goingOn: true, locale: "pt-BR") } == "O mar é azul.")
        #expect(try await words { $0.directTextStream(instruction: "corrige", revising: old, isAgain: false, locale: "pt-BR") } == "O mar é azul.")
    }

    @Test("Linux's router reads requests seen done, skipping the extra call for 1, 2 and 3 parts")
    func readsSeenDoneOnLinux() async throws {
        let now = Date(timeIntervalSince1970: 0)
        let app: any TurnRouter = router()
        let reader = try #require(app as? any RequestReading)
        func ask(_ text: String) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                       providerID: FastPathEngine.typedProviderID, origin: .typed)
        }
        #expect(reader.seenDone(ask("faz 12 vezes 8")) != nil)
        #expect(reader.seenDone(ask("abre o Ardia e escreve bom dia")) != nil)
        #expect(reader.seenDone(ask("abre o Ardia, abre o example.com e clica em Continuar")) != nil)
        #expect(reader.seenDone(ask("abre o Ardia")) == nil)
        #expect(reader.seenDone(ask("para")) == nil)
    }
}
