import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

/// The keys, the rule of the Mac and the microphone, over a device of the test.
@Suite("hold to talk on Windows", .timeLimit(.minutes(2))) struct WindowsHoldToTalkTests {
    private static let configuration = AudioInputConfiguration(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                                                               voiceProcessing: false)
    private static let ms: UInt64 = 1_000_000

    private final class Bench: @unchecked Sendable {
        let device = FakeWindowsMicrophone()
        let microphone: SharedMicrophone
        /// A second ago: what the device tells of must have happened. A sound still to come would be taken for one of now.
        let start = (WindowsAudioInput.hostTimeNanos() - 1_000 * WindowsHoldToTalkTests.ms) / 100 * 100
        private let clock = Clock()
        private let lock = NSLock()
        private var acts: [ShortcutHold.Action] = []
        private(set) var hold: WindowsHoldToTalk!

        private var waited = 0, stops = 0
        private var ends: (@Sendable () -> Void)?
        var toldToWait: Int { lock.withLock { waited } }
        /// How many times the request before was stopped.
        var stopped: Int { lock.withLock { stops } }
        /// What the end of the request before does.
        func whenStopped(_ end: @escaping @Sendable () -> Void) { lock.withLock { ends = end } }

        init(_ situation: WindowsHoldToTalk.Situation = .init(canHold: true),
             prepare: @escaping @Sendable () async -> Void = {}) {
            clock.now = start
            let input = WindowsAudioInput(device: device.opened), tail = MicrophoneTail(now: { [clock] in clock.now }, latency: { input.latency })
            // Nobody waits for the clock here: what closes by itself does it when the test ends.
            microphone = SharedMicrophone(input, tail: tail, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
            hold = WindowsHoldToTalk(microphone: microphone, tail: tail, configuration: { WindowsHoldToTalkTests.configuration },
                                     prepare: prepare, situation: { situation },
                                     act: { [weak self] action in self?.lock.withLock { self?.acts.append(action) } },
                                     pressedWhileWaiting: { [weak self] in self?.lock.withLock { self?.waited += 1 } },
                                     stopsTheRequest: { [weak self] in
                                         self?.lock.withLock { () -> (@Sendable () -> Void)? in self?.stops += 1; return self?.ends }?()
                                     })
        }

        private final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var moment: UInt64 = 0
            var now: UInt64 { get { lock.withLock { moment } } set { lock.withLock { moment = newValue } } }
        }

        /// `ms` after the start of the test.
        func shortcut(_ phase: ShortcutPhase, at ms: UInt64) {
            clock.now = start + ms * WindowsHoldToTalkTests.ms
            hold.shortcut(phase, at: clock.now)
        }

        func acted() -> [ShortcutHold.Action] { lock.withLock { defer { acts = [] }; return acts } }

        /// 10 ms each, one after the other from `ms` after the start of the test.
        func say(_ values: [Int16], from ms: UInt64 = 0) {
            device.hear(values.enumerated().map { index, value in
                .init(samples: Array(repeating: value, count: 160), began: start + (ms + UInt64(index) * 10) * WindowsHoldToTalkTests.ms)
            })
        }

        /// The sound comes on a thread of its own.
        func isKept(until ms: UInt64, _ place: SourceLocation = #_sourceLocation) async throws {
            let end = start + ms * WindowsHoldToTalkTests.ms
            await pollWhile { microphone.heldUntil.map { $0 < end } == true }
            let kept = try #require(microphone.heldUntil, "nothing is kept", sourceLocation: place)
            try #require(kept >= end, "kept only until \(Double(kept) / 1e6 - Double(start) / 1e6) ms", sourceLocation: place)
        }
        func isListenedTo(_ place: SourceLocation = #_sourceLocation) async throws {
            try await ends(Task { [device] () async throws -> Void in await device.isListenedTo() }, place)
        }

        /// What `task` comes to. Waiting for a task goes on after the time limit of the test: one that never ends held the whole suite,
        /// without a word about which.
        @discardableResult
        func ends<Value: Sendable>(_ task: Task<Value, any Error>, _ place: SourceLocation = #_sourceLocation) async throws -> Value {
            let isOver = OSAllocatedUnfairLock(initialState: false)
            Task { _ = await task.result; isOver.withLock { $0 = true } }
            await pollWhile { !isOver.withLock { $0 } }
            try #require(isOver.withLock { $0 }, "it never ended", sourceLocation: place)
            return try await task.value
        }

        /// All that somebody who starts to listen now gets until the microphone closes.
        func heard(_ place: SourceLocation = #_sourceLocation) async throws -> [Int16] {
            try await ends(Task { [microphone] in
                let stream = try await microphone.requests.start(WindowsHoldToTalkTests.configuration)
                await microphone.requests.stop()
                var values: [Int16] = []
                for try await chunk in stream { values.append(chunk.data.withUnsafeBytes { $0.load(as: Int16.self) }) }
                return values
            }, place)
        }
    }

    @Test func thePressPreparesTheRecognizerOnlyWhenTheMicrophoneOpens() async {
        let prepared = OSAllocatedUnfairLock(initialState: 0)
        let bench = Bench(prepare: { prepared.withLock { $0 += 1 } })
        bench.shortcut(.pressed, at: 0)
        for _ in 0..<100 where prepared.withLock({ $0 }) == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(prepared.withLock { $0 } == 1)
        bench.shortcut(.released, at: 400)

        let unused = OSAllocatedUnfairLock(initialState: 0)
        let typing = Bench(.init(canHold: false), prepare: { unused.withLock { $0 += 1 } })
        typing.shortcut(.pressed, at: 0)
        typing.shortcut(.released, at: 900)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(unused.withLock { $0 } == 0)
    }

    @Test func whileTheLastRequestIsStillBecomingTextThePressOnlySaysSo() async throws {
        let bench = Bench(.init(canHold: true, requestWaits: true))
        bench.shortcut(.pressed, at: 0)
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [])
        #expect(bench.toldToWait == 1)
        #expect(bench.device.asked.buffers == [])
    }

    /// People speak with the key, and the bar, the session and the recognizer come after.
    @Test func theFirstWordSaidWithTheKeyIsHeard() async throws {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        #expect(bench.acted() == [.open])
        await bench.device.isListenedTo()
        let said = (1...10).map(Int16.init)
        bench.say(said)
        #expect(bench.acted() == [])
        bench.hold.opened()
        bench.shortcut(.released, at: 400)
        #expect(bench.acted() == [.end(.talk)])
        bench.microphone.theHoldIsNext()
        #expect(try await bench.heard() == said, "nobody listened yet")
    }

    /// The moment of the sound and the one of the key are on one clock, or this would keep all of it, or nothing.
    @Test func whatIsSaidAfterTheReleaseIsForNobody() async throws {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        await bench.device.isListenedTo()
        bench.say((1...45).map(Int16.init))
        // The keyboard thread delivered the release late. Only the time of the key counts.
        bench.hold.shortcut(.released, at: bench.start + 100 * Self.ms)
        #expect(bench.acted() == [.open], "the end waits for the bar")
        bench.microphone.theHoldIsNext()
        #expect(try await bench.heard() == (1...35).map(Int16.init), "250 ms more, for the last syllable")
    }

    @Test func aTapClosesTheMicrophoneAndLeavesTheBarToType() async throws {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        await bench.device.isListenedTo()
        bench.hold.opened()
        bench.shortcut(.released, at: 300)
        #expect(bench.acted() == [.open, .end(.tap)])
        await bench.device.isClosed()
        #expect(bench.device.references == 0)
    }

    /// A tap and then a hold, with the bar still opening. `announced`: the recognizer was already getting ready for the first press.
    @Test("a hold right after a tap is heard from its press on", arguments: [false, true])
    func aHoldAfterATapWhileTheBarOpens(announced: Bool) async throws {
        let bench = Bench(), said = (1...90).map(Int16.init)
        bench.shortcut(.pressed, at: 0)
        try await bench.isListenedTo()
        bench.shortcut(.released, at: 100)
        if announced { bench.microphone.theHoldIsNext() }
        bench.shortcut(.pressed, at: 200)
        bench.say(said)
        try await bench.isKept(until: 900)
        bench.shortcut(.released, at: 900)
        if !announced { bench.microphone.theHoldIsNext() }
        #expect(try await bench.heard() == Array(said.dropFirst(5)), "from 150 ms before the second press")
        bench.hold.opened()
        #expect(bench.acted() == [.open, .reopen, .end(.talk)])
    }

    /// The hold comes after somebody began to listen to the tap, and before the bar is told. `isOver`: the tap was over by then.
    @Test("a hold as the microphone is handed over is heard too", arguments: [false, true])
    func aHoldAsTheMicrophoneIsHandedOver(isOver: Bool) async throws {
        let bench = Bench(), said = (1...90).map(Int16.init)
        bench.shortcut(.pressed, at: 0)
        try await bench.isListenedTo()
        bench.say(Array(said[..<10]))
        try await bench.isKept(until: 100)
        if isOver { bench.shortcut(.released, at: 100) }
        bench.microphone.theHoldIsNext()
        let tap = try await bench.microphone.requests.start(Self.configuration)
        if !isOver { bench.shortcut(.released, at: 100) }
        bench.shortcut(.pressed, at: 200)
        #expect(!bench.hold.opened(), "what listens is for the tap")
        bench.say(Array(said[10...]), from: 100)
        try await bench.isKept(until: 900)
        await bench.microphone.requests.stop()
        bench.shortcut(.released, at: 900)
        bench.microphone.theHoldIsNext()
        #expect(try await bench.heard() == Array(said.dropFirst(5)), "from 150 ms before the second press")
        #expect(bench.hold.opened())
        #expect(bench.acted() == [.open, .reopen, .end(.talk)])
        withExtendedLifetime(tap) {}
    }

    @Test func anotherKeyClosesItAndTheReleaseSaysNothing() async throws {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        await bench.device.isListenedTo()
        bench.hold.opened()
        bench.shortcut(.cancelled, at: 700)
        #expect(bench.acted() == [.open, .cancel])
        await bench.device.isClosed()
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [])
    }

    @Test func aCancellationDoesNotWaitForASlowBar() async {
        let bench = Bench()
        bench.shortcut(.pressed, at: 0)
        await bench.device.isListenedTo()
        bench.shortcut(.cancelled, at: 50)
        #expect(bench.hold.isCalledOff)
        await bench.device.isClosed()
        #expect(bench.device.references == 0)
        bench.hold.opened()
        #expect(bench.acted() == [.open, .cancel])
    }

    /// `turn` comes when the request before ends.
    private func waiting(_ bench: Bench, during keys: () -> Void, turnComes: Bool = true, _ place: SourceLocation = #_sourceLocation) async throws -> Bool {
        let (turn, comes) = AsyncStream<Void>.makeStream(), (asked, ask) = AsyncStream<Void>.makeStream()
        bench.whenStopped { comes.finish() }
        bench.shortcut(.pressed, at: 0)
        try await bench.isListenedTo(place)
        let waits = Task { () async throws -> Bool in
            await bench.hold.waits {
                ask.finish()
                for await _ in turn {}
            }
        }
        try await bench.ends(Task { () async throws -> Void in for await _ in asked {} }, place)
        keys()
        if turnComes { comes.finish() }
        return try await bench.ends(waits, place)
    }

    @Test func whatIsSaidWhileTheRequestBeforeEndsIsKeptWhole() async throws {
        let bench = Bench(), said = (1...40).map(Int16.init)
        let itsTurnCame = try await waiting(bench, during: {
            bench.say(said)
            bench.shortcut(.released, at: 400)
        })
        #expect(itsTurnCame)
        #expect(bench.hold.isStillWanted(wasStopped: false))
        #expect(!bench.hold.isStillWanted(wasStopped: true), "whoever stops the request before wants everything quiet")
        #expect(bench.toldToWait == 1, "the pill says it was heard")
        // Whoever else listened meanwhile cut the line.
        bench.microphone.theHoldIsNext()
        #expect(try await bench.heard() == said)
        bench.hold.opened()
        #expect(bench.acted() == [.open, .end(.talk)])
    }

    /// As a press always does. What was said before it still has its turn, and goes on with what is said now.
    @Test func pressedAgainTheRequestBeforeStopsAndBothAreHeard() async throws {
        let bench = Bench(), said = (1...90).map(Int16.init)
        let itsTurnCame = try await waiting(bench, during: {
            bench.say(said)
            bench.shortcut(.released, at: 400)
            #expect(bench.stopped == 0)
            bench.shortcut(.pressed, at: 600)
        }, turnComes: false)
        #expect(itsTurnCame)
        #expect(bench.stopped == 1)
        #expect(bench.hold.isStillWanted(wasStopped: true), "it was stopped to hear this")
        #expect(bench.toldToWait == 1, "only for the first release: the second press listens")
        bench.shortcut(.released, at: 1_000)
        bench.hold.opened()
        #expect(bench.acted() == [.open, .end(.talk)])
        try await bench.isKept(until: 900)
        bench.microphone.theHoldIsNext()
        #expect(try await bench.heard() == said, "the second press reaches back over the end of the first, and nothing is said twice")
    }

    /// Before the turn of the first is even waited for, as the request before it only begins to stop.
    @Test("pressed twice while the request before ends, both are heard", arguments: ["talk", "another key"])
    func pressedTwiceAtOnceBothAreHeard(_ how: String) async throws {
        let bench = Bench(.init(canHold: false, requestGoesOn: true)), said = (1...90).map(Int16.init)
        bench.shortcut(.pressed, at: 0)
        try await bench.isListenedTo()
        bench.say(said)
        try await bench.isKept(until: 900)
        bench.shortcut(.released, at: 400)
        bench.shortcut(.pressed, at: 900)
        bench.shortcut(how == "talk" ? .released : .cancelled, at: 1_000)
        bench.microphone.theHoldIsNext()
        // Up to 250 ms after the first release, and from 150 ms before the second press.
        #expect(try await bench.heard() == (how == "talk" ? said.filter { !(66...75).contains($0) } : Array(said.prefix(65))))
        bench.hold.opened()
        #expect(bench.acted() == [.openInstead, .follow, .end(.talk)])
    }

    @Test("a tap over what waits stops the request, and what waits is still heard", arguments: ["tap", "another key"])
    func onlyTheRequestBeforeStops(_ how: String) async throws {
        let bench = Bench(), said = (1...20).map(Int16.init)
        let itsTurnCame = try await waiting(bench, during: {
            bench.say(said)
            bench.shortcut(.released, at: 400)
            bench.shortcut(.pressed, at: 600)
            bench.shortcut(how == "tap" ? .released : .cancelled, at: 700)
        }, turnComes: false)
        #expect(itsTurnCame)
        #expect(bench.stopped == 1)
        try await bench.isKept(until: 200)
        bench.microphone.theHoldIsNext()
        #expect(try await bench.heard() == said)
        bench.hold.opened()
        #expect(bench.acted() == [.open, .end(.talk)])
    }

    @Test("a tap, another key, a closed bar and a question end the wait at once", arguments: ["tap", "another key", "closed", "question"])
    func whatIsNotSaidWaitsForNothing(_ why: String) async throws {
        let bench = Bench()
        let itsTurnCame = try await waiting(bench, during: {
            switch why {
            case "tap": bench.shortcut(.released, at: 200)
            case "another key": bench.shortcut(.cancelled, at: 700)
            case "closed": bench.hold.closed()
            default:
                #expect(bench.hold.stopsWaiting(), "the person is told")
                #expect(!bench.hold.stopsWaiting(), "once")
            }
        }, turnComes: false)
        #expect(!itsTurnCame)
        #expect(bench.toldToWait == 0)
        #expect(!bench.hold.isSpeaking)
    }

    /// Nothing is heard any more by then: the microphone may be closed.
    @Test func whatIsHandedOverLaterIsNotShownAsListening() async throws {
        let pill = FakeOverlay()
        let assembly = WindowsSessionAssembly(overlay: pill, secrets: InMemorySecretStore(),
                                              microphone: WindowsAudioInput(device: FakeWindowsMicrophone().opened), voicesFolder: folderWithNoVoices())
        let shown = assembly.overlayWhileSpeaking()
        assembly.tail.beginAtThePress()
        assembly.listening.holdBegins()
        assembly.tail.endAtTheRelease()
        assembly.listening.holdEnds()
        assembly.listening.theHoldIsNext()
        await shown.show(state: .listening, detail: nil)
        #expect(pill.recordedStates().isEmpty)
        assembly.listening.dropTheHold()
        await shown.show(state: .listening, detail: nil)
        #expect(pill.recordedStates().map(\.state) == [.listening])
    }

    /// The request before still ends when the microphone opens: what is said is kept from the press on.
    @Test func aRequestInCourseIsStoppedAndWhatIsSaidIsHeardFromThePress() async throws {
        let bench = Bench(.init(canHold: false, requestGoesOn: true)), said = (1...40).map(Int16.init)
        bench.shortcut(.pressed, at: 0)
        #expect(bench.acted() == [.openInstead])
        await bench.device.isListenedTo()
        bench.say(said)
        bench.shortcut(.released, at: 400)
        bench.microphone.theHoldIsNext()
        #expect(try await bench.heard() == said)
        bench.hold.opened()
        #expect(bench.acted() == [.end(.talk)])
    }

    @Test func aTapOverARequestLeavesNothingOpen() async throws {
        let bench = Bench(.init(canHold: false, requestGoesOn: true))
        bench.shortcut(.pressed, at: 0)
        bench.shortcut(.released, at: 120)
        #expect(bench.hold.isCalledOff && !bench.hold.isSpeaking)
        bench.hold.opened()
        #expect(bench.acted() == [.openInstead, .cancel], "no typing field")
    }

    /// The request is stopped, and only then is anything opened: a hold that comes meanwhile is heard, and the tap alone frees the keys.
    @Test func afterATapOverARequestTheNextHoldIsHeard() {
        let bench = Bench(.init(canHold: false, requestGoesOn: true))
        bench.shortcut(.pressed, at: 0)
        bench.shortcut(.released, at: 120)
        bench.shortcut(.pressed, at: 200)
        #expect(!bench.hold.endsCalledOff(), "it still opens, for this one")
        bench.microphone.theHoldIsNext()
        #expect(bench.hold.opened(), "with no microphone opened for it either")
        bench.shortcut(.released, at: 1_200)
        #expect(bench.acted() == [.openInstead, .reopen, .end(.talk)])

        bench.shortcut(.pressed, at: 2_000)
        bench.shortcut(.released, at: 2_120)
        #expect(bench.hold.endsCalledOff() && !bench.hold.isHolding)
        bench.shortcut(.pressed, at: 3_000)
        #expect(bench.acted() == [.openInstead, .openInstead])
    }

    /// The microphone is somebody's already: this opens none, and closes none.
    @Test func aHoldOverAListeningOnlyTakesIt() {
        let bench = Bench(.init(canHold: false, isListening: true))
        bench.shortcut(.pressed, at: 0)
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [.join, .end(.talk)])
        bench.shortcut(.pressed, at: 2_000)
        bench.shortcut(.released, at: 2_100)
        #expect(bench.acted() == [.join, .passThrough], "a tap closes it")
        #expect(bench.device.asked.buffers == [])
    }

    /// With no voice, the press keeps its old meaning, once the shortcut comes up.
    @Test func whereNothingCanBeSaidNoMicrophoneOpens() async throws {
        let bench = Bench(.init(canHold: false))
        bench.shortcut(.pressed, at: 0)
        #expect(bench.acted() == [])
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [.passThrough])
        #expect(bench.device.asked.buffers == [])
    }

    /// The voice that seemed configured is unavailable when the session is ready. Nobody else opens the microphone,
    /// and the reservation ends.
    @Test func theBarOpensTheMicrophoneWithoutWaitingForTheSession() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(Foundation.UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = FakeWindowsMicrophone()
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                              microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        // A configured voice at key down that the first session discovers is no longer available.
        assembly.stateLock.withLock { assembly.voiceState.canListen = true }
        let bar = Task { await assembly.listenForTheBar() }
        await device.isListenedTo()
        bar.cancel()
        _ = await bar.value
        await assembly.stop()
        await device.isClosed()
    }

    /// The keys of the shortcut call the app, and are not somebody typing over what it does.
    @Test func theShortcutIsNoTyping() {
        // MOD_CONTROL | MOD_ALT and Space; bits 2 and 4 are the left Ctrl and the left Alt, 3 and 5 the right ones.
        let shortcut: UInt32 = 0x3 << 16 | 0x20
        #expect(versailles_win_hooks_is_shortcut(shortcut, 0x20, 1 << 2 | 1 << 4) == 1)
        #expect(versailles_win_hooks_is_shortcut(shortcut, 0x20, 1 << 3 | 1 << 5) == 1)
        #expect(versailles_win_hooks_is_shortcut(shortcut, 0x20, 0) == 0, "a space typed")
        #expect(versailles_win_hooks_is_shortcut(shortcut, 0x20, 1 << 2 | 1 << 4 | 1) == 0, "another shortcut")
        #expect(versailles_win_hooks_is_shortcut(shortcut, 0x41, 1 << 2 | 1 << 4) == 0)
        #expect(versailles_win_hooks_is_shortcut(0, 0, 0) == 0, "none registered")
    }

    @Test func aPressTheVoiceTestTookDoesNothing() async throws {
        let bench = Bench(.init(canHold: true, isTaken: true))
        bench.shortcut(.pressed, at: 0)
        bench.shortcut(.released, at: 900)
        #expect(bench.acted() == [])
        #expect(bench.device.asked.buffers == [])
    }
}

