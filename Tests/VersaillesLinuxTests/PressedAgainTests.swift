import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// The shortcut pressed again while the bar opens, and over what goes on already.
extension HoldToTalkTests {
    /// How loud each piece of 10 ms was that went to who writes it down.
    private static func pieces(sentBy app: App) throws -> [Int16] {
        let body = try #require(app.transport.recordedRequests().last?.body), mark = try #require(body.range(of: Data("data".utf8)))
        let count = body[mark.upperBound..<mark.upperBound + 4].reversed().reduce(0) { $0 << 8 | Int($1) }
        let bytes = [UInt8](body[(mark.upperBound + 4)...].prefix(count))
        return stride(from: 0, to: bytes.count - 1, by: 320).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
    }
    private static let first: Int16 = 9_000, second: Int16 = 12_000, between: Int16 = 5_000

    /// As GNOME tells of the keys: one message for each, and the bar on its way.
    @Test("pressed, let go and pressed again while the bar opens", arguments: [20, 200, 1_000] as [UInt64], [100, 600] as [UInt64])
    func pressedAgain(after gap: UInt64, heldFirst: UInt64) async throws {
        let app = try await App(hears: "abra a calculadora"), again = heldFirst + gap, up = again + 1_000
        try await app.press(before: .session) {
            try await eventually("the microphone opens by itself") { app.microphone.isOpen }
            app.keys(.released, at: heldFirst)
            app.keys(.pressed, at: again)
            app.say((0..<up / 10).map { $0 < heldFirst / 10 ? Self.first : $0 < again / 10 ? Self.between : Self.second })
            app.keys(.released, at: up)
        }
        try await app.acts()
        try await app.rests()
        #expect(app.transport.recordedRequests().count == 1, "one request")
        #expect(await app.hands.actions.count == 1)
        let heard = try Self.pieces(sentBy: app)
        #expect(heard.count { $0 == Self.second } == 100, "from its first word to its last")
        // A quick second press reaches back over the end of the tap.
        #expect(heard.count { $0 == Self.first } == (heldFirst < 300 ? min(10, max(0, 150 - Int(gap)) / 10) : Int(heldFirst) / 10), "a tap says nothing, and a hold is heard")
        // The end of a word goes a little past the release, and a word begins a little before the press. The rest is for somebody else.
        #expect(heard.count { $0 == Self.between } == min(gap, heldFirst < 300 ? 150 : 250 + 150) / 10)
        await app.end()
    }

