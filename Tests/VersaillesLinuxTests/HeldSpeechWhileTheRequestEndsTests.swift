import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// What is said with the shortcut held while the request before still ends: it is kept, done in its turn, and asked about first
/// when it waited too long.
extension HoldToTalkTests {
    /// How loud each piece of 10 ms was inside the multipart file part's WAV data chunk.
    private static func pieces(sentBy app: App) throws -> [Int16] {
        let request = try #require(app.transport.recordedRequests().last)
        let body = try #require(request.body)
        let contentType = try #require(request.headers.first { $0.key.lowercased() == "content-type" }?.value)
        let boundary = try #require(contentType.components(separatedBy: "boundary=").last)
        let partMark = Data("Content-Disposition: form-data; name=\"file\"".utf8)
        let partStart = try #require(body.range(of: partMark)).upperBound
        let headerEnd = try #require(body.range(of: Data("\r\n\r\n".utf8), in: partStart..<body.endIndex)).upperBound
        let partEnd = try #require(body.range(of: Data("\r\n--\(boundary)".utf8), in: headerEnd..<body.endIndex)).lowerBound
        let wav = body[headerEnd..<partEnd]
        let waveHeader = try #require(wav.range(of: Data("WAVE".utf8))).upperBound
        let mark = try #require(wav.range(of: Data("data".utf8), in: waveHeader..<wav.endIndex)).upperBound
        let count = wav[mark..<mark + 4].reversed().reduce(0) { $0 << 8 | Int($1) }
        let bytes = [UInt8](wav[(mark + 4)...].prefix(count))
        return stride(from: 0, to: bytes.count - 1, by: 320).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
    }
    private static let said: Int16 = 12_000
    /// Ten milliseconds each. The press is the real clock's now (``App/pressesNow()``), and the pipeline keeps what it heard only up to a
    /// quarter second past the moment it finishes (`VoiceAtTheRelease.limit`): a longer one would be cut by the clock, not by the app.
    private static let heldPieces = 25
    private static var heldNanos: UInt64 { UInt64(heldPieces) * 10_000_000 }

