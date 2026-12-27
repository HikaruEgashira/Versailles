import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// Writes what the test tells it at each moment of the recording, and at the end of each sentence. With no final left, it writes nothing.
struct WrittenSpeech: SpeechToTextProvider {
    let id = ProviderID(rawValue: "teste"), kind = ProviderKind.speechToText, displayName = "Teste"
    let capabilities: Set<Capability> = [.speechToText]
    let partials: [(at: Double, text: String)]
    let finals: [String]
    /// One more partial, written once the sentence ended.
    let tail: String?
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { Session(partials, finals, tail) }

    private final class Session: SpeechToTextSession, @unchecked Sendable {
        private let (words, write) = AsyncStream<Transcript>.makeStream()
        private let (asked, ask) = AsyncStream<Void>.makeStream()
        private let lock = NSLock()
        private var partials: [(at: Double, text: String)], finals: [String], tail: String?, heard = 0.0

        init(_ partials: [(at: Double, text: String)], _ finals: [String], _ tail: String?) { (self.partials, self.finals, self.tail) = (partials, finals, tail) }

        var transcripts: AsyncThrowingStream<Transcript, Error> {
            AsyncThrowingStream { [words, ask] in
                ask.yield()
                return await words.first { _ in true }
            }
        }

        /// The time of the recording jumps: no more of it is heard until the partial was taken, or it would wait for the next sound.
        func append(_ chunk: AudioChunk) async throws {
            let due = lock.withLock {
                heard += Double(chunk.data.count) / 32_000
                defer { partials.removeAll { $0.at <= heard } }
                return partials.filter { $0.at <= heard }.map(\.text)
            }
            for text in due { await say(text, isFinal: false) }
        }
        func finishInput() async throws {
            let (tail, final) = lock.withLock {
                defer { self.tail = nil }
                return (self.tail, finals.isEmpty ? nil : finals.removeFirst())
            }
            if let tail { await say(tail, isFinal: false) }
            if let final { await say(final, isFinal: true) } else { write.finish() }
        }
        func cancel() async { write.finish(); ask.finish() }

        /// Each partial comes with a pause after it.
        private func say(_ text: String, isFinal: Bool) async {
            // Whoever reads them is there, and the one before was taken.
            _ = await asked.first { _ in true }
            write.yield(Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                   providerID: "teste", endsSegment: !isFinal))
            guard !isFinal else { return }
            _ = await asked.first { _ in true }
            ask.yield()
        }
    }
}

/// The gate of the app, which may also take its time, or ask about everything.
private actor SlowGate: StepGate {
    enum Way { case judges, holds, asks, asksLate }
    private let way: Way
    private let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
    private let (held, release) = AsyncStream<Void>.makeStream()
    private(set) var seen = 0
    /// Who may have said each request, as the session tells it.
    private(set) var speakers: [RequestSpeaker] = []

    init(_ way: Way) { self.way = way }

    nonisolated func letGo() { release.finish() }

    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        seen += 1
        speakers.append(context.speaker)
        switch way {
        case .judges: return await gate.evaluate(step: step, context: context)
        case .holds:
            // Until the request is stopped, or the test lets it go.
            for await _ in held {}
            return .allow
        case .asks, .asksLate:
            if way == .asksLate { for await _ in held {} }
            return .confirm(request: ConfirmationRequest(id: UUID(), summary: "Abrir o programa?", risk: .medium, step: step,
                                                         expiresAt: Date().addingTimeInterval(3600)),
                            evaluation: SafetyEvaluation(verdict: .confirm, risk: .medium, reasons: [], summary: "Abrir o programa?",
                                                         requiresPhysicalConfirmation: false, voiceConfirmationAllowed: true,
                                                         sessionRememberAllowed: false))
        }
    }
}

/// The router of the app, which takes `talk` for no request. Anything else opens the painting.
private struct HearsTalk: TurnRouter {
    let base: InvokedRouter
    let talk: String
    let said: OSAllocatedUnfairLock<[String]>

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        said.withLock { $0.append(transcript.text) }
        if transcript.text == talk { return .ignore }
        var request = transcript
        request.text = "abre a pintura"
        return try await base.route(transcript: request, context: context)
    }
}

