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
    init(_ words: String = "Versailles abre a calculadora") { self.words = words.split(separator: " ").map(String.init) }
    private let state = OSAllocatedUnfairLock(initialState: (fails: false, loads: 0, unloads: 0))
    var loads: Int { state.withLock { $0.loads } }
    var unloads: Int { state.withLock { $0.unloads } }
    func fails(_ fails: Bool) { state.withLock { $0.fails = fails } }

    func engine(in folder: URL = URL(fileURLWithPath: "/nada"), keeps: Bool = true, idle: Duration = .seconds(60)) -> WindowsParakeet {
        let hooks = WindowsParakeet.Hooks(load: { [self] _, _, _ in
            // Ten seconds each, for a computer that is busy with the other tests.
            for _ in 0..<4 { gate.waits() }
            return state.withLock {
                $0.loads += 1
                return $0.fails ? nil : UnsafeMutableRawPointer(bitPattern: 1)
            }
        }, lastFault: { 0 }, unload: { [self] in if $0 != nil { state.withLock { $0.unloads += 1 } } }, read: { [words] _, samples, _ in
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
    private struct State {
        var isOpen = false
        var queue: [AudioChunk] = []
        var consumer: CheckedContinuation<AudioChunk?, Never>?
        var nextTime = WindowsAudioInput.hostTimeNanos() - 3_200_000_000
        var enqueued = 0
        var entered = 0
        var waiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }
    private let sound = OSAllocatedUnfairLock(initialState: State())
    var isOpen: Bool { sound.withLock { $0.isOpen } }
    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }

    func start(_: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        sound.withLock { $0.isOpen = true }
        return AsyncThrowingStream { [self] in await nextChunk() }
    }
    func stop() async {
        let (consumer, waiters) = sound.withLock { state -> (CheckedContinuation<AudioChunk?, Never>?, [CheckedContinuation<Void, Never>]) in
            state.isOpen = false
            state.queue.removeAll()
            defer {
                state.consumer = nil
                state.waiters.removeAll()
            }
            return (state.consumer, state.waiters.map(\.continuation))
        }
        consumer?.resume(returning: nil)
        for waiter in waiters { waiter.resume() }
    }
    private func nextChunk() async -> AudioChunk? {
        await withCheckedContinuation { continuation in
            let (immediate, ready) = sound.withLock { state -> (AudioChunk??, [CheckedContinuation<Void, Never>]) in
                state.entered += 1
                // Asking for chunk N+1 proves the caller finished handling chunk N.
                let ready = state.waiters.filter { state.entered > $0.target }.map(\.continuation)
                state.waiters.removeAll { state.entered > $0.target }
                if !state.isOpen { return (.some(nil), ready) }
                if !state.queue.isEmpty { return (.some(state.queue.removeFirst()), ready) }
                state.consumer = continuation
                return (.none, ready)
            }
            for waiter in ready { waiter.resume() }
            if let immediate { continuation.resume(returning: immediate) }
        }
    }
    private func enqueue(_ chunks: [AudioChunk]) -> Int {
        let (consumer, first, target) = sound.withLock { state -> (CheckedContinuation<AudioChunk?, Never>?, AudioChunk?, Int) in
            guard state.isOpen, !chunks.isEmpty else { return (nil, nil, state.enqueued) }
            state.enqueued += chunks.count
            if let consumer = state.consumer {
                state.consumer = nil
                state.queue.append(contentsOf: chunks.dropFirst())
                return (consumer, chunks.first, state.enqueued)
            }
            state.queue.append(contentsOf: chunks)
            return (nil, nil, state.enqueued)
        }
        if let consumer, let first { consumer.resume(returning: first) }
        return target
    }
    func hear(_ sample: Int16) {
        let data = [Int16](repeating: sample, count: 160).withUnsafeBufferPointer { Data(buffer: $0) }
        _ = enqueue([AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: data,
                                hostTimeNanos: WindowsAudioInput.hostTimeNanos())])
    }
    /// Emits `count` 10 ms pieces with monotonic synthetic timestamps, without waiting on the real clock.
    @discardableResult
    func hearTimed(_ sample: Int16, count: Int = 1) -> Int {
        let data = [Int16](repeating: sample, count: 160).withUnsafeBufferPointer { Data(buffer: $0) }
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let chunks = sound.withLock { state -> [AudioChunk] in
            guard state.isOpen else { return [] }
            return (0..<count).map { _ in
                state.nextTime += 10_000_000
                return AudioChunk(format: format, data: data, hostTimeNanos: state.nextTime)
            }
        }
        return enqueue(chunks)
    }
    /// Returns once the consumer has finished handling chunk `target` and asked for the next one.
    func waitUntilConsumed(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let done = sound.withLock { state -> Bool in
                if !state.isOpen || state.entered > target { return true }
                state.waiters.append((target, continuation))
                return false
            }
            if done { continuation.resume() }
        }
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
        /// Quiet chunks keep arriving so the microphone notices once the model finishes loading.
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
            let (model, room) = (model, room)
            model.fails(fails)
            model.gate.shut()
            assembly.test = .init(observer: EditorInFront(), executor: hands, parakeet: { model.engine(in: $0, keeps: keeps, idle: idle) },
                                  nameMicrophone: room)
            sound = Task.detached {
                while !Task.isCancelled {
                    room.hearTimed(10)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            await assembly.setSilentMode(true)
            await assembly.start()
            await assembly.hasOnly([InstalledApp(displayName: "Calculadora", bundleID: "org.example.Calculator", path: "/usr/bin/true")])
            await assembly.personReturned()
            assembly.applyWake(WakeSettings(isEnabled: name, phrases: ["Versailles"], followUpEnabled: false, preferredLanguages: ["pt-BR"]))
            if name {
                try await eventually("it loads, and the microphone is open") { model.gate.isReached && room.isOpen }
            } else {
                // The app first listens as the settings saved in this computer say: until that is closed, its sound is what a press takes.
                await assembly.voiceSession.wake?.controller?.settled()
            }
        }

        var notices: Int { shell.everythingAsked.filter { $0.method == "Notice" }.count }
        var wake: WindowsWakeState { get throws { try #require(assembly.voiceSession.wake) } }

        /// "Versailles, abre a calculadora", framed by quiet with synthetic 10 ms timestamps, held by the microphone before the model loads.
        func calls() async throws {
            room.hearTimed(10, count: 60)
            room.hearTimed(SlowModel.voice, count: 160)
            let last = room.hearTimed(10, count: 100)
            await room.waitUntilConsumed(last)
        }
        /// The shortcut held while the words are said, and let go.
        func asksWithTheShortcut() async throws {
            let press = WindowsAudioInput.hostTimeNanos() - 5_000_000_000
            assembly.heard(.shortcut(.pressed, at: press))
            try await eventually("it listens") { await assembly.currentSession()?.state == .listening && request.isOpen }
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
        try await eventually("something is done") { await !app.hands.actions.isEmpty }
        try await Task.sleep(for: .seconds(2))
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
