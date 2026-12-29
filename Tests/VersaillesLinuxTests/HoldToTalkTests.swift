import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// Waits for it, not for ever: a test that waits for ever keeps the others from running.
func eventually(_ what: Comment, isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation, _ isDone: () async -> Bool) async throws {
    // Only so that a test of a broken app ends. The whole suite starts at once: on a busy computer, waits that end well took 12 s.
    let limit = ContinuousClock.now + .seconds(30)
    while await !isDone() {
        try #require(ContinuousClock.now < limit, what, sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(2))
    }
}

/// Waits for what the app does with no clock of its own: a busy computer makes anything slow, and a wait that ends well took 18 s there.
/// Only for a test with a `.timeLimit`, which is what ends the wait for what never comes; what was waited for is told then.
func comes(_ what: Comment, isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation, _ isDone: () async -> Bool) async throws {
    do {
        while await !isDone() { try await Task.sleep(for: .milliseconds(2)) }
    } catch {
        Issue.record("still waiting: \(what.rawValue)", sourceLocation: sourceLocation)
        throw error
    }
}

/// What takes its time to be ready, until a test says it is.
final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isShut = false, arrivals = 0
    /// Somebody waits for it, or did.
    var isReached: Bool { condition.withLock { arrivals > 0 } }

    func shut() { condition.withLock { isShut = true } }
    func open() {
        condition.withLock {
            isShut = false
            condition.broadcast()
        }
    }

    /// On a thread that may wait. Ten seconds at most.
    func waits() {
        condition.withLock {
            guard isShut else { return }
            arrivals += 1
            let limit = Date(timeIntervalSinceNow: 10)
            while isShut, condition.wait(until: limit) {}
        }
    }

    /// For a task, on a thread of its own. Tasks share as few threads as the computer has cores: with one held by each test that waits,
    /// none was left for the test that would open the gate.
    func isPassed() async {
        await withCheckedContinuation { done in
            Thread.detachNewThread { [self] in
                waits()
                done.resume()
            }
        }
    }
}

/// The session asks it for the key of its service, before there is a session.
private struct SlowSecrets: SecretStore {
    let base = InMemorySecretStore(), gate: Gate

    func secret(for ref: SecretRef) async throws -> Secret? {
        await gate.isPassed()
        return try await base.secret(for: ref)
    }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws { try await base.setSecret(secret, for: ref) }
    func removeSecret(for ref: SecretRef) async throws { try await base.removeSecret(for: ref) }
}

/// A microphone that hears what a test says, when it says it was heard.
final class SpokenMicrophone: @unchecked Sendable {
    private let lock = NSLock()
    private var listener: (chunk: versailles_win_audio_chunk_callback, context: UnsafeMutableRawPointer)?
    private var counts = (opens: 0, stops: 0)
    /// It takes this long to open.
    let gate: Gate
    init(_ gate: Gate = Gate()) { self.gate = gate }
    var opens: Int { lock.withLock { counts.opens } }
    var isOpen: Bool { lock.withLock { listener != nil } }

    var device: NativeMicrophone {
        NativeMicrophone(isThere: { true }, start: { [self] _, _, _, _, onChunk, _, context in
            lock.withLock { (listener, counts.opens) = ((onChunk, context), counts.opens + 1) }
            return UnsafeMutableRawPointer(bitPattern: 1)
        }, waitOpen: { [gate] _, _ in
            gate.waits()
            return .opened
        }, deviceChanged: { _ in }, latency: { _ in 0 }, stop: { [self] _ in
            lock.withLock { (listener, counts.stops) = (nil, counts.stops + 1) }
        })
    }

    /// Of 10 ms each, the first one from `began` on.
    func hear(_ pieces: [Int16], from began: UInt64) {
        // As on the capture thread, stop must wait for the last callback to return.
        lock.lock()
        defer { lock.unlock() }
        guard let listener else { return }
        for (index, value) in pieces.enumerated() {
            let samples = [Int16](repeating: value, count: 160)
            listener.chunk(samples, samples.count, Float(value) / 32_768, 16_000, 1, began + UInt64(index + 1) * 10_000_000, listener.context)
        }
    }
}