/// Programs that do not open: each one asked for is written down, and is then the one in front.
private struct Programs: ApplicationController {
    let asked = FakeApplicationController()
    let screen: FakeAccessibilityReader

    static func screen(of app: AppRef) -> AccessibilitySnapshot { AccessibilitySnapshot(app: app, windowTitle: app.name, elements: [ScreenElement(id: ElementID(rawValue: "ajuda"), role: .button, rawRole: "Button", label: "Ajuda", app: app)], capturedAt: Date()) }

    func open(application: String) async throws -> AppRef {
        let app = try await asked.open(application: application)
        screen.setSnapshots([Self.screen(of: app)], frontmost: app)
        return app
    }
    func open(url: URL) async throws { try await asked.open(url: url) }
    func open(url: URL, with application: AppRef) async throws { try await asked.open(url: url, with: application) }
    func activate(_ app: AppRef) async throws { try await asked.activate(app) }
    func runningApplications() async throws -> [AppRef] { try await asked.runningApplications() }
}

/// Keeps what is shown. Its buttons are pressed by nobody.
private final class Pill: Overlay, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [(state: AgentState, detail: String?)] = [], questions = 0, said: [String] = []
    private let (stopSeen, seeStop) = AsyncStream<Void>.makeStream()
    /// Showing that it was stopped takes until `letGo`: what the session does after that waits.
    let isSlowToStop: Bool

    init(isSlowToStop: Bool = false) { self.isSlowToStop = isSlowToStop }

    var shown: [(state: AgentState, detail: String?)] { lock.withLock { states } }
    var asked: Int { lock.withLock { questions } }
    /// Why an answer did not count.
    var hints: [String] { lock.withLock { said } }
    func showConfirmationHint(_ text: String) async { lock.withLock { said.append(text) } }
    func letGo() { seeStop.finish() }
    func show(state: AgentState, detail: String?) async {
        lock.withLock { states.append((state, detail)) }
        if isSlowToStop, state == .interrupted { for await _ in stopSeen {} }
    }
    func highlight(_ rect: Rect, style: HighlightStyle) async {}
    func showPointerIntent(at point: Point) async {}
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        lock.withLock { questions += 1 }
        try? await Task.sleep(for: .seconds(3600))
        return false
    }
    func hide() async {}
}

/// Tells whether a question looked for sound since it came: what it did not look at, nobody knows.
private final class WatchedPlayback: MediaPlaybackProbing, @unchecked Sendable {
    private let lock = NSLock(), playing: Bool
    private var askedOfACall = false, looked = false
    init(_ playing: Bool) { self.playing = playing }
    var wasLookedAt: Bool { lock.withLock { looked } }
    func isAudioPlaying() async -> Bool? { playing }
    func isInACall() async -> Bool? {
        lock.withLock { askedOfACall = true }
        return false
    }
    func isAnySoundPlaying() async -> Bool? {
        // Only a question asks of a call, and of sound right after.
        lock.withLock { looked = askedOfACall }
        return playing
    }
}

/// A recorded sentence, the recognizer's partials and its final, through the microphone, the voice, the session and the pill of the
/// app. No program opens: the ones asked for are written down.
@Suite("A sentence that starts before its end", .timeLimit(.minutes(2)))
struct WindowsLiveSpeechTests {
    private static let notepad = #"c:\teste\notas.exe"#, painting = #"c:\teste\pintura.exe"#

    private struct Bench {
        /// The tone goes from 0,5 s to 2,5 s, and from 5 s to 6 s: it stops in the middle of the first one.
        let clock = JumpingClock(until: .seconds(2))
        let programs: Programs
        var opened: [String] { programs.asked.recordedOpenedApplications() }
        /// How much later it is for the session: the recording goes by in no time.
        let later = OSAllocatedUnfairLock(initialState: Duration.zero)
        /// What reached the router, with something `takenForTalk`.
        let said = OSAllocatedUnfairLock(initialState: [String]())
        let pill: Pill
        let playback: WatchedPlayback
        let gate: SlowGate
        let recording: AgentTestAudioInput
        let voice: CalledVoiceIO
        let session: SessionCoordinator
        let assembly: WindowsSessionAssembly
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-teste-\(UUID().uuidString)", isDirectory: true)

