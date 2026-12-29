#if os(Linux)
import Foundation
import FoundationNetworking
import Testing
@testable import VersaillesProviders
import VersaillesTestServer

/// The crash itself needs a secure server and the libcurl of a new Ubuntu. What avoids it is seen anywhere: no used session goes away.
@Suite("Sessions that stay on Linux")
struct KeptSessionsTests {
    private final class Listener: NSObject, URLSessionDataDelegate, @unchecked Sendable {}

    @Test("A session let go stays, and who listened to it does not")
    func aSessionLetGoStays() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        weak var listener: Listener?
        let used = {
            let own = Listener()
            listener = own
            return URLSession(configuration: .ephemeral, delegate: own, delegateQueue: nil)
        }()
        _ = try await used.data(from: server.url("/size"))
        #expect(!KeptSessions.shared.holds(used))
        used.letGo()
        #expect(KeptSessions.shared.holds(used))
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while listener != nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(listener == nil)
    }

    /// `SpareSessions` holds it, to be used again.
    @Test("The session of a transport stays when it goes away")
    func theSessionOfATransportStays() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        var transport: URLSessionTransport? = URLSessionTransport(keepAlive: nil)
        _ = try await transport?.send(HTTPRequest(url: server.url("/size")))
        weak let connections = transport?.live.current
        weak let session = transport?.live.current.session
        transport = nil
        // Whoever told the end of the answer may still hold it.
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while connections != nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(connections == nil)
        #expect(session != nil)
    }
}
#endif
