import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The screen as the factory asks for it, changed by a test between two requests.
private final class Screen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ScreenOutOfReach?

    init(_ value: ScreenOutOfReach? = nil) { self.value = value }

    var reason: ScreenOutOfReach? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Refuses the first request as a server that does not take one of its settings would, and the screen locks meanwhile.
private final class LocksWhileRefusing: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let screen: Screen
    private var count = 0

    init(_ screen: Screen) { self.screen = screen }

    var requests: Int { lock.withLock { count } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw VersaillesError.unsupported("send") }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        lock.withLock { count += 1 }
        screen.reason = .locked
        return AsyncThrowingStream { $0.finish(throwing: VersaillesError.http(status: 400, bodyPreview: "unsupported value")) }
    }
}

/// Counts the connections opened ahead of a request.
private final class CountingWarmUps: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var warmUps: Int { lock.withLock { count } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw VersaillesError.unsupported("send") }
    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> { AsyncThrowingStream { $0.finish() } }
    func warmUp(host: String, port: Int) async { lock.withLock { count += 1 } }
}

/// Counts how often what was saved is read.
private actor CountingSecrets: SecretStore {
    private let store = InMemorySecretStore()
    private(set) var reads = 0

    func secret(for ref: SecretRef) async throws -> Secret? {
        reads += 1
        return try await store.secret(for: ref)
    }

    func setSecret(_ secret: Secret, for ref: SecretRef) async throws { try await store.setSecret(secret, for: ref) }
    func removeSecret(for ref: SecretRef) async throws { try await store.removeSecret(for: ref) }
}

@Suite("A screen out of reach holds every request to a model")
struct ScreenGuardedRequestTests {
    private static func factory(
        for entry: ConfiguredProvider, screen: Screen, transport: any HTTPTransport
    ) async throws -> ProviderRegistry {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("chave-inventada"), for: #require(entry.secretRef))
        let factory = ProviderFactory(secretStore: secrets, transport: transport, platformFactories: .decisions,
                                      screenOutOfReach: { screen.reason })
        return await factory.build(configuration: ProvidersConfiguration(providers: [entry])).registry
    }

    private static func text(from generator: any GeneratorProvider) async throws {
        let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("um texto inventado")])])
        for try await _ in generator.generate(request) {}
    }

    @Test(arguments: [ConfiguredProvider.jev(), .geminiDecision(), .openCodeDecision(), .quebraGalhoDecision()])
    func aDecisionIsNotSent(_ entry: ConfiguredProvider) async throws {
        let transport = MockHTTPTransport()
        let registry = try await Self.factory(for: entry, screen: Screen(.locked), transport: transport)
        let provider = try #require(await registry.decisionProvider(requiring: [.decisionChoice]))

        await #expect(throws: ScreenOutOfReach.locked) {
            try await provider.decide(DecisionRequest(
                evidence: [NamedEvidence(key: "screen", value: .text("tela inventada"))],
                questions: ["addressed": DecisionQuestion(instructions: "É um pedido?", kind: .noul)]))
        }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test(arguments: [ConfiguredProvider.openAI(), .gemini(), .anthropic()], ScreenOutOfReach.allCases)
    func textIsNotAskedFor(_ entry: ConfiguredProvider, reason: ScreenOutOfReach) async throws {
        let transport = MockHTTPTransport()
        let registry = try await Self.factory(for: entry, screen: Screen(reason), transport: transport)
        let generator = try #require(await registry.generatorProvider(requiring: [.textGeneration]))

        await #expect(throws: reason) { try await Self.text(from: generator) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func theSecondTryAfterARefusedSettingIsNotSentOnceTheScreenLocked() async throws {
        var entry = ConfiguredProvider.openAI()
        // What a model takes is remembered by its name, for the whole process.
        entry.model = "modelo-da-tela-coberta"
        let screen = Screen()
        let transport = LocksWhileRefusing(screen)
        let registry = try await Self.factory(for: entry, screen: screen, transport: transport)
        let generator = try #require(await registry.generatorProvider(requiring: [.textGeneration]))

        await #expect(throws: ScreenOutOfReach.locked) { try await Self.text(from: generator) }
        #expect(transport.requests == 1)
    }

    @Test(arguments: [ConfiguredProvider.openAI(), .gemini(), .anthropic()])
    func noConnectionIsOpenedAhead(_ entry: ConfiguredProvider) async throws {
        let transport = CountingWarmUps(), screen = Screen(.locked)
        let registry = try await Self.factory(for: entry, screen: screen, transport: transport)
        let generator = try #require(await registry.generatorProvider(requiring: [.textGeneration]))

        await generator.warmUp()
        #expect(transport.warmUps == 0)
        screen.reason = nil
        await generator.warmUp()
        #expect(transport.warmUps == 1)
    }

    @Test func theTokenOfAnAccountIsNotReadForARequestThatDoesNotLeave() async throws {
        let entry = ConfiguredProvider.chatGPTSubscription()
        let secrets = CountingSecrets(), transport = MockHTTPTransport()
        try await secrets.setSecret(Secret("sessao-inventada"), for: #require(entry.secretRef))
        let factory = ProviderFactory(secretStore: secrets, transport: transport, screenOutOfReach: { .locked })
        let registry = await factory.build(configuration: ProvidersConfiguration(providers: [entry])).registry
        let generator = try #require(await registry.generatorProvider(requiring: [.textGeneration]))
        let readToBuild = await secrets.reads

        await #expect(throws: ScreenOutOfReach.locked) { try await Self.text(from: generator) }
        #expect(await secrets.reads == readToBuild)
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func aScreenWithinReachChangesNothing() async throws {
        let transport = MockHTTPTransport()
        let registry = try await Self.factory(for: .openAI(), screen: Screen(), transport: transport)
        let generator = try #require(await registry.generatorProvider(requiring: [.textGeneration]))

        // Nobody answers this address: what counts is that the request left.
        _ = try? await Self.text(from: generator)
        #expect(!transport.recordedRequests().isEmpty)
    }
}
