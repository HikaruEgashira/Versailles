import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// A voice model that loads when the test lets it, and then writes a word for each 0.4 s of voice it is given.
private final class SlowModel: @unchecked Sendable {
    static let voice: Int16 = 12_000, word = 6_400
    let gate = Gate()
    private let words: [String]
    /// How long a reading takes, after the first ones that are quick: a busy computer, or a weak one.
    let readingTakes = OSAllocatedUnfairLock(initialState: (quick: 0, each: Duration.zero))
    init(_ words: String = "Versailles abre a calculadora") { self.words = words.split(separator: " ").map(String.init) }
    private let state = OSAllocatedUnfairLock(initialState: (fails: false, loads: 0, unloads: 0))
    var loads: Int { state.withLock { $0.loads } }
    var unloads: Int { state.withLock { $0.unloads } }
    func fails(_ fails: Bool) { state.withLock { $0.fails = fails } }

    func engine(in folder: URL = URL(fileURLWithPath: "/nada"), keeps: Bool = true, idle: Duration = .seconds(60)) -> WindowsParakeet {
        let hooks = WindowsParakeet.Hooks(load: { [self] _, _, _ in
            // Ten seconds each, for a computer that is busy with the other tests. Longer than the test may take: loaded before the test
            // lets it, what was asked would be done too soon.
            for _ in 0..<9 { gate.waits() }
            return state.withLock {
                $0.loads += 1
                return $0.fails ? nil : UnsafeMutableRawPointer(bitPattern: 1)
            }
        }, lastFault: { 0 }, unload: { [self] in if $0 != nil { state.withLock { $0.unloads += 1 } } }, read: { [words, readingTakes] _, samples, _ in
            let takes = readingTakes.withLock {
                guard $0.quick > 0 else { return $0.each }
                $0.quick -= 1
                return .zero
            }
            Thread.sleep(forTimeInterval: takes / .seconds(1))
            let said = samples.indices.filter { samples[$0] == Float(Self.voice) / 32_768 }
            let count = min(words.count, (said.count + Self.word / 2) / Self.word)
            guard count > 0, let last = said.last else { return .init(text: "", wordMarks: []) }
            return .init(text: words[..<count].joined(separator: " "),
                         wordMarks: (0..<count).map { said[min(said.count - 1, $0 * Self.word)] } + [last])
        })
        return WindowsParakeet(folder: folder, idleTimeout: idle, keepLoaded: { keeps },
                               personalWords: { PersonalWords([]) }, hooks: hooks)
    }
}

/// The microphone of the name, 10 ms at a time.
private final class Room: AudioInput {
    private let sound = OSAllocatedUnfairLock(initialState: AsyncThrowingStream<AudioChunk, Error>.Continuation?.none)
    var isOpen: Bool { sound.withLock { $0 != nil } }
    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }

    func start(_: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        sound.withLock { $0 = continuation }
        return stream
    }
    func stop() async {
        sound.withLock {
            defer { $0 = nil }
            return $0
        }?.finish()
    }
    func hear(_ sample: Int16) {
        let data = [Int16](repeating: sample, count: 160).withUnsafeBufferPointer { Data(buffer: $0) }
        sound.withLock { $0 }?.yield(AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: data,
                                                hostTimeNanos: WindowsAudioInput.hostTimeNanos()))
    }
}

/// What the listening for the name is given, as it comes. Each piece is known by its first sample.
private final class Given: Sendable {
    private let frames = OSAllocatedUnfairLock(initialState: [WakeAudioFrame]())
    private let reading: Task<Void, Never>
    init(_ stream: AsyncStream<WakeAudioFrame>) {
        let frames = frames
        reading = Task { for await frame in stream { frames.withLock { $0.append(frame) } } }
    }
    var pieces: [Int] { frames.withLock { $0.map { Int($0.chunk.data.withUnsafeBytes { $0.load(as: Int16.self) }) } } }
    var ages: [Duration] { frames.withLock { $0.map(\.age) } }
    func all() async { await reading.value }
}

@Suite("What the microphone of the name keeps while the voice model loads", .timeLimit(.minutes(1)))
struct NameMicrophoneWhileLoadingTests {
    private let room = Room(), model = SlowModel()

    private func open(_ engine: WindowsParakeet, holds: Int = MicrophoneTail.piecesWaiting,
                      failed: @escaping @Sendable () -> Void = {}) async throws -> (NameMicrophone, Given) {
        let microphone = NameMicrophone(room, tail: MicrophoneTail(now: { WindowsAudioInput.hostTimeNanos() }), mayOpen: { true },
                                        model: { engine }, modelFailed: failed, holds: holds)
        return (microphone, Given(try await microphone.startWakeListening()))
    }