/// A microphone that hears nothing, and closes only when the test lets it.
private final class SlowToClose: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (opens: 0, closes: 0)
    private let (allowed, allow) = AsyncStream<Void>.makeStream()
    let level = AsyncStream<Float> { $0.finish() }, latency = Duration.zero
    var opens: Int { lock.withLock { counts.opens } }
    var closes: Int { lock.withLock { counts.closes } }
    func letItClose() { allow.finish() }

    func start(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        lock.withLock { counts.opens += 1 }
        return AsyncThrowingStream { _ in }
    }
    func stop() async {
        lock.withLock { counts.closes += 1 }
        for await _ in allowed {}
    }
}

private final class PrewarmingSpeechToText: SpeechToTextProvider, SpeechPrewarming, @unchecked Sendable {
    let id = ProviderID(rawValue: "prewarming-test")
    let kind = ProviderKind.speechToText
    let displayName = "Prewarming test"
    let capabilities: Set<Capability> = [.speechToText]
    private let lock = NSLock()
    private var preparations = 0

    var prepared: Int { lock.withLock { preparations } }
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        FakeSpeechToTextSession(script: [])
    }
    func prepareForListening(locale: String) async { lock.withLock { preparations += 1 } }
}

extension WindowsHoldToTalkTests {
    /// The microphone of the first press is still closing as the second one goes down and is called off.
    @Test func aPressCalledOffBeforeItsMicrophoneOpensNeverOpensIt() async throws {
        let device = SlowToClose(), tail = MicrophoneTail(now: { WindowsAudioInput.hostTimeNanos() })
        defer { device.letItClose() }
        let hold = WindowsHoldToTalk(microphone: SharedMicrophone(device, tail: tail), tail: tail, situation: { .init(canHold: true) }, act: { _ in })
        let start = WindowsAudioInput.hostTimeNanos()
        func pressAndCallOff(at moment: UInt64, meanwhile: () async -> Void = {}) async {
            hold.shortcut(.pressed, at: moment)
            await meanwhile()
            hold.shortcut(.cancelled, at: moment + 100_000_000)
            hold.closed()
            hold.shortcut(.released, at: moment + 200_000_000)
        }
        func eventually(_ isDone: () -> Bool) async {
            for _ in 0..<500 where !isDone() { try? await Task.sleep(for: .milliseconds(10)) }
        }
        await pressAndCallOff(at: start) { await eventually { device.opens == 1 } }
        await eventually { device.closes == 1 }
        await pressAndCallOff(at: start + 1_000_000_000)
        device.letItClose()
        try await Task.sleep(for: .milliseconds(200))
        #expect(device.opens == 1)
    }

