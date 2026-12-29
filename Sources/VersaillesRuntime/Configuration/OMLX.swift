import Foundation
import VersaillesCore
import VersaillesProviders

/// The person's own oMLX server, which this fork starts from (docs/fork.md): one address serves the decision, the text and the transcription.
extension ConfiguredProvider {
    /// oMLX on this Mac, on the port of `ds4f-mac`.
    static let oMLXServer = URL(string: "http://127.0.0.1:18372/v1")!

    /// On this computer, or in the person's Tailscale network: such a server asks for no key.
    public var isOwnServer: Bool {
        isLoopbackBaseURL || baseURL?.scheme == "https" && baseURL?.host?.lowercased().hasSuffix(".ts.net") == true
    }

    /// Sent to such a server when no key was saved: the clients want one, and the server does not look at it.
    static let keyOfOwnServer = Secret("no-key-needed")

    static func oMLXDecision(at server: URL = oMLXServer) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "jev"), type: .jev, displayName: "d3-mini (oMLX)",
            capabilities: [.decisionNoul, .decisionChoice, .decisionScore, .textInput], priority: 100, enabled: true,
            baseURL: server, model: "d3-mini", secretRef: SecretRef(name: "provider.jev.apiKey"), limits: ProviderLimits(timeoutSeconds: 10))
    }

    static func oMLXText(at server: URL = oMLXServer) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "ds4f"), type: .openAICompatible, displayName: "ds4f (oMLX)",
            capabilities: [.textInput, .imageInput, .textGeneration, .streamingOutput], priority: 95, enabled: true,
            baseURL: server, model: "ds4f:versailles", secretRef: nil, limits: ProviderLimits(timeoutSeconds: 60),
            options: ["localServer": "lmstudio"])
    }

    static func oMLXSpeech(at server: URL = oMLXServer) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "openai-stt"), type: .openAISpeech, displayName: "Whisper (oMLX)",
            capabilities: [.speechToText, .audioInput], priority: 100, enabled: true,
            // This client adds "/v1" itself.
            baseURL: server.deletingLastPathComponent(), model: "whisper-turbo", secretRef: nil, limits: ProviderLimits(timeoutSeconds: 60),
            options: ["locales": "ja-JP,en-US"])
    }
}

public extension ProvidersConfiguration {
    /// What a new installation starts with: only the person's own server, and the voice of the Mac.
    static var oMLX: ProvidersConfiguration {
        ProvidersConfiguration(providers: [.oMLXDecision(), .oMLXText(), .appleSpeech(), .oMLXSpeech()])
    }
}