actor CountingHands: StepExecutor {
    private(set) var actions: [Action] = []
    /// What they began takes this long.
    let gate = Gate()
    /// Where the programs open, when a test asks what became of them.
    private let programs: FakeApplicationController?
    init(on programs: FakeApplicationController? = nil) { self.programs = programs }
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        actions.append(step.action)
        await gate.isPassed()
        var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        if let programs, case let .openApplication(name) = step.action {
            result.openedApplicationWasRunning = try? await programs.runningApplications().contains { $0.name == name }
            result.openedApplication = try? await programs.open(application: name)
        }
        return result
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

/// The app's own session and what the extension tells of the keys, with a microphone, a service and hands that are not there.
@Suite("Holding the shortcut to talk", .timeLimit(.minutes(1))) struct HoldToTalkTests {
    /// Stays in the middle of the reply without ever sending a sample to the speakers.
    final class SilentReading: TextToSpeechProvider {
        let id = ProviderID(rawValue: "silent"), kind = ProviderKind.textToSpeech, displayName = "silent"
        let capabilities: Set<Capability> = [.textToSpeech]
        let reply = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> { reply.stream }
    }

    struct App {
        let bench: Bench, assembly: WindowsSessionAssembly, transport = MockHTTPTransport(), hands = CountingHands(), host: LinuxUIHost, overlay: FakeOverlay
        /// `keys`: of the services, which a session asks for as it is built.
        let gate = Gate(), keys = Gate(), microphone: SpokenMicrophone
        /// Far enough back that everything a test says was heard by now.
        private let pressedAt: OSAllocatedUnfairLock<UInt64>
        var press: UInt64 { pressedAt.withLock { $0 } }
        /// For a press after a request that ended: what was heard until that end was of nobody.
        func pressesNow() { pressedAt.withLock { $0 = WindowsAudioInput.hostTimeNanos() } }

        /// `ago`: how long before now the shortcut goes down. `allows`: what the person says to any question.
        init(hears said: String, shell: GnomeShell = GnomeShell(), reading: SilentReading? = nil, ago: UInt64 = 5,
             allows: Bool = true) async throws {
            overlay = FakeOverlay(defaultConfirmationResponse: allows)
            pressedAt = OSAllocatedUnfairLock(initialState: WindowsAudioInput.hostTimeNanos() - ago * 1_000_000_000)
            host = LinuxUIHost(shell: shell)
            var service = try #require(ProvidersConfiguration.presets(on: .linux).first { $0.type == .openAISpeech })
            (service.enabled, service.capabilities) = (true, [.speechToText, .audioInput])
            let address = try #require(URL(string: "https://voz.example.com"))
            service.baseURL = address
            microphone = SpokenMicrophone(gate)
            bench = try Bench(saved: [service], secrets: SlowSecrets(gate: keys))
            if let key = service.secretRef { try await bench.secrets.setSecret(Secret("chave-inventada"), for: key) }
            let body = try JSONEncoder().encode(["text": said])
            transport.addResponse(HTTPResponse(statusCode: 200, body: body), for: address.appendingPathComponent("v1/audio/transcriptions"))
            assembly = WindowsSessionAssembly(uiHost: host, overlay: overlay, secrets: bench.secrets, transport: transport,
                                              configurationStore: bench.store, microphone: WindowsAudioInput(device: microphone.device))
            assembly.voiceModels = bench.voice
            assembly.test = .init(reading: reading, observer: EditorInFront(), executor: hands)
            await assembly.setSilentMode(reading == nil)
            await assembly.start()
            await assembly.hasOnly([InstalledApp(displayName: "Calculadora", bundleID: "org.example.Calculator", path: "/usr/bin/true")])
        }

        /// `ms` after the press.
        func keys(_ phase: ShortcutPhase, at ms: UInt64) { assembly.heard(.shortcut(phase, at: press + ms * 1_000_000)) }
        /// Half a second of voice, a pause longer than what ends a plain request, and the rest.
        func say() { say((0..<200).map { (50..<150).contains($0) ? 0 : 12_000 }) }
        /// From the press on, and then the silence of the room for as long as the microphone is open: a real one never stops giving sound.
        /// `ms`: from then on, and not from the press.
        func say(_ pieces: [Int16], at ms: UInt64 = 0) {
            let began = press + ms * 1_000_000
            microphone.hear(pieces, from: began)
            Task { [microphone] in
                var next = began + UInt64(pieces.count) * 10_000_000
                while microphone.isOpen {
                    microphone.hear([0], from: next)
                    next += 10_000_000
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }
        /// The session says it before its microphone is open.
        func listens() async throws {
            try await comes("it listens") { await assembly.currentSession()?.state == .listening && microphone.isOpen }
        }
        /// To the second press: the microphone of the first one may still be closing, and what is said to that one is nobody's.
        func listensAgain() async throws {
            try await comes("the new press takes the microphone") { assembly.voiceSession.presses == 2 && !assembly.voiceSession.isOpening }
            try await listens()
        }
        var hasListened: Bool { overlay.recordedStates().contains { $0.state == .listening } }
        /// Presses the shortcut, or the button of the bar, and `meanwhile` is what the person does before `slow` is ready.
        func press(before slow: Slow, button: Bool = false, _ meanwhile: () async throws -> Void) async throws {
            let gate = slow == .session ? keys : gate
            gate.shut()
            defer { gate.open() }
            if slow == .session {
                assembly.sessionPartsChanged()
                try await comes("the session is built again") { gate.isReached }
            }
            if button { assembly.heard(.invocationVoiceToggle) } else { keys(.pressed, at: 0) }
            if slow == .microphone { try await comes("the microphone is asked for") { gate.isReached } }
            try await meanwhile()
        }
        func isClosed() async throws { try await comes("the microphone closes") { !microphone.isOpen } }
        func rests() async throws { try await comes("nothing goes on") { await assembly.isResting() } }
        func acts() async throws { try await comes("something is done") { await !hands.actions.isEmpty } }
        func end() async {
            await assembly.stop()
            host.stop()
            bench.end()
        }
    }

    /// The microphone of the test in Settings, which takes its time to close.
    private final class SlowToClose: AudioInput {
        let gate = Gate(), level = AsyncStream<Float> { $0.finish() }, latency = Duration.zero
        func start(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> { .init { $0.finish() } }
        func stop() async { await gate.isPassed() }
    }

    @Test func whatTheLockStillClosesLeavesTheNextPressAlone() async throws {
        let app = try await App(hears: "abra a calculadora"), test = SlowToClose()
        #expect(app.assembly.voiceSession.testBegins(with: test))
        test.gate.shut()
        defer { test.gate.open() }
        app.assembly.heard(.personLeft)
        try await eventually("it is closing") { test.gate.isReached }
        app.assembly.heard(.personReturned)
        app.keys(.pressed, at: 0)
        try await Task.sleep(for: .milliseconds(300))
        test.gate.open()
        try await Task.sleep(for: .milliseconds(300))
        try await app.listens()
        app.say()
        app.keys(.released, at: 2_000)
        try await app.acts()
        try await app.rests()
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    /// As the app joins the two (`VersaillesLinuxApp`).
    @Test func theKeysComeByThePrivateWayOfTheExtension() async throws {
        let extensionOfGnome = FakeShell()
        let app = try await App(hears: "abra a calculadora", shell: GnomeShell(bus: extensionOfGnome.way))
        app.host.onAction = { [assembly = app.assembly] in assembly.heard($0) }
        let began = WindowsAudioInput.hostTimeNanos()
        let press = extensionOfGnome.tell("gesture", #"{"phase":"pressed"}"#, lasts: .seconds(60))
        try await app.listens()
        try await Task.sleep(for: .milliseconds(600))
        app.microphone.hear([Int16](repeating: 12_000, count: 60), from: began)
        #expect(app.transport.recordedRequests().isEmpty)
        extensionOfGnome.tell("gesture", #"{"phase":"released"}"#, about: press)
        try await app.acts()
        try await app.rests()
        #expect(app.transport.recordedRequests().count == 1)
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    @Test func aRequestWithAPauseInsideIsOneAndGoesAtTheRelease() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.keys(.pressed, at: 0)
        try await app.listens()
        app.say()
        try await Task.sleep(for: .milliseconds(200))
        #expect(app.transport.recordedRequests().isEmpty, "the pause ends nothing")
        app.keys(.released, at: 2_000)
        try await app.acts()
        try await app.rests()
        #expect(app.transport.recordedRequests().count == 1)
        #expect(await app.hands.actions.count == 1)
        #expect(app.microphone.opens == 1, "the one that opened at the press")
        await app.end()
    }

    @Test("a tap is for typing, and nothing of it is a request", arguments: [299, 301] as [UInt64]) func aTapIsNoRequest(held: UInt64) async throws {
        let app = try await App(hears: "abra a calculadora")
        app.keys(.pressed, at: 0)
        try await app.listens()
        app.say([Int16](repeating: 12_000, count: 30))
        app.keys(.released, at: held)
        if held < 300 { try await app.isClosed() } else { try await app.acts() }
        try await app.rests()
        #expect(app.transport.recordedRequests().count == (held < 300 ? 0 : 1))
        #expect(await app.hands.actions.count == (held < 300 ? 0 : 1))
        await app.end()
    }

    /// What is not ready yet as the shortcut goes down.
    enum Slow: CaseIterable { case session, microphone }

    @Test func aSecondPressWaitsForTheReleaseBeforeIt() async throws {
        let hold = LinuxHoldToTalk(), host = LinuxUIHost(), release = Gate()
        let received = OSAllocatedUnfairLock<[ShortcutPhase]>(initialState: [])
        release.shut()
        defer { release.open(); host.stop() }
        host.onShortcut = { phase, _ in
            if phase == .released { release.waits() }
            received.withLock { $0.append(phase) }
        }
        hold.keys(.pressed, at: 0, for: host)
        let first = Task.detached { hold.keys(.released, at: 1, for: host) }
        try await eventually("release in progress") { release.isReached }
        hold.keys(.pressed, at: 2, for: host)
        release.open()
        await first.value
        try await eventually("both presses and their intervening release") { received.withLock { $0.count } == 3 }
        #expect(received.withLock { $0 } == [.pressed, .released, .pressed])
    }

    @Test func aTapWhileOpeningDoesNotSwallowTheNextHold() async throws {
        let app = try await App(hears: "abra a calculadora")
        try await app.press(before: .microphone) {
            app.keys(.released, at: 100)
            app.keys(.pressed, at: 500)
        }
        try await app.listensAgain()
        app.say([Int16](repeating: 12_000, count: 200))
        app.keys(.released, at: 2_000)
        try await app.acts()
        try await app.rests()
        #expect(app.transport.recordedRequests().count == 1)
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    @Test func aPressWhileReadingTheReplyListensAgain() async throws {
        let reading = SilentReading()
        defer { reading.reply.continuation.finish() }
        let app = try await App(hears: "abra a calculadora", reading: reading)
        let first = Task { await app.assembly.submitText("Quanto é dois mais dois?") }
        try await eventually("the reply is still being read") { app.assembly.isSpeaking }
        app.keys(.pressed, at: 0)
        try await app.listens()
        try await eventually("the reading gives way") { !app.assembly.isSpeaking }
        await first.value
        app.keys(.cancelled, at: 500)
        try await app.isClosed()
        await app.end()
    }

    @Test func aReleaseBeforeTheSessionIsReadyStillSendsIt() async throws {
        let app = try await App(hears: "abra a calculadora")
        try await app.press(before: .session) {
            try await eventually("the microphone opens by itself") { app.microphone.isOpen }
            app.say()
            app.keys(.released, at: 2_000)
        }
        try await app.acts()
        try await app.rests()
        #expect(app.transport.recordedRequests().count == 1)
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    @Test func aReleaseBeforeTheMicrophoneOpensEndsIt() async throws {
        let app = try await App(hears: "abra a calculadora")
        try await app.press(before: .microphone) { app.keys(.released, at: 2_000) }
        try await eventually("nobody waits for it") { !app.assembly.voiceSession.isOpening }
        try await app.isClosed()
        try await app.rests()
        #expect(app.transport.recordedRequests().isEmpty, "nothing was heard")
        await app.end()
    }

    /// With Escape in the bar, with another key, and with the lock of the screen.
    @Test("what is closed while it opens hears nothing", arguments: Slow.allCases, ["escape", "typing", "stop", "another key", "lock"])
    func closedWhileItOpens(_ slow: Slow, by hand: String) async throws {
        let app = try await App(hears: "abra a calculadora")
        try await app.press(before: slow) {
            switch hand {
            case "escape": app.assembly.heard(.invocationCancelled)
            case "typing": app.assembly.heard(.invocationListeningStopped)
            case "stop": app.assembly.heard(.stopRequested)
            case "another key": app.keys(.cancelled, at: 1_000)
            default: app.assembly.heard(.personLeft)
            }
            // They reach the session before it is ready.
            try await Task.sleep(for: .milliseconds(50))
        }
        try await eventually("nobody waits for it") { !app.assembly.voiceSession.isOpening }
        try await app.isClosed()
        try await app.rests()
        #expect(app.assembly.voiceOfTheSession?.isOpen != true)
        try await eventually("the name may be heard again") { await !app.assembly.requests.isRunning }
        // The session says that it listens before the microphone is open.
        if slow == .session { #expect(!app.hasListened) }
        if hand == "lock" { app.assembly.heard(.personReturned) }
        // The keys come up, and the next press is a request like any other.
        app.keys(.released, at: 2_000)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!app.microphone.isOpen, "the release opens nothing")
        app.pressesNow()
        app.keys(.pressed, at: 0)
        try await app.listens()
        app.say([Int16](repeating: 12_000, count: 200))
        app.keys(.released, at: 1_500)
        try await app.acts()
        try await app.rests()
        #expect(await app.hands.actions.count == 1)
        #expect(app.transport.recordedRequests().count == 1)
        await app.end()
    }

    @Test("so does what the button of the bar opens", arguments: [.invocationCancelled, .stopRequested, .personLeft] as [WindowsUIAction])
    func theButtonClosedWhileItOpens(by action: WindowsUIAction) async throws {
        let app = try await App(hears: "abra a calculadora")
        try await app.press(before: .session, button: true) {
            app.assembly.heard(action)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await eventually("nobody waits for it") { !app.assembly.voiceSession.isOpening }
        try await app.rests()
        try await eventually("the name may be heard again") { await !app.assembly.requests.isRunning }
        #expect(app.microphone.opens == 0 && !app.hasListened)
        await app.end()
    }

    @Test("closed and pressed again while it opens, the second one is heard", arguments: Slow.allCases) func pressedAgain(_ slow: Slow) async throws {
        let app = try await App(hears: "abra a calculadora")
        try await app.press(before: slow) {
            // As fast as a hand can.
            for act in [{ app.assembly.heard(.invocationCancelled) }, { app.keys(.released, at: 500) }, { app.keys(.pressed, at: 1_000) }] {
                try await Task.sleep(for: .milliseconds(50))
                act()
            }
        }
        try await app.listensAgain()
        app.say([Int16](repeating: 12_000, count: 250))
        app.keys(.released, at: 3_000)
        try await app.acts()
        try await app.rests()
        #expect(app.transport.recordedRequests().count == 1)
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    /// What the session tells may come after the next press.
    @Test func aRestToldLateLeavesTheMicrophoneOfTheNextPress() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.keys(.pressed, at: 0)
        try await app.listens()
        await app.assembly.eventBus.publish(.stateChanged(.idle))
        try await Task.sleep(for: .milliseconds(200))
        #expect(app.microphone.isOpen)
        app.say([Int16](repeating: 12_000, count: 200))
        app.keys(.released, at: 2_000)
        try await app.acts()
        try await app.rests()
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    // MARK: What never ends

    /// Whatever it was that the press before began.
    @Test func aWorkThatNeverEndsDoesNotKeepTheNextPress() async throws {
        let hold = LinuxHoldToTalk(limit: .milliseconds(200)), host = LinuxUIHost(), (never, end) = AsyncStream<Void>.makeStream()
        let pressed = OSAllocatedUnfairLock(initialState: 0), wasLeft = OSAllocatedUnfairLock(initialState: false)
        defer { end.finish(); host.stop() }
        host.onShortcut = { phase, _ in if phase == .pressed { pressed.withLock { $0 += 1 } } }
        hold.enqueue {
            // As what waits for a thread that is held: cancelling it ends nothing.
            await Task { for await _ in never {} }.value
            wasLeft.withLock { $0 = Task.isCancelled }
        }
        hold.keys(.pressed, at: 0, for: host)
        #expect(pressed.withLock { $0 } == 0, "it waits for the one before")
        try await eventually("the press has its turn") { pressed.withLock { $0 } == 1 }
        end.finish()
        try await eventually("the one left behind knows it") { wasLeft.withLock { $0 } }
    }

    /// What changes in Settings, as the voice model, builds the session again: the one before leaves memory with its recognizer.
    @Test func aSessionReplacedLeavesMemory() async throws {
        final class Before: @unchecked Sendable { weak var session: SessionCoordinator? }
        let app = try await App(hears: "abra a calculadora"), before = Before()
        before.session = app.assembly.currentSession()
        #expect(before.session != nil)
        // With a request behind it: what hears and follows the session has had its part.
        app.keys(.pressed, at: 0)
        try await app.listens()
        app.say()
        app.keys(.released, at: 2_000)
        try await app.acts()
        try await app.rests()
        await app.assembly.sessionPartsChanged().value
        try await eventually("the one before is gone") { before.session == nil }
        await app.end()
    }

    /// The keyring does not answer, and the session is never built.
    @Test func aSessionThatIsNeverReadyDoesNotKeepTheNextPress() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.assembly.voiceSession.opensWithin(.milliseconds(300))
        try await app.press(before: .session) {
            try await eventually("the press is taken") { app.assembly.voiceSession.presses == 1 }
            try await eventually("nobody waits for it any more") { !app.assembly.voiceSession.isOpening }
            app.keys(.released, at: 1_000)
        }
        // Ready at last, for a press that is over.
        try await eventually("the session is built") { app.assembly.currentSession() != nil }
        try await app.isClosed()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!app.hasListened && !app.microphone.isOpen)
        app.assembly.voiceSession.opensWithin(.seconds(10))
        app.pressesNow()
        app.keys(.pressed, at: 0)
        try await app.listens()
        app.say([Int16](repeating: 12_000, count: 250))
        app.keys(.released, at: 2_000)
        try await app.acts()
        try await app.rests()
        #expect(await app.hands.actions.count == 1)
        await app.end()
    }

    /// Whatever it waits for: the one after it opens, and the one left behind is told.
    @Test func anOpeningThatNeverEndsDoesNotKeepTheNextOne() async throws {
        let session = LinuxVoiceSession(), (never, end) = AsyncStream<Void>.makeStream()
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        defer { end.finish() }
        session.opensWithin(.milliseconds(200))
        session.pressBegins(nil)
        async let first = session.opens({
            await Task { for await _ in never {} }.value
            log.withLock { $0.append(Task.isCancelled ? "left behind" : "opened late") }
            return true
        }, gaveUp: { log.withLock { $0.append("gave up") } })
        #expect(await !first)
        #expect(!session.isOpening)
        session.pressBegins(nil)
        #expect(await session.opens({ true }, gaveUp: { log.withLock { $0.append("gave up too") } }))
        end.finish()
        try await eventually("the first one comes back") { log.withLock { $0.count } == 2 }
        #expect(log.withLock { $0 } == ["gave up", "left behind"])
        #expect(!session.isOpening)
    }

    /// The app has just started, and the shortcut is followed before what the session does.
    @Test func whatBeganBeforeTheBarFollowsTheSessionIsKnownToIt() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.keys(.pressed, at: 0)
        try await app.listens()
        let late = WindowsInvocation(LinuxUIHost(), app.assembly)
        try await eventually("it knows that the session listens") { !late.situation().canHold }
        app.keys(.released, at: 2_000)
        await app.end()
    }

    @Test func anotherKeyCancelsIt() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.keys(.pressed, at: 0)
        try await app.listens()
        app.say()
        app.keys(.cancelled, at: 1_500)
        app.keys(.released, at: 2_000)
        try await app.isClosed()
        try await app.rests()
        #expect(app.transport.recordedRequests().isEmpty)
        #expect(await app.hands.actions.isEmpty)
        await app.end()
    }

    @Test("the lock of the screen ends what is being said, and the keys open nothing behind it") func theLockEndsIt() async throws {
        let app = try await App(hears: "abra a calculadora")
        app.keys(.pressed, at: 0)
        try await app.listens()
        app.say()
        await app.assembly.personLeft()
        // One on its way closes as it arrives.
        try await app.isClosed()
        app.keys(.released, at: 2_000)
        app.keys(.pressed, at: 2_500)
        await app.assembly.personReturned()
        // Of the press behind the lock: neither the bar nor the microphone is for it.
        app.keys(.released, at: 3_500)
        try await Task.sleep(for: .milliseconds(100))
        try await app.rests()
        #expect(app.microphone.opens == 1)
        #expect(app.transport.recordedRequests().isEmpty)
        #expect(await app.hands.actions.isEmpty)
        app.keys(.pressed, at: 4_000)
        try await eventually("it listens again") { app.microphone.opens == 2 }
        await app.end()
    }

    @Test("a call by the name does not take the microphone from the keys") func theKeysGoFirst() {
        let session = LinuxVoiceSession(), host = LinuxUIHost()
        session.hold.keys(.pressed, at: 0, for: host)
        #expect(!session.nameGoesFirst(since: session.presses))
        session.hold.keys(.cancelled, at: 1, for: host)
        #expect(session.nameGoesFirst(since: session.presses))
        host.stop()
    }
}