    @Test func theFirstPressPreparesTheRecognizerBeforeTheSessionExists() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-win-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recognizer = PrewarmingSpeechToText()
        let device = FakeWindowsMicrophone()
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                              microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = recognizer
        assembly.use(hooks)
        #expect(assembly.stateLock.withLock { assembly.voiceState.speechToText == nil })
        await assembly.prepareVoiceForListening()
        #expect(recognizer.prepared == 1)
        #expect(assembly.stateLock.withLock { assembly.voiceState.speechToText as? PrewarmingSpeechToText } === recognizer)
        #expect(assembly.currentSession() == nil)
        await assembly.stop()
    }
}

extension WindowsPillTests {
    /// The request was said and the key let go: until it is text, another press says to wait, and opens no microphone.
    @Test(.timeLimit(.minutes(1))) func aPressBeforeTheWordsArriveSaysToWait() async throws {
        let host = WindowsUIHost(languages: ["pt-BR"]), device = FakeWindowsMicrophone()
        defer { host.stop() }
        let assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(), microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        _ = host.followShortcut(for: assembly, situation: { .init(canHold: true) }, act: { _ in })
        let key = try #require(host.onShortcut)

        await assembly.finishHeldUtterance()
        #expect(!assembly.isWaitingForWords, "nothing was listening")
        assembly.noteSession(.stateChanged(.listening))
        await assembly.finishHeldUtterance()
        #expect(assembly.isWaitingForWords)

        key(.pressed, WindowsAudioInput.hostTimeNanos())
        let pill = try #require(await pillSaying("Ainda transcrevendo"))
        #expect(pill == "Ainda transcrevendo\nEsc cancela")
        #expect(device.asked.buffers.isEmpty)

        assembly.noteSession(.stateChanged(.thinking))
        #expect(!assembly.isWaitingForWords)
    }