    private func hears(_ pieces: ClosedRange<Int>) async throws {
        for piece in pieces { room.hear(Int16(piece)) }
        // Taken by the microphone before anything changes.
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test func allOfItIsGivenOnceInOrderWithItsAge() async throws {
        model.gate.shut()
        let engine = model.engine(), (microphone, given) = try await open(engine)
        try await hears(1...40)
        try await Task.sleep(for: .milliseconds(300))
        #expect(given.pieces.isEmpty)
        model.gate.open()
        try await eventually("it loaded") { engine.isLoaded }
        try await hears(41...60)
        await microphone.stopWakeListening()
        await given.all()
        #expect(given.pieces == Array(1...60))
        #expect(given.ages.prefix(40).allSatisfy { $0 >= .milliseconds(300) })
        #expect(given.ages.suffix(19).allSatisfy { $0 < .milliseconds(100) })
    }

    @Test func onlyTheLastPiecesAreKept() async throws {
        model.gate.shut()
        let engine = model.engine(), (microphone, given) = try await open(engine, holds: 5)
        try await hears(1...20)
        model.gate.open()
        try await eventually("it loaded") { engine.isLoaded }
        try await hears(21...21)
        await microphone.stopWakeListening()
        await given.all()
        // The five that waited, and the one that found it loaded.
        #expect(given.pieces == Array(16...21))
    }

    enum End: CaseIterable { case theListeningStops, theShortcutTakesTheMicrophone }

    @Test("Nothing kept is given once the listening is over", arguments: End.allCases) func over(_ end: End) async throws {
        model.gate.shut()
        let engine = model.engine(), (microphone, given) = try await open(engine)
        try await hears(1...10)
        if end == .theShortcutTakesTheMicrophone { microphone.yieldWakeMicrophone() } else { await microphone.stopWakeListening() }
        model.gate.open()
        try await eventually("it loaded") { engine.isLoaded }
        try await hears(11...20)
        await microphone.stopWakeListening()
        await given.all()
        #expect(given.pieces.isEmpty)
    }

    @Test func whatNobodyCanReadIsDroppedAndItIsSaid() async throws {
        model.fails(true)
        model.gate.shut()
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let engine = model.engine(), (microphone, given) = try await open(engine) { failures.withLock { $0 += 1 } }
        try await hears(1...10)
        model.gate.open()
        try await eventually("it cannot load") { engine.didFailToLoad }
        try await hears(11...12)
        await microphone.stopWakeListening()
        await given.all()
        #expect(given.pieces == [11, 12])
        #expect(failures.withLock { $0 } == 1)
    }

    /// Unloaded after a while with nothing to read, it loads again as the microphone opens, and not when somebody calls. Once it was
    /// there, nothing waits for it any more: a reading brings it back by itself.
    @Test func aModelThatLeftTheMemoryIsLoadedAsTheMicrophoneOpens() async throws {
        let engine = model.engine(keeps: false, idle: .seconds(2))
        try await eventually("it left the memory") { model.unloads == 1 }
        model.gate.shut()
        let (microphone, given) = try await open(engine)
        try await eventually("it loads") { model.gate.isReached }
        try await hears(1...5)
        #expect(given.pieces.isEmpty)
        model.gate.open()
        try await eventually("it loaded") { engine.isLoaded }
        try await hears(6...6)
        try await eventually("it left again") { model.unloads == 2 }
        try await hears(7...9)
        await microphone.stopWakeListening()
        await given.all()
        #expect(given.pieces == Array(1...9))
    }
}

/// The app's own session and listening for the name, over a voice model that is not in the memory yet when the person speaks. The
/// sound keeps coming, as from a microphone that is open.
@Suite("Called by the name while the voice model loads", .timeLimit(.minutes(1))) @MainActor struct CalledWhileLoadingTests {
    @MainActor private final class App {
        let bench: Bench, assembly: WindowsSessionAssembly, host: LinuxUIHost, hands = CountingHands()
        let model: SlowModel, room = Room(), request = SpokenMicrophone(), shell = FakeShell { $0 == "Notice" ? "true" : "null" }
        /// Pieces of voice still to come, and of quiet that came.
        private let pieces = OSAllocatedUnfairLock(initialState: (voice: 0, quiet: 0))
        private var sound: Task<Void, Never>?

        /// Without the `name`, only the shortcut. The model does not load until the test lets it.
        init(fails: Bool = false, name: Bool = true, hears: String = "Versailles abre a calculadora",
             keeps: Bool = true, idle: Duration = .seconds(60)) async throws {
            (bench, model) = (try Bench(), SlowModel(hears))
            try bench.voice.pretendToHave(.parakeet)
            host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: shell.way))
            assembly = WindowsSessionAssembly(uiHost: host, overlay: WindowsOverlay(host: host), secrets: bench.secrets, transport: MockHTTPTransport(),
                                              configurationStore: bench.store, microphone: WindowsAudioInput(device: request.device),
                                              soundPlaying: { false })
            assembly.voiceModels = bench.voice
            // With the computer busy the microphone takes longer to open than the app waits for one that never answers.
            assembly.voiceSession.opensWithin(.seconds(60))
            let (model, room, pieces) = (model, room, pieces)
            model.fails(fails)
            model.gate.shut()
            assembly.test = .init(observer: EditorInFront(), executor: hands, parakeet: { model.engine(in: $0, keeps: keeps, idle: idle) },
                                  nameMicrophone: room)
            sound = Task.detached {
                // A tenth of a second at a time: a busy computer is late at each wake-up.
                while !Task.isCancelled {
                    for _ in 0..<10 {
                        let isVoice = pieces.withLock { pieces in
                            guard pieces.voice > 0 else {
                                pieces.quiet += 1
                                return false
                            }
                            pieces.voice -= 1
                            return true
                        }
                        room.hear(isVoice ? SlowModel.voice : 10)
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            await assembly.setSilentMode(true)
            await assembly.start()
            await assembly.hasOnly([InstalledApp(displayName: "Calculadora", bundleID: "org.example.Calculator", path: "/usr/bin/true")])
            await assembly.personReturned()
            assembly.applyWake(WakeSettings(isEnabled: name, phrases: ["Versailles"], followUpEnabled: false, preferredLanguages: ["pt-BR"]))
            if name {
                try await comes("it loads, and the microphone is open") { model.gate.isReached && room.isOpen }
            } else {
                // The app first listens as the settings saved in this computer say: until that is closed, its sound is what a press takes.
                await assembly.voiceSession.wake?.controller?.settled()
            }
        }

        var notices: Int { shell.everythingAsked.filter { $0.method == "Notice" }.count }
        var wake: WindowsWakeState { get throws { try #require(assembly.voiceSession.wake) } }

        /// "Versailles, abre a calculadora", after a moment of quiet. It returns longer after that than the listening for the name
        /// waits for the words of a sentence.
        func calls() async throws {
            // Counted in sound and not in time: with less than a short pause before it, it would be the end of another sentence.
            let quiet = pieces.withLock { $0.quiet }
            try await comes("a moment of quiet") { pieces.withLock { $0.quiet } >= quiet + 60 }
            pieces.withLock { $0.voice = 160 }
            try await comes("it is said") { pieces.withLock { $0.voice } == 0 }
            // Four seconds of it, counted in sound: in time, a busy computer would have more waiting than is kept.
            let after = pieces.withLock { $0.quiet }
            try await comes("four seconds of quiet") { pieces.withLock { $0.quiet } >= after + 400 }
        }
        /// The shortcut held while the words are said, and let go.
        func asksWithTheShortcut() async throws {
            let press = WindowsAudioInput.hostTimeNanos() - 5_000_000_000
            assembly.heard(.shortcut(.pressed, at: press))
            try await comes("it listens") { await assembly.currentSession()?.state == .listening && request.isOpen }
            request.hear([Int16](repeating: 10, count: 20) + [Int16](repeating: SlowModel.voice, count: 120) + [Int16](repeating: 10, count: 40),
                         from: press)
            assembly.heard(.shortcut(.released, at: press + 2_000_000_000))
        }
        func end() async {
            sound?.cancel()
            await assembly.stop()
            host.stop()
            bench.end()
        }
    }

    enum Out: CaseIterable { case neverLoaded, leftTheMemory }

    @Test("A request with the shortcut is done once the model is there", arguments: Out.allCases) func theShortcut(_ out: Out) async throws {
        let app = try await App(name: false, hears: "abre a calculadora", keeps: false, idle: .milliseconds(200))
        if out == .leftTheMemory {
            app.model.gate.open()
            app.assembly.parakeetInUse()?.prepare()
            try await eventually("it left the memory") { app.model.unloads >= 1 }
            app.model.gate.shut()
        }
        try await app.asksWithTheShortcut()
        try await Task.sleep(for: .milliseconds(700))
        #expect(await app.hands.actions.isEmpty)
        app.model.gate.open()
        try await eventually("something is done") { await !app.hands.actions.isEmpty }
        #expect(await app.hands.actions == [.openApplication(name: "Calculadora")])
        await app.end()
    }

    @Test func whoAskedAModelThatDoesNotLoadIsTold() async throws {
        let app = try await App(fails: true, name: false)
        app.model.gate.open()
        try await app.asksWithTheShortcut()
        let why = VoiceProblem.preparationFailed.message(on: .linux)
        try await eventually("the pill says why") { app.shell.everythingAsked.contains { $0.arguments.contains(why) } }
        #expect(await app.hands.actions.isEmpty)
        await app.end()
    }

    @Test func theCallIsDoneOnceWhenTheModelIsThere() async throws {
        let app = try await App()
        try await app.calls()
        #expect(await app.hands.actions.isEmpty)
        app.model.gate.open()
        try await comes("something is done") { await !app.hands.actions.isEmpty }
        try await Task.sleep(for: .seconds(2))
        #expect(await app.hands.actions == [.openApplication(name: "Calculadora")])
        await app.end()
    }

    /// Read in one go after the load, and slowly: the end comes later than the listening waits for one with nothing left to read.
    @Test func aCallIsDoneWholeThoughItIsReadSlowly() async throws {
        let app = try await App()
        app.model.readingTakes.withLock { $0.each = .seconds(1) }
        try await app.calls()
        app.model.gate.open()
        try await comes("something is done") { await !app.hands.actions.isEmpty }
        #expect(await app.hands.actions == [.openApplication(name: "Calculadora")])
        await app.end()
    }

    /// The name is read at once, and the rest takes longer than anything is waited for.
    @Test func aCallNotReadInTimeIsAskedAgainAndNothingIsDone() async throws {
        let app = try await App()
        app.model.readingTakes.withLock { $0 = (quick: 1, each: .seconds(8)) }
        app.model.gate.open()
        try await app.calls()
        // In the language of the computer the test runs on.
        let again = appText("Não entendi o pedido. Repita só o pedido.", "I didn't catch that. Just say the request again.")
        try await comes("asked again") { app.shell.everythingAsked.contains { $0.arguments.contains(again) } }
        try await Task.sleep(for: .seconds(5))
        #expect(await app.hands.actions.isEmpty)
        await app.end()
    }

    @Test func aRequestWithTheShortcutIsDoneWholeThoughItIsReadSlowly() async throws {
        let app = try await App(name: false, hears: "abre a calculadora")
        app.model.gate.open()
        app.model.readingTakes.withLock { $0.each = .seconds(2) }
        try await app.asksWithTheShortcut()
        try await comes("something is done") { await !app.hands.actions.isEmpty }
        #expect(await app.hands.actions == [.openApplication(name: "Calculadora")])
        await app.end()
    }

    @Test func aCallKeptWhenTheScreenLocksIsNeverDone() async throws {
        let app = try await App()
        try await app.calls()
        await app.assembly.personLeft()
        app.model.gate.open()
        await app.assembly.personReturned()
        try await Task.sleep(for: .seconds(3))
        #expect(await app.hands.actions.isEmpty)
        await app.end()
    }

    /// Said once, however many times it is tried, and not again after a request.
    @Test func whoMayCallAModelThatDoesNotLoadIsToldOnce() async throws {
        let app = try await App(fails: true)
        app.model.gate.open()
        try await eventually("the person is told") { app.notices == 1 }
        let wake = try app.wake
        // Whether it would be said after a request: not while it counts as said.
        func isStillToSay() -> Bool {
            var notice = wake.notListening
            notice.aRequestEnded()
            return notice.reason(.recognizerFailed, isSolvingItself: false) != nil
        }
        // The listening can come to rest before its own failure shows, with nothing wrong as far as it knows.
        wake.tellNotListening()
        try await eventually("what was said is forgotten") { isStillToSay() }
        // What would say it after a request.
        wake.notListening.aRequestEnded()
        wake.status.unavailability = .recognizerFailed
        wake.tellNotListening()
        try await eventually("it counts as said again") { !isStillToSay() }
        #expect(app.notices == 1)
        // Tried again with the next microphone.
        await app.assembly.personLeft()
        await app.assembly.personReturned()
        try await eventually("it tries again") { app.model.loads >= 2 }
        try await Task.sleep(for: .milliseconds(500))
        #expect(app.notices == 1)
        #expect(await app.hands.actions.isEmpty)
        await app.end()
    }
}