        init(_ partials: [(at: Double, text: String)], finals: [String], tail: String? = nil, gate way: SlowGate.Way = .judges, soundPlaying: Bool = false,
             isSlowToStop: Bool = false, takenForTalk: String? = nil) async throws {
            pill = Pill(isSlowToStop: isSlowToStop)
            playback = WatchedPlayback(soundPlaying)
            let began = WindowsAudioInput.hostTimeNanos()
            let tone = (0..<112_000).map { (8_000..<40_000).contains($0) || (80_000..<96_000).contains($0) ? Int16(8_000 * sin(Double($0) * 2 * .pi * 440 / 16_000)) : 0 }
            recording = AgentTestAudioInput(room: AgentTestRoom(recording: AgentTestWAV(samples: tone), clock: clock, hostTime: { began }))
            assembly = WindowsSessionAssembly(overlay: pill, secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")), microphone: recording, voicesFolder: folderWithNoVoices())
            voice = CalledVoiceIO(VoicePipeline(dependencies: .init(
                audioInput: recording, speechToText: WrittenSpeech(partials: partials, finals: finals, tail: tail), textToSpeech: FakeTextToSpeech(),
                audioOutput: FakeAudioOutput(), hostTime: { WindowsAudioInput.hostTimeNanos() }
            )), soundPlaying: { soundPlaying })
            let catalog = InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Bloco de Notas", bundleID: notepad, path: notepad),
                InstalledApp(displayName: "Pintura", bundleID: painting, path: painting),
            ])
            let grammar = FastPathEngine(appResolver: catalog)
            assembly.stateLock.withLock { [assembly, voice] in (assembly.fastPath, assembly.voiceState.called) = (grammar, voice) }
            gate = SlowGate(way)
            let desktop = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "Explorer", pid: 10)
            let screen = FakeAccessibilityReader(snapshots: [Programs.screen(of: desktop)], frontmost: desktop)
            programs = Programs(screen: screen)
            let router = InvokedRouter(engine: TurnRouterEngine(fastPath: grammar), agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in })
            let hears: any TurnRouter = if let takenForTalk { HearsTalk(base: router, talk: takenForTalk, said: said) } else { router }
            session = SessionCoordinator(dependencies: .init(
                router: hears,
                gate: gate,
                executor: ActionExecutor(input: FakeInputDriver(), applications: programs, accessibility: screen, eventBus: assembly.eventBus, applicationResolver: catalog),
                observer: ScreenObserver(accessibilityReader: screen, screenSource: FakeScreenSource()),
                voice: voice, overlay: assembly.overlayWhileSpeaking(), journal: ActionJournal(), eventBus: assembly.eventBus,
                diagnostics: { WindowsTrace.log($0) }, mediaPlayback: playback, recentRequest: assembly.recentRequest,
                hostTime: { [clock] in began + UInt64(clock.now / .nanoseconds(1)) }
            ), configuration: .init(confirmationTimeout: .seconds(3600), silentMode: true), applicationResolver: catalog, timeSource: .init(
                now: { [later] in .now + later.withLock { $0 } },
                sleep: { [later] deadline in try await Task.sleep(until: deadline - later.withLock { $0 }, clock: .continuous) },
                leaps: true
            ))
            await assembly.follow(session)
            assembly.hear(session)
            await session.start(monitorVoice: false)
        }

        func press(held: Bool = false, conversation: Bool = false) async {
            await assembly.requests.begins(opensMicrophone: true)
            voice.press(held: held, conversation: conversation)
            await session.beginListening()
        }

        /// The question is there, it listens for sound, and `time` goes by for the session: as much as the recording is about to, at least.
        func isAsked(for time: Duration) async {
            await pollWhile { await !session.hasPendingConfirmation || !playback.wasLookedAt }
            later.withLock { $0 = time }
        }

        /// What never opens fails the test there: its next waits would each take their whole time too, and the suite ran out of its own
        /// without a word about any of them.
        func opens(_ count: Int, _ place: SourceLocation = #_sourceLocation) async throws {
            await pollWhile { opened.count < count }
            try #require(opened.count >= count, "opened: \(opened)", sourceLocation: place)
        }
        func reachesTheGate(_ place: SourceLocation = #_sourceLocation) async throws {
            await pollWhile { await gate.seen < 1 }
            let seen = await gate.seen
            try #require(seen >= 1, "nothing was asked for", sourceLocation: place)
        }
        func isListening() async { await pollWhile { await session.state != .listening } }
        func theVoiceCloses() async { await pollWhile { voice.isOpen } }
        /// All that was said ran, or was dropped.
        func settles(_ place: SourceLocation = #_sourceLocation) async throws { try await ends(voice.live?.live.queueTask, place) }

        /// Waiting for a task goes on after the time limit of the test: one that never ends held the whole suite.
        func ends(_ task: Task<Void, Never>?, _ place: SourceLocation = #_sourceLocation) async throws {
            guard let task else { return }
            let isOver = Locked(false)
            Task { await task.value; isOver.value = true }
            await pollWhile { !isOver.value }
            try #require(isOver.value, "it never ended", sourceLocation: place)
        }

        func end(_ place: SourceLocation = #_sourceLocation) async throws {
            defer {
                assembly.stopFollowing()
                clock.letGo()
                try? FileManager.default.removeItem(at: folder)
            }
            try await ends(Task { [session] in await session.stop() }, place)
        }
    }

    /// "Which one: …?", asked of two posts.
    private static func whichOne() throws -> ItemQuestion {
        let items = ["Débora Lima", "Caio Prado"].map { name in
            ItemButtonFinder.Item(button: ScreenElement(id: ElementID(rawValue: name), role: .button, rawRole: "Button", label: "Curtir"),
                                  name: name, isPerson: true, opening: [], words: [])
        }
        return try #require(ItemQuestion(ItemRequest(action: .like), said: "Curte o post", by: .person, items: items,
                                         on: AccessibilitySnapshot(app: AppRef(name: "Navegador", pid: 11), elements: [], capturedAt: Date())))
    }

    /// Said whole, the first one is the session's alone, and this knew nothing of it: the next one took its place.
    @Test("a request of the conversation waits for the one before, said right behind it or while it acts", arguments: [false, true])
    func theNextRequestWaits(whileItActs: Bool) async throws {
        let bench = try await Bench([], finals: ["Abre o bloco de notas.", "Abre a pintura."], gate: .holds)
        await bench.press(conversation: true)
        if whileItActs {
            bench.clock.goOn(until: .seconds(4.5))
            await pollWhile { await bench.gate.seen < 1 }
        }
        bench.clock.goOn(until: .seconds(7))
        await pollWhile { await bench.voice.live?.live.hasRequestRunning != true }
        bench.gate.letGo()
        try await bench.opens(2)
        #expect(bench.opened == [Self.notepad, Self.painting])
        try await bench.end()
    }

    /// Only what asks for something waits.
    @Test func aStopDoesNotWaitForWhatItStops() async throws {
        let bench = try await Bench([], finals: ["Abre o bloco de notas.", "Cancela isso."], gate: .holds)
        await bench.press(conversation: true)
        bench.clock.goOn(until: .seconds(4.5))
        await pollWhile { await bench.gate.seen < 1 }
        bench.clock.goOn(until: .seconds(7))
        await pollWhile { await !bench.session.wasStopped }
        #expect(await bench.session.wasStopped)
        bench.gate.letGo()
        #expect(bench.opened == [])
        try await bench.end()
    }

    private static let twoOrders = "Abre o bloco de notas e abre a pintura."

    @Test func twoOrdersTheFirstBeforeTheEnd() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: [Self.twoOrders])
        await bench.press()
        try await bench.opens(1)
        #expect(bench.opened == [Self.notepad])
        #expect(bench.recording.position <= .seconds(2), "the person is still talking")
        // The session listens on, and the pill never stopped listening.
        await bench.isListening()
        #expect(await bench.assembly.requests.isRunning, "nobody else opens the microphone: the request is not over")
        #expect(bench.pill.shown.allSatisfy { $0.state == .listening }, "\(bench.pill.shown)")
        #expect(bench.pill.shown.contains { $0.detail != nil }, "what was done is told there")

        bench.clock.goOn(until: .seconds(4.5))
        try await bench.opens(2)
        try await bench.settles()
        #expect(bench.opened == [Self.notepad, Self.painting])
        #expect(bench.recording.openedSpans.count == 1, "the microphone never closed")
        await pollWhile { await bench.assembly.requests.isRunning }
        #expect(await !bench.assembly.requests.isRunning, "and now it is")
        try await bench.end()
    }

    @Test func aFinalWithNothingNewEndsTheRequest() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: ["Abre o bloco de notas."])
        await bench.press()
        try await bench.opens(1)
        await bench.isListening()
        bench.clock.goOn(until: .seconds(4.5))
        // The conversation goes on from there, as after any request.
        await pollWhile { bench.pill.shown.last?.state != .idle }
        #expect(bench.pill.shown.last?.state == .idle)
        #expect(bench.opened == [Self.notepad])
        #expect(!bench.voice.isMidRequest)
        try await bench.end()
    }

    @Test func anEndNobodyCouldReadEndsTheRequestToo() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: [])
        await bench.press()
        try await bench.opens(1)
        await bench.isListening()
        bench.clock.goOn(until: .seconds(4.5))
        await pollWhile { bench.pill.shown.last?.state != .idle }
        #expect(bench.pill.shown.last?.state == .idle)
        #expect(!bench.voice.isMidRequest)
        try await bench.end()
    }

    @Test func aChangeOfMindStopsWhatWasNotDone() async throws {
        let bench = try await Bench([(1, "abre o bloco de notas, abre a pintura, rola"), (1.8, "abre o bloco de notas, abre a pintura, para, rola")],
                                    finals: ["Abre o bloco de notas, abre a pintura, para."], gate: .holds)
        bench.clock.goOn(until: .seconds(1.5))
        await bench.press()
        try await bench.reachesTheGate()
        #expect(await bench.voice.live?.live.queue.count == 1, "the second one waits its turn")
        let asked = ContinuousClock.now
        bench.assembly.recentRequest.ask(try Self.whichOne(), at: asked)
        #expect(bench.assembly.recentRequest.question(now: asked) != nil)
        bench.clock.goOn(until: .seconds(4.5))
        await bench.theVoiceCloses()
        try await bench.settles()
        #expect(!bench.voice.isOpen, "who stops it is done with it")
        await pollWhile { bench.assembly.recentRequest.question(now: asked) != nil }
        #expect(bench.assembly.recentRequest.question(now: asked) == nil, "nor is anything still being asked")
        #expect(await bench.gate.seen == 1)
        #expect(bench.opened == [])
        try await bench.end()
    }

    /// The next order may come up while the session is still closing down.
    @Test(arguments: ["abre o bloco de notas, rola", "abre o bloco de notas, abre a pintura, rola"])
    func theHandStopsWhatWaitsToo(_ words: String) async throws {
        let bench = try await Bench([(1.5, words)], finals: [Self.twoOrders], gate: .holds, isSlowToStop: true)
        await bench.press()
        try await bench.reachesTheGate()
        let stop = Task { [session = bench.session] in await session.interrupt(source: .ui) }
        await pollWhile { await bench.voice.live?.live.queueTask != nil }
        try await bench.ends(bench.voice.live?.resuming)
        #expect(await bench.gate.seen == 1)
        bench.pill.letGo()
        try await bench.ends(stop)
        #expect(bench.opened == [])
        #expect(!bench.voice.isOpen)
        let after = bench.pill.shown.drop { $0.state != .interrupted }
        #expect(!after.isEmpty && !after.contains { $0.state == .listening }, "nobody listens any more: \(bench.pill.shown)")
        try await bench.end()
    }

    @Test func aFinalThatIsAnotherSentenceSaysSoAndRunsNothingElse() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: ["Abre o livro de receitas e abre a pintura."])
        await bench.press()
        try await bench.opens(1)
        bench.clock.goOn(until: .seconds(4.5))
        await pollWhile { bench.pill.shown.last?.state != .error }
        #expect(bench.pill.shown.last?.state == .error)
        #expect(bench.opened == [Self.notepad])
        #expect(!bench.voice.isOpen && !bench.voice.isConversing)
        try await bench.end()
    }

    @Test("a yes said in the sentence that made the question approves nothing; one said to it does")
    func onlyAnAnswerApproves() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: ["Abre o bloco de notas. Confirmar.", "Confirmar."], gate: .asks)
        await bench.press()
        await pollWhile { bench.pill.asked < 1 }
        try #require(bench.pill.asked == 1)
        await pollWhile { bench.pill.shown.last?.state != .awaitingConfirmation }
        #expect(bench.pill.shown.last?.state == .awaitingConfirmation, "the question is seen")
        bench.clock.goOn(until: .seconds(4.5))
        await pollWhile { await bench.voice.live?.live.utteranceEnded != true }
        #expect(await bench.session.hasPendingConfirmation)
        #expect(bench.opened == [])
        await bench.isAsked(for: .seconds(3))
        bench.clock.goOn(until: .seconds(7))
        try await bench.opens(1)
        #expect(bench.opened == [Self.notepad])
        try await bench.end()
    }

    /// What was written of the sentence just before its end reaches the session after the sentence was told to be over, and the
    /// question comes later still.
    private func askedAfterTheSentence() async throws -> (bench: Bench, voices: OSAllocatedUnfairLock<Int>) {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: ["Abre o bloco de notas.", "Confirmar."],
                                    tail: "abre o bloco de notas", gate: .asksLate)
        let finals = OSAllocatedUnfairLock(initialState: 0), voices = OSAllocatedUnfairLock(initialState: 0)
        // Told once the session has each event.
        bench.assembly.hearsForTheBar { event in
            if case let .transcript(words) = event, words.isFinal { finals.withLock { $0 += 1 } }
            if case .userSpeechStarted = event { voices.withLock { $0 += 1 } }
        }
        await bench.press()
        await pollWhile { await bench.gate.seen < 1 }
        bench.clock.goOn(until: .seconds(4.5))
        await pollWhile { finals.withLock { $0 } < 1 }
        #expect(await !bench.session.hasPendingConfirmation)
        return (bench, voices)
    }

    @Test("a yes to a question of a sentence that ran while it was said counts, however soon it comes", arguments: [2.5, 10])
    func aYesSoonAfterTheSentence(seconds: Double) async throws {
        let (bench, _) = try await askedAfterTheSentence()
        bench.gate.letGo()
        await bench.isAsked(for: .seconds(seconds))
        bench.clock.goOn(until: .seconds(7))
        try await bench.opens(1)
        #expect(bench.opened == [Self.notepad])
        try await bench.end()
    }

    @Test func aYesThatBeganBeforeTheQuestionDoesNot() async throws {
        let (bench, voices) = try await askedAfterTheSentence()
        // The second sentence is being said when the question comes.
        let before = voices.withLock { $0 }
        bench.clock.goOn(until: .seconds(5.6))
        await pollWhile { voices.withLock { $0 } == before }
        bench.gate.letGo()
        await pollWhile { await !bench.session.hasPendingConfirmation }
        bench.clock.goOn(until: .seconds(7))
        await pollWhile { bench.pill.hints.isEmpty }
        #expect(bench.pill.hints.count == 1)
        #expect(await bench.session.hasPendingConfirmation)
        #expect(bench.opened == [])
        try await bench.end()
    }

    @Test func withTheShortcutHeldOnlyTheReleaseEndsIt() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: [Self.twoOrders])
        await bench.press(held: true)
        try await bench.opens(1)
        await bench.isListening()
        bench.clock.goOn(until: .seconds(4.5))
        await pollWhile { bench.recording.position < .seconds(4.4) }
        #expect(bench.opened == [Self.notepad], "a pause ends nothing")
        await bench.voice.finishUtterance()
        try await bench.opens(2)
        #expect(bench.opened == [Self.notepad, Self.painting])
        try await bench.end()
    }

    /// Escape, or any other key: the release that follows does nothing, so nothing else would close the microphone.
    @Test func whoLeavesInTheMiddleOfAPartIsHeardNoMore() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e"), (5.5, "abre o bloco de notas e abre a pintura e")],
                                    finals: [Self.twoOrders], gate: .holds)
        await bench.press(held: true)
        try await bench.reachesTheGate()
        #expect(await bench.session.state != .listening)
        await bench.assembly.closeTheRequest()
        bench.gate.letGo()
        await bench.theVoiceCloses()
        #expect(!bench.voice.isOpen)
        bench.clock.goOn(until: .seconds(6.5))
        try await bench.settles()
        try await bench.ends(bench.voice.live?.resuming)
        #expect(!bench.voice.isOpen, "nor does it open again")
        #expect(await bench.gate.seen == 1, "what is said after it is for nobody")
        #expect(bench.opened == [])
        await pollWhile { await bench.assembly.requests.isRunning }
        #expect(await !bench.assembly.requests.isRunning)
        try await bench.end()
    }

    @Test func whoLeavesBetweenTwoPartsInterruptsNothing() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: [Self.twoOrders])
        await bench.press(held: true)
        try await bench.opens(1)
        await bench.isListening()
        await bench.assembly.closeTheRequest()
        #expect(!bench.voice.isOpen && !bench.voice.isMidRequest)
        #expect(!bench.pill.shown.contains { $0.state == .interrupted }, "\(bench.pill.shown)")
        bench.clock.goOn(until: .seconds(4.5))
        try await bench.settles()
        #expect(bench.opened == [Self.notepad])
        try await bench.end()
    }

    /// What was asked goes on, and the microphone does not come back after it.
    @Test func whoTypesInsteadLetsThePartEnd() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: [Self.twoOrders], gate: .holds)
        await bench.press(held: true)
        try await bench.reachesTheGate()
        await bench.assembly.endListening()
        bench.gate.letGo()
        try await bench.opens(1)
        await bench.theVoiceCloses()
        #expect(!bench.voice.isOpen)
        #expect(bench.opened == [Self.notepad])
        try await bench.end()
    }

    @Test func afterTheReleaseOnlyTheFinalCounts() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: ["Abre o bloco de notas."], tail: "abre o bloco de notas e abre a pintura e")
        await bench.press(held: true)
        try await bench.opens(1)
        await bench.isListening()
        await bench.voice.finishUtterance()
        await pollWhile { ![.idle, .error].contains(bench.pill.shown.last?.state) }
        #expect(bench.pill.shown.last?.state == .idle)
        #expect(bench.opened == [Self.notepad])
        try await bench.end()
    }

    @Test func overSoundTheWholeSentenceIsWaitedFor() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: ["Abre o bloco de notas."], soundPlaying: true)
        await bench.press()
        await pollWhile { bench.recording.position < .seconds(1.9) }
        try await bench.settles()
        #expect(bench.opened == [])
        bench.clock.goOn(until: .seconds(4.5))
        try await bench.opens(1)
        #expect(bench.opened == [Self.notepad])
        try await bench.end()
    }

    /// The first part was taken for talk, and the next one makes no sense without it: both wait for the whole sentence, which the person
    /// is still saying.
    @Test func partsTakenBackAreDoneWithTheWholeSentence() async throws {
        let bench = try await Bench([(1.5, "take me to X, cria uma nota, rola")], finals: ["Take me to X, cria uma nota."], takenForTalk: "take me to X")
        await bench.press(held: true)
        await pollWhile { bench.said.withLock { $0.isEmpty } }
        try await bench.settles()
        try await bench.ends(bench.voice.live?.resuming)
        #expect(await bench.session.state == .listening, "the shortcut is still held")
        #expect(bench.voice.isOpen)
        #expect(await bench.assembly.requests.isRunning, "the request is not over")
        await bench.voice.finishUtterance()
        try await bench.opens(1)
        #expect(bench.said.withLock { $0 } == ["take me to X", "Take me to X, cria uma nota."])
        #expect(bench.recording.openedSpans.count == 1, "the microphone never closed")
        #expect(!bench.voice.isMidRequest)
        await pollWhile { await bench.assembly.requests.isRunning }
        #expect(await !bench.assembly.requests.isRunning)
        try await bench.end()
    }

    /// As on the Mac: the hand on the shortcut tells the person from what plays.
    @Test func overSoundTheShortcutHeldStillRunsTheFirstPart() async throws {
        let bench = try await Bench([(1.5, "abre o bloco de notas e")], finals: [Self.twoOrders], soundPlaying: true)
        await bench.press(held: true)
        try await bench.opens(1)
        #expect(bench.opened == [Self.notepad])
        #expect(bench.recording.position <= .seconds(2), "the person is still talking")
        await bench.isListening()
        await bench.voice.finishUtterance()
        try await bench.opens(2)
        #expect(bench.opened == [Self.notepad, Self.painting])
        #expect(await Set(bench.gate.speakers) == [.person], "nothing is asked about as if a loudspeaker had said it")
        try await bench.end()
    }
}