    /// The request before takes its time in the hands: what the person says meanwhile is kept, and heard whole after it.
    @Test func whatWaitsForItsTurnIsHeardWhole() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.hands.gate.shut()
        defer { app.hands.gate.open() }
        let before = Task { await app.assembly.submitText("abra a calculadora") }
        try await comes("it is being done") { app.hands.gate.isReached }
        // The press is after the request began, as a real one is: the request's start leaves what came before it out of the hold.
        app.pressesNow()
        app.assembly.tail.beginAtThePress(at: app.press)
        app.assembly.listening.holdBegins()
        await app.assembly.listening.openAhead(WindowsHoldToTalk.inputOfARequest)
        app.say([Int16](repeating: Self.said, count: Self.heldPieces))
        try await comes("all the pieces are kept") {
            app.assembly.listening.heldUntil.map { $0 >= app.press + Self.heldNanos } == true
        }
        app.assembly.tail.endAtTheRelease(at: app.press + Self.heldNanos)
        app.assembly.listening.holdEnds()
        let waits = Gate()
        waits.shut()
        defer { waits.open() }
        async let listens = app.assembly.listenForTheBar(held: true, inTurn: { end in
            await waits.isPassed()
            await end()
            return true
        })
        try await comes("it waits") { waits.isReached }
        waits.open()
        app.hands.gate.open()
        await before.value
        _ = await listens
        await app.assembly.finishHeldUtterance()
        try await comes("both were done") { await app.hands.actions.count == 2 }
        #expect(try Self.pieces(sentBy: app).count { $0 == Self.said } == Self.heldPieces, "from its first word to its last")
        try await app.rests()
        await app.end()
    }

    /// Nobody spoke to a bar that only opened: the request goes on, and nothing listens.
    @Test func aBarOpenedOverARequestLeavesItAlone() async throws {
        let app = try await App(hears: "abra a calculadora"), missed = OSAllocatedUnfairLock(initialState: 0), asked = OSAllocatedUnfairLock(initialState: 0)
        app.assembly.followTheHands()
        app.assembly.whenWordsAreMissed { missed.withLock { $0 += 1 } }
        app.hands.gate.shut()
        defer { app.hands.gate.open() }
        let before = Task { await app.assembly.submitText("abra a calculadora") }
        try await comes("it is being done") { app.hands.gate.isReached }
        let listens = await app.assembly.listenForTheBar(inTurn: { _ in asked.withLock { $0 += 1 }; return false })
        #expect(!listens)
        #expect(asked.withLock { $0 } == 1)
        #expect(missed.withLock { $0 } == 0)
        try await app.isClosed()
        #expect(!app.assembly.voiceSession.isOpening)
        #expect(await app.assembly.currentSession()?.state == .acting)
        app.hands.gate.open()
        await before.value
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    /// Said so long ago that the screen is another: it is shown, and done only with a yes.
    @Test("what waited too long is asked about", arguments: [true, false]) func whatWaitedTooLong(isWanted: Bool) async throws {
        let app = try await App(hears: "abra a calculadora", ago: 60, allows: isWanted)
        try await app.press(before: .session) {
            try await comes("the microphone opens by itself") { app.microphone.isOpen }
            app.say()
            app.keys(.released, at: 2_000)
        }
        try await comes("it asks") { !app.overlay.recordedConfirmationRequests().isEmpty }
        try await app.rests()
        #expect(app.overlay.recordedConfirmationRequests().map { $0.onScreen.contains("abra a calculadora") } == [true])
        #expect(await app.hands.actions.count == (isWanted ? 1 : 0))
        await app.end()
    }

    /// A request is in the way of the hold: the bar waits in line for its end, keeps what was said, and runs it whole afterwards.
    @Test func theKeysOfTheBarWaitInLineForTheRequest() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.hands.gate.shut()
        defer { app.hands.gate.open() }
        let before = Task { await app.assembly.submitText("abra a calculadora") }
        try await comes("it is being done") { app.hands.gate.isReached }
        app.assembly.followTheHands()
        // The press is after the request began, as a real one is: the request's start leaves what came before it out of the hold.
        app.pressesNow()
        app.assembly.tail.beginAtThePress(at: app.press)
        app.assembly.listening.holdBegins()
        await app.assembly.listening.openAhead(WindowsHoldToTalk.inputOfARequest)
        try await comes("the microphone opens") { app.microphone.isOpen }
        app.say([Int16](repeating: Self.said, count: Self.heldPieces))
        try await comes("all the pieces are kept") {
            app.assembly.listening.heldUntil.map { $0 >= app.press + Self.heldNanos } == true
        }
        let pressed = Task { await app.assembly.listenForTheBar(held: true, inTurn: { end in
            await end()
            return true
        }) }
        try await comes("it is in line") { app.assembly.voiceSession.isOpening }
        app.assembly.tail.endAtTheRelease(at: app.press + Self.heldNanos)
        app.assembly.listening.holdEnds()
        #expect(await app.assembly.currentSession()?.state == .acting, "the request goes on")
        app.hands.gate.open()
        await before.value
        let listens = await pressed.value
        #expect(listens)
        await app.assembly.finishHeldUtterance()
        try await comes("both were done") { await app.hands.actions.count == 2 }
        #expect(try Self.pieces(sentBy: app).count { $0 == Self.said } == Self.heldPieces, "from its first word to its last")
        try await app.rests()
        await app.end()
    }

    /// Locking the screen on Linux drops held speech so unlocking does not run what was said before.
    @Test func lockingTheScreenDropsHeldSpeech() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.hands.gate.shut()
        defer { app.hands.gate.open() }
        let before = Task { await app.assembly.submitText("abra a calculadora") }
        try await comes("it is being done") { app.hands.gate.isReached }
        app.assembly.tail.beginAtThePress(at: app.press)
        app.assembly.listening.holdBegins()
        await app.assembly.listening.openAhead(WindowsHoldToTalk.inputOfARequest)
        app.say([Int16](repeating: Self.said, count: 40))
        try await comes("what was said is kept") {
            app.assembly.listening.heldUntil.map { $0 >= app.press + 400_000_000 } == true
        }
        app.assembly.tail.endAtTheRelease(at: app.press + 400_000_000)
        app.assembly.listening.holdEnds()
        let dropsBefore = app.assembly.listening.holdDrops
        await app.assembly.personLeft()
        #expect(app.assembly.listening.heldUntil == nil)
        #expect(app.assembly.listening.holdDrops == dropsBefore + 1)
        await app.assembly.personReturned()
        app.hands.gate.open()
        await before.value
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }
}