    /// By the way of the extension, at the pace of a hand, with the bar opening at the first press and open by the second. A shell busy
    /// with the first bar reads the tap late, and says when it was.
    @Test("so it is by the extension, in the time of the hand", arguments: [20, 200, 1_000], [60, 400])
    func theExtensionTellsOfTheSecondPress(gap: Int, readAfter late: Int) async throws {
        let gnome = FakeShell(), app = try await App(hears: "abra a calculadora", shell: GnomeShell(bus: gnome.way))
        app.host.onAction = { [assembly = app.assembly] in assembly.heard($0) }
        let down = DispatchTime.now().uptimeNanoseconds / 1000
        let tapped = gnome.tell("gesture", #"{"phase":"pressed"}"#, lasts: .seconds(60), at: down)
        try await Task.sleep(for: .milliseconds(late))
        gnome.tell("gesture", #"{"phase":"released"}"#, about: tapped, at: down + 60_000)
        gnome.tell("field", #"{"state":"blank"}"#)
        try await eventually("the tap is over") { app.assembly.tail.releasedAt != nil }
        try await Task.sleep(for: .milliseconds(gap))
        let began = WindowsAudioInput.hostTimeNanos(), held = gnome.tell("gesture", #"{"phase":"pressed"}"#, lasts: .seconds(60))
        // Not the microphone of the tap, which may still be closing: what is said to that one is nobody's.
        try await eventually("the second press takes the microphone") { app.assembly.tail.releasedAt == nil && !app.assembly.voiceSession.isOpening }
        try await app.listens()
        try await Task.sleep(for: .milliseconds(600))
        app.microphone.hear([Int16](repeating: Self.second, count: 60), from: began)
        gnome.tell("gesture", #"{"phase":"released"}"#, about: held)
        try await app.acts()
        try await app.rests()
        #expect(app.transport.recordedRequests().count == 1)
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    /// The bar is there to type in, and nothing is written: a hold talks in its place, and a tap closes it.
    @Test("over an empty bar", arguments: [100, 1_000] as [UInt64]) func overAnEmptyBar(held: UInt64) async throws {
        let gnome = FakeShell(), app = try await App(hears: "abra a calculadora", shell: GnomeShell(bus: gnome.way))
        app.host.onAction = { [assembly = app.assembly] in assembly.heard($0) }
        gnome.tell("field", #"{"state":"blank"}"#)
        try await eventually("the app knows") { app.assembly.voiceSession.invocation.state.withLock { $0.hands }?.situation().tapCloses == true }
        app.keys(.pressed, at: 0)
        try await app.listens()
        if held > 300 { app.say([Int16](repeating: Self.second, count: Int(held) / 10)) }
        app.keys(.released, at: held)
        if held > 300 { try await app.acts() } else { try await app.isClosed() }
        try await app.rests()
        #expect(app.transport.recordedRequests().count == (held > 300 ? 1 : 0))
        if held < 300 { await gnome.wasAsked("CloseBar") }
        await app.end()
    }

    // MARK: Over a request

    /// Whoever holds it speaks and is heard, with the hands still busy with what is stopped for longer than a microphone may take to open.
    @Test("the shortcut over a request that goes on", arguments: [100, 1_000] as [UInt64]) func overARequest(held: UInt64) async throws {
        let app = try await App(hears: "abra a calculadora")
        // A busy computer opens one in less, and what is stopped takes longer.
        app.assembly.voiceSession.opensWithin(.seconds(4))
        app.hands.gate.shut()
        defer { app.hands.gate.open() }
        let before = Task { await app.assembly.submitText("abra a calculadora") }
        try await eventually("the first one is being done") { app.hands.gate.isReached }
        try await eventually("the keys know") { await app.assembly.currentSession()?.state == .acting }
        app.keys(.pressed, at: 0)
        try await eventually("the microphone opens at the press") { app.microphone.isOpen }
        if held > 300 { app.say([Int16](repeating: Self.second, count: Int(held) / 10)) }
        app.keys(.released, at: held)
        try await Task.sleep(for: .milliseconds(4_500))
        app.hands.gate.open()
        await before.value
        if held > 300 { try await eventually("what was said is done") { await app.hands.actions.count == 2 } }
        try await app.rests()
        try await app.isClosed()
        #expect(await app.hands.actions.count == (held > 300 ? 2 : 1))
        if held > 300 { #expect(try Self.pieces(sentBy: app).count { $0 == Self.second } == 100) }
        await app.end()
    }

    /// Nobody spoke to a bar that only opened: the request goes on, and nothing listens.
    @Test func aBarOpenedOverARequestLeavesItAlone() async throws {
        let app = try await App(hears: "abra a calculadora"), missed = OSAllocatedUnfairLock(initialState: 0), asked = OSAllocatedUnfairLock(initialState: 0)
        app.assembly.followTheHands()
        app.assembly.whenWordsAreMissed { missed.withLock { $0 += 1 } }
        app.hands.gate.shut()
        let before = Task { await app.assembly.submitText("abra a calculadora") }
        try await eventually("it is being done") { app.hands.gate.isReached }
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

    /// Kept while the request before ended: what waited for its turn is heard from its first word, with nobody holding the shortcut any more.
    @Test func whatWaitsForItsTurnIsHeardWhole() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.hands.gate.shut()
        let before = Task { await app.assembly.submitText("abra a calculadora") }
        try await eventually("it is being done") { app.hands.gate.isReached }
        app.assembly.tail.beginAtThePress(at: app.press)
        app.assembly.listening.holdBegins()
        await app.assembly.listening.openAhead(WindowsHoldToTalk.inputOfARequest)
        app.say([Int16](repeating: Self.second, count: 80))
        app.assembly.tail.endAtTheRelease(at: app.press + 800_000_000)
        app.assembly.listening.holdEnds()
        let waits = Gate()
        waits.shut()
        async let listens = app.assembly.listenForTheBar(held: true, inTurn: { end in
            await waits.isPassed()
            await end()
            return true
        })
        try await eventually("it waits") { waits.isReached }
        #expect(app.assembly.voiceSession.isOpening)
        waits.open()
        app.hands.gate.open()
        await before.value
        _ = await listens
        await app.assembly.finishHeldUtterance()
        try await eventually("both were done") { await app.hands.actions.count == 2 }
        #expect(try Self.pieces(sentBy: app).count { $0 == Self.second } == 80)
        try await app.rests()
        #expect(!app.assembly.voiceSession.isOpening)
        await app.end()
    }

    /// Said so long ago that the screen is another: it is shown, and done only with a yes.
    @Test("what waited too long is asked about", arguments: [true, false]) func whatWaitedTooLong(isWanted: Bool) async throws {
        let app = try await App(hears: "abra a calculadora", ago: 60, allows: isWanted)
        try await app.press(before: .session) {
            try await eventually("the microphone opens by itself") { app.microphone.isOpen }
            app.say()
            app.keys(.released, at: 2_000)
        }
        try await eventually("it asks") { !app.overlay.recordedConfirmationRequests().isEmpty }
        try await app.rests()
        #expect(app.overlay.recordedConfirmationRequests().map { $0.onScreen.contains("abra a calculadora") } == [true])
        #expect(await app.hands.actions.count == (isWanted ? 1 : 0))
        await app.end()
    }

    @Test func theLockForgetsWhatWaits() async throws {
        let app = try await App(hears: "abra a calculadora")
        try await app.press(before: .session) {
            try await eventually("the microphone opens by itself") { app.microphone.isOpen }
            app.say()
            app.keys(.released, at: 2_000)
            #expect(app.assembly.listening.keepsTheHold)
            app.assembly.heard(.personLeft)
            #expect(!app.assembly.listening.keepsTheHold)
        }
        try await app.isClosed()
        try await app.rests()
        #expect(app.transport.recordedRequests().isEmpty)
        await app.end()
    }

    // MARK: Over an open listening

    /// The same microphone: a pause ends nothing any more, and the release does.
    @Test func overAnOpenListeningItGoesOnWithIt() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.assembly.followTheHands()
        app.assembly.heard(.invocationVoiceToggle)
        try await app.listens()
        let voice = try #require(app.assembly.voiceOfTheSession), now = WindowsAudioInput.hostTimeNanos()
        try await eventually("it is for a request") { voice.listensFor == .request(held: false) && !app.assembly.voiceSession.isOpening }
        app.assembly.heard(.shortcut(.pressed, at: now))
        try await eventually("it goes on with the shortcut") { voice.listensFor == .request(held: true) }
        // Two seconds of quiet in the middle.
        app.microphone.hear((0..<300).map { (50..<250).contains($0) ? 0 : Self.second }, from: now)
        try await Task.sleep(for: .milliseconds(300))
        #expect(app.transport.recordedRequests().isEmpty && app.microphone.opens == 1)
        app.assembly.heard(.shortcut(.released, at: now + 3_000_000_000))
        try await app.acts()
        try await app.rests()
        #expect(app.transport.recordedRequests().count == 1)
        await app.end()
    }

    @Test func anotherKeyGivesItBackAsItWas() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.assembly.followTheHands()
        app.assembly.heard(.invocationVoiceToggle)
        try await app.listens()
        let voice = try #require(app.assembly.voiceOfTheSession), now = WindowsAudioInput.hostTimeNanos()
        try await eventually("it is for a request") { voice.listensFor == .request(held: false) && !app.assembly.voiceSession.isOpening }
        app.assembly.heard(.shortcut(.pressed, at: now))
        try await eventually("it goes on with the shortcut") { voice.listensFor == .request(held: true) }
        #expect(voice.isHearing, "nothing closes it meanwhile")
        app.assembly.heard(.shortcut(.cancelled, at: now + 100_000_000))
        try await eventually("it is as before") { voice.listensFor == .request(held: false) }
        #expect(app.microphone.isOpen && !voice.isHearing)
        await app.end()
    }

    // MARK: The keys and the work

    @Test("a press is told at once to what still opens for it, and otherwise after the work before it", arguments: [true, false])
    func aPressDuringAnOpening(takesIt: Bool) async throws {
        let hold = LinuxHoldToTalk(), host = LinuxUIHost(), work = Gate(), pressed = OSAllocatedUnfairLock(initialState: 0)
        work.shut()
        defer { work.open(); host.stop() }
        host.onShortcut = { _, _ in pressed.withLock { $0 += 1 } }
        hold.takesAPress { takesIt }
        hold.enqueue { await work.isPassed() }
        hold.keys(.pressed, at: 0, for: host)
        #expect(pressed.withLock { $0 } == (takesIt ? 1 : 0))
        work.open()
        try await eventually("it is told") { pressed.withLock { $0 } == 1 }
    }

    /// The request before takes as long as it takes. What opens after it has its whole time.
    @Test func theWaitForARequestHasNoLimit() async throws {
        let hold = LinuxHoldToTalk(limit: .milliseconds(200)), host = LinuxUIHost(), wait = Gate(), pressed = OSAllocatedUnfairLock(initialState: 0)
        let ended = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        wait.shut()
        defer { wait.open(); host.stop() }
        host.onShortcut = { _, _ in pressed.withLock { $0 += 1 } }
        hold.enqueue {
            _ = await hold.inLine { await wait.isPassed(); return true }
            try? await Task.sleep(for: .milliseconds(100))
            ended.withLock { $0 = !Task.isCancelled }
        }
        try await eventually("it waits") { wait.isReached }
        hold.keys(.pressed, at: 0, for: host)
        #expect(pressed.withLock { $0 } == 1, "it stops that request")
        try await Task.sleep(for: .milliseconds(500))
        wait.open()
        try await eventually("it ends") { ended.withLock { $0 } != nil }
        #expect(ended.withLock { $0 } == true, "and was not left behind")
    }
}