    /// The line of the bar that teaches to hold the shortcut leaves with the first request said so.
    @Test(.timeLimit(.minutes(1))) func talkingWithTheShortcutTeachesItOnce() async throws {
        let host = WindowsUIHost(languages: ["pt-BR"]), device = FakeWindowsMicrophone()
        defer { host.stop() }
        let suite = "talk-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(), microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        let (actions, send) = AsyncStream<ShortcutHold.Action>.makeStream()
        var received = actions.makeAsyncIterator()
        let hold = host.followShortcut(for: assembly, situation: { .init(canHold: true) }, act: { send.yield($0) }, defaults: defaults)
        let key = try #require(host.onShortcut)
        let pressed = WindowsAudioInput.hostTimeNanos() - 3_000_000_000
        key(.pressed, pressed)
        #expect(await received.next() == .open)
        key(.released, pressed + 1_800_000_000)
        #expect(!defaults.bool(forKey: TalkHint.learnedKey), "nothing is heard yet")
        hold.opened()
        #expect(await received.next() == .end(.talk))
        #expect(defaults.bool(forKey: TalkHint.learnedKey))
    }

    private func pillSaying(_ words: String) async -> String? {
        for _ in 0..<200 {
            let window = ownWindow("VersaillesPill")
            var text = [WCHAR](repeating: 0, count: 256)
            let count = GetWindowTextW(window, &text, 256)
            let said = String(decoding: text.prefix(Int(count)), as: UTF16.self)
            if said.contains(words) { return said }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// The shortcut, the capture thread, the real pipeline and an invented transcript. The recognizer comes after the release.
    @Test(.timeLimit(.minutes(1))) func theHeldRequestReachesTheRecognizerOnce() async throws {
        let host = WindowsUIHost(), device = FakeWindowsMicrophone()
        defer { host.stop() }
        let assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(), microphone: WindowsAudioInput(device: device.opened), voicesFolder: folderWithNoVoices())
        let (actions, send) = AsyncStream<ShortcutHold.Action>.makeStream()
        var received = actions.makeAsyncIterator()
        let hold = host.followShortcut(for: assembly, situation: { .init(canHold: true) }, act: { send.yield($0) })
        let key = try #require(host.onShortcut)
        let pressed = (WindowsAudioInput.hostTimeNanos() - 3_000_000_000) / 100 * 100
        key(.pressed, pressed)
        #expect(await received.next() == .open)
        await device.isListenedTo()
        // A pause that would end a plain request. Both sides belong to this one.
        let packets = (0..<180).map { index in
            FakeWindowsMicrophone.Packet(samples: Array(repeating: index < 30 || index >= 150 ? 12_000 : 0, count: 160),
                                         began: pressed + UInt64(index) * 10_000_000)
        }
        device.hear(packets)
        key(.released, pressed + 1_800_000_000)
        #expect(assembly.tail.releasedAt == pressed + 1_800_000_000)

        let now = Date()
        let recognizer = FakeSpeechToText(script: [.init(id: UUID(), text: "teste", isFinal: true, locale: "pt-BR",
                                                        startedAt: now, updatedAt: now, providerID: "fake-stt")])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: assembly.listening.requests, speechToText: recognizer,
                                                        hostTime: { WindowsAudioInput.hostTimeNanos() },
                                                        releasedAt: { assembly.tail.releasedAt }))
        let voice = CalledVoiceIO(pipeline)
        assembly.stateLock.withLock { assembly.voiceState.called = voice }
        let events = voice.events
        // As the app does: what the shortcut heard is given to nobody else.
        assembly.listening.theHoldIsNext()
        voice.press(held: true)
        try await voice.startListening(locale: "pt-BR", format: try #require(WindowsHoldToTalk.inputOfARequest.format))
        hold.opened()
        #expect(await received.next() == .end(.talk))
        await assembly.finishHeldUtterance()
        var finals: [RequestOrigin] = []
        for await event in events {
            if case let .transcript(words) = event, words.isFinal { finals.append(words.origin) }
            if event == .endpointReached { break }
        }
        #expect(finals == [.shortcut])
        let session = try #require(await recognizer.createdSessions().first)
        #expect(session.didFinishInput())
        #expect(session.appendedChunks().count == packets.count)
        #expect(device.asked.buffers.count == 1)
        #expect(device.asked.stops == 1)
        await voice.stopListening()
    }
}
