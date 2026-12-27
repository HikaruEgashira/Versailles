import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

extension ScreenOutOfReach: RefusalToSend {}

/// Asks about the screen before every request to a model, each new try included: while the app waited, the screen may
/// have locked, and a request built from what was read before must not leave.
struct ScreenGuardedTransport: HTTPTransport {
    let base: any HTTPTransport
    let outOfReach: @Sendable () -> ScreenOutOfReach?

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if let reason = outOfReach() { throw reason }
        return try await base.send(request)
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        if let reason = outOfReach() { return AsyncThrowingStream { $0.finish(throwing: reason) } }
        return base.stream(request)
    }

    /// Nothing is sent by it, but no connection is opened either.
    func warmUp(host: String, port: Int) async {
        guard outOfReach() == nil else { return }
        await base.warmUp(host: host, port: port)
    }
}

/// The token of an account is read, and may be renewed over the network, before the request it is for.
struct ScreenGuardedTokens: ChatGPTTokenSource {
    let base: any ChatGPTTokenSource
    let outOfReach: @Sendable () -> ScreenOutOfReach?

    func accessToken() async throws -> Secret {
        if let reason = outOfReach() { throw reason }
        return try await base.accessToken()
    }

    func reject(_ access: Secret) async { await base.reject(access) }
}
