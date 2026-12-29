import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// Writes what a test says was understood, in the listening that is open.
private final class Writer: OnDeviceSpeechRecognizing, @unchecked Sendable {
    let id = ProviderID(rawValue: "teste"), kind = ProviderKind.speechToText, displayName = "Teste"
    let capabilities: Set<Capability> = [.speechToText]
    private let lock = NSLock()
    private var words: AsyncThrowingStream<Transcript, Error>.Continuation?
    private var whole: String?, count = 0, began = Date(), until: UInt64 = 0
    /// How many it began to write.
    var sentences: Int { lock.withLock { count } }
    /// The moment of the last sound it was given.
    var heardUntil: UInt64 { lock.withLock { until } }

    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        let (transcripts, words) = AsyncThrowingStream<Transcript, Error>.makeStream()
        lock.withLock { (self.words, count, began) = (words, count + 1, Date()) }
        return Session(transcripts: transcripts, hears: { [self] moment in lock.withLock { until = max(until, moment) } }, ends: { [self] in
            if let whole = lock.withLock({ whole }) { write(whole, isFinal: true) }
        }, closes: { words.finish() })
    }

    /// `pause`: the person stopped a moment after them.
    func hears(_ text: String, pause: Bool = true) { write(text, isFinal: false, pause: pause) }
    /// The whole sentence, once it ends.
    func ends(with text: String) { lock.withLock { whole = text } }

    private func write(_ text: String, isFinal: Bool, pause: Bool = false) {
        let (words, began) = lock.withLock { (words, began) }
        _ = words?.yield(Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: began, updatedAt: Date(),
                                    providerID: id.rawValue, endsSegment: pause))
    }

    private struct Session: SpeechToTextSession {
        let transcripts: AsyncThrowingStream<Transcript, Error>
        let hears: @Sendable (UInt64) -> Void
        let ends: @Sendable () -> Void, closes: @Sendable () -> Void
        func append(_ chunk: AudioChunk) async throws { hears(chunk.hostTimeNanos) }
        /// Only the sentence is over: the next one is heard in the same session.
        func finishInput() async throws { ends() }
        func cancel() async { closes() }
    }
}

/// Asks before anything is done.
private struct AsksFirst: StepGate {
    /// How long the question waits.
    let limit: TimeInterval
    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        .confirm(request: ConfirmationRequest(id: UUID(), summary: "Abrir o programa?", risk: .medium, step: step, expiresAt: Date().addingTimeInterval(limit)),
                 evaluation: SafetyEvaluation(verdict: .confirm, risk: .medium, reasons: [], summary: "Abrir o programa?", requiresPhysicalConfirmation: false,
                                              voiceConfirmationAllowed: true, sessionRememberAllowed: false))
    }
}

/// Takes one part for talk with somebody else, and hears an order in everything else.
private struct HearsTalk: TurnRouter {
    let base: any TurnRouter, talk: String, said: OSAllocatedUnfairLock<[String]>
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        said.withLock { $0.append(transcript.text) }
        if transcript.text == talk { return .ignore }
        var request = transcript
        request.text = "abre o relógio"
        return try await base.route(transcript: request, context: context)
    }
}

/// What was drawn, and questions nobody clicks on.
private final class UnansweredOverlay: Overlay {
    let base = FakeOverlay()
    /// Drawing takes this long.
    let gate = Gate()
    func show(state: AgentState, detail: String?) async {
        await gate.isPassed()
        await base.show(state: state, detail: detail)
    }
    func highlight(_ rect: Rect, style: HighlightStyle) async {}
    func showPointerIntent(at point: Point) async {}
    /// The question is on the screen: what is typed from now on may be said to it.
    let isAsking = OSAllocatedUnfairLock(initialState: false)
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        isAsking.withLock { $0 = true }
        try? await Task.sleep(for: .seconds(60))
        return false
    }
    func hide() async { await base.hide() }
    /// How many times it said that nobody can tell whether something plays, and to say it again.
    var couldNotTell: Int { hints.withLock { $0.count { $0.hasPrefix("Não sei se há som tocando") || $0.hasPrefix("I can't tell if sound is playing") } } }
    private let hints = OSAllocatedUnfairLock<[String]>(initialState: [])
    func showConfirmationHint(_ text: String) async { hints.withLock { $0.append(text) } }
}

/// The app's own session, with the shortcut held, over a microphone, a recognizer and hands that are not there.
@Suite("A sentence that starts before its end", .timeLimit(.minutes(1))) struct LinuxLiveSpeechTests {
    private final class App {
        let bench: Bench, assembly: WindowsSessionAssembly
        let microphone = SpokenMicrophone(), writer = Writer(), hands: CountingHands, programs: FakeApplicationController, host = LinuxUIHost(), pill = UnansweredOverlay()
        var overlay: FakeOverlay { pill.base }
        private var now = WindowsAudioInput.hostTimeNanos() - 20_000_000_000
        /// Counts sound readings taken while a question waits on the screen.
        private let soundLooks = OSAllocatedUnfairLock(initialState: (told: 0, unseen: 0))
        /// What reached the router, with something `takenForTalk`.
        let said = OSAllocatedUnfairLock<[String]>(initialState: [])

        /// `asks`: before it does anything, and for how long. `plays`: something plays on the computer, nil when nobody can tell.
        /// `cannotTell`: nor can they over a question, until the person is told so.
        /// `running`: the programs that were open before. `takenForTalk`: a part that is.
        /// `confirmationTimeout`, `leaps`: control the coordinator's question clock so a busy test runner does not expire the question or miss a gap.
        init(asks: TimeInterval? = nil, plays: Bool? = false, cannotTell: Bool = false, running: [String] = [], takenForTalk: String? = nil,
             confirmationTimeout: Duration? = nil, leaps: Bool = false) async throws {
            programs = FakeApplicationController(runningApplications: running.map { AppRef(bundleID: nil, name: $0, pid: 100) })
            hands = CountingHands(on: programs)
            bench = try Bench()
            let soundLooks = soundLooks
            assembly = WindowsSessionAssembly(uiHost: host, overlay: pill, secrets: bench.secrets, transport: MockHTTPTransport(),
                                              configurationStore: bench.store, microphone: WindowsAudioInput(device: microphone.device), soundPlaying: { [pill] in
                                                  let waiting = pill.base.recordedStates().last?.state == .awaitingConfirmation
                                                  let reading = cannotTell && pill.couldNotTell == 0 && waiting ? nil : plays
                                                  if waiting {
                                                      soundLooks.withLock {
                                                          if reading == nil { $0.unseen += 1 } else { $0.told += 1 }
                                                      }
                                                  }
                                                  return reading
                                              },
                                              inACall: { false })
            // With the computer busy the microphone takes longer to open than the app waits for one that never answers, and it gives up.
            assembly.voiceSession.opensWithin(.seconds(60))
            assembly.voiceModels = bench.voice
            assembly.test = .init(observer: EditorInFront(), executor: hands, applications: programs, gate: asks.map { AsksFirst(limit: $0) }, recognizer: writer)
            if confirmationTimeout != nil || leaps {
                assembly.test.coordinator = { dependencies, configuration, resolver in
                    var configuration = configuration
                    if let confirmationTimeout { configuration.confirmationTimeout = confirmationTimeout }
                    let timeSource: TextModelWaitClock = leaps ? .init(
                        now: { .now },
                        sleep: { try await Task.sleep(until: $0, clock: .continuous) },
                        leaps: true
                    ) : .continuous
                    return SessionCoordinator(dependencies: dependencies, configuration: configuration, applicationResolver: resolver, timeSource: timeSource)
                }
            }
            if let takenForTalk { assembly.test.router = { [said] in HearsTalk(base: $0, talk: takenForTalk, said: said) } }
            await assembly.setSilentMode(true)
            await assembly.start()
            await assembly.hasOnly([InstalledApp(displayName: "Calculadora", bundleID: "org.example.Calculator", path: "/usr/bin/true"),
                                    InstalledApp(displayName: "Relógio", bundleID: "org.example.Clock", path: "/usr/bin/true")])
        }

        /// The person goes on talking until something happens. Half a second of it at most once they are heard: a test hears faster than the
        /// clock, and words that stand still for long enough end the sentence, however slow the computer is. The waits here have no clock of
        /// their own: what ends a sentence is counted in sound, and a busy computer feeds little of it in a long time.
        func talks(until what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ isDone: () async -> Bool) async throws {
            var heard = 0
            try await comes(what, sourceLocation: sourceLocation) {
                if await isDone() { return true }
                guard heard < 50 else { return false }
                if assembly.voiceOfTheSession?.isHearing == true { heard += 1 }
                microphone.hear([12_000], from: now)
                now += 10_000_000
                return false
            }
        }
        /// A test hears faster than the clock, from a moment that was already, and may be ahead of it by now. What is said from here on is said
        /// now. A microphone hears nothing that is still to come, and the gate does not take an answer that began later than it ends.
        func isNow() async throws {
            while case let clock = WindowsAudioInput.hostTimeNanos(), clock < now { try await Task.sleep(for: .nanoseconds(Int64(now - clock))) }
            now = WindowsAudioInput.hostTimeNanos()
        }
        /// At the pace of a person: a loud sound that goes on for long enough is the noise of the room. A tenth of a second at a time: a busy
        /// computer is late at each wake-up.
        func talks(for milliseconds: Int) async throws { try await hears(12_000, for: milliseconds) }
        func pauses(for milliseconds: Int) async throws { try await hears(0, for: milliseconds) }
        private func hears(_ level: Int16, for milliseconds: Int) async throws {
            for left in stride(from: milliseconds / 10, to: 0, by: -10) {
                let pieces = min(left, 10)
                microphone.hear([Int16](repeating: level, count: pieces), from: now)
                now += UInt64(pieces) * 10_000_000
                try await Task.sleep(for: .milliseconds(10 * pieces))
            }
        }
        /// All that was said, but for the last moment. What was said while the microphone was on its way comes in one go, and words never
        /// come before the sound they are read from: written earlier, they would seem to stand still all through it.
        private var isHeard: Bool { assembly.voiceOfTheSession?.isHearing == true && writer.heardUntil + 100_000_000 >= now }
        /// Held for longer than a tap.
        func press() async throws {
            let pressed = now
            assembly.heard(.shortcut(.pressed, at: pressed))
            try await talks(until: "it hears the person") {
                await assembly.currentSession()?.state == .listening && isHeard && now > pressed + 400_000_000
            }
        }
        /// Pressed once, and not held: a pause ends the sentence, and the microphone goes on for what comes next.
        func call() async throws {
            assembly.heard(.hotkeyPressed)
            // What was heard before it is not of this request, and hearing up to it would take as long as the computer is slow.
            try await isNow()
            try await talks(until: "it hears the person") { isHeard }
        }
        /// "Ativar escuta": the microphone goes on for what comes next, until told otherwise.
        func converse() async throws {
            await assembly.listenOn()
            try await isNow()
            try await talks(until: "it hears the person") { assembly.voiceOfTheSession?.isHearing == true }
        }
        /// The person stops talking, and the room is quiet until something happens.
        func pauses(until what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ isDone: () async -> Bool) async throws {
            do {
                try await comes(what, sourceLocation: sourceLocation) {
                    if await isDone() { return true }
                    microphone.hear([0], from: now)
                    now += 10_000_000
                    return false
                }
            } catch {
                await tellWhereItStopped()
                throw error
            }
        }
        /// Waits until the question's sound watch has taken a reading while the question is shown.
        func waitsForSoundLook(unseen: Bool) async throws {
            try await pauses(until: "sound is read") { soundLooks.withLock { unseen ? $0.unseen : $0.told } >= 1 }
        }
        /// The person says what the writer has, and says it again each time they are told that nobody can tell whether something plays:
        /// wait for a fresh reading past the word-start slack so the retry is judged against it. Nothing else they are told is answered.
        func answers() async throws {
            for _ in 0..<5 {
                let told = pill.couldNotTell
                try await isNow()
                try await talks(until: "the person answers") { assembly.voiceOfTheSession?.isHearing == true }
                try await pauses(until: "it is answered") {
                    if await assembly.currentSession()?.pendingQuestion == nil { return true }
                    return pill.couldNotTell > told && assembly.voiceOfTheSession?.isHearing != true
                }
                if await assembly.currentSession()?.pendingQuestion == nil { return }
                let before = soundLooks.withLock { $0.told }
                try await pauses(until: "sound is read again") { soundLooks.withLock { $0.told } >= before + 2 }
                // Wait past the slack on the next word's start so the unseen reading lies before it.
                try await pauses(for: 400)
            }
            Issue.record("it could not tell five times")
        }
        private func tellWhereItStopped() async {
            let session = assembly.currentSession(), voice = assembly.voiceOfTheSession, live = voice?.live
            Issue.record("""
                \(String(describing: await session?.state)) for \(String(describing: voice?.listensFor)), open: \(voice?.isOpen == true), \
                microphone: \(microphone.isOpen) \(microphone.opens), hearing: \(voice?.isHearing == true), mid: \(voice?.isMidRequest == true), \
                queue: \(await live?.live.queueTask != nil), sentences: \(writer.sentences), question: \(await session?.pendingQuestion != nil), \
                opened: \(await opened), shown: \(overlay.recordedStates().suffix(8).map { "\($0.state) \($0.detail ?? "-")" })
                """)
        }
        func release() { assembly.heard(.shortcut(.released, at: now)) }
        func opens(_ count: Int) async throws { try await talks(until: "\(count) opened") { await opened.count >= count } }
        func shows(_ words: String) async throws { try await talks(until: "\(words) is shown") { shown.contains { $0.hasPrefix(words) } } }
        /// Nothing of the request is left to run or to begin: between a part and the turn of the final there is a moment that looks the
        /// same. The microphone of the conversation may be open again, for what comes next, and hears the quiet of the room.
        func rests() async throws {
            let session = assembly.currentSession(), voice = assembly.voiceOfTheSession, live = voice?.live
            func isOver() async -> Bool {
                microphone.hear([0], from: now)
                now += 10_000_000
                guard voice?.isMidRequest != true, voice?.isHearing != true, await live?.live.queueTask == nil else { return false }
                if await assembly.isResting() { return true }
                return await session?.state == .listening && voice?.listensFor == .conversation
            }
            do { try await comes("nothing goes on", isOver) } catch {
                await tellWhereItStopped()
                throw error
            }
        }
        var opened: [String] {
            get async { await hands.actions.compactMap { if case let .openApplication(name) = $0 { name } else { nil } } }
        }
        var closed: [String] { programs.recordedQuitApplications().map(\.name) }
        var shown: [String] { overlay.recordedStates().compactMap(\.detail) }
        func end() async {
            await assembly.stop()
            host.stop()
            bench.end()
        }
    }

    @Test func theFirstPartRunsWhileThePersonTalks() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        #expect(await app.opened == ["Calculadora"])
        #expect(app.microphone.isOpen && app.microphone.opens == 1, "the person is still talking")
        app.writer.ends(with: "Abre a calculadora e abre o relógio.")
        app.release()
        try await app.opens(2)
        try await app.rests()
        #expect(await app.opened == ["Calculadora", "Relógio"], "the end brings only the rest")
        await app.end()
    }

    /// The part before it runs until the final came, and ends before what is left of it is there to run.
    @Test func aPartThatEndsAsTheFinalComesEndsNothing() async throws {
        let app = try await App()
        app.hands.gate.shut()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        let voice = try #require(app.assembly.voiceOfTheSession), live = try #require(voice.live)
        let goesOn = OSAllocatedUnfairLock(initialState: false)
        await MainActor.run { [gate = app.hands.gate] in
            live.endsUtterance = { @MainActor [ends = live.endsUtterance] in
                // It is told once more when all of the final was taken.
                live.endsUtterance = ends
                await ends()
                gate.open()
                await pollWhile { live.live.queueTask != nil }
                goesOn.withLock { $0 = live.live.queueTask == nil && voice.isMidRequest }
            }
        }
        app.writer.ends(with: "Abre a calculadora e abre o relógio.")
        app.release()
        try await app.opens(2)
        try await app.rests()
        #expect(goesOn.withLock { $0 }, "the request is not over: the rest is still to come")
        #expect(await app.opened == ["Calculadora", "Relógio"])
        await app.end()
    }

    @Test("with a correction before anything ran, the first thing is not done",
          arguments: ["Abre a calculadora, não, abre o relógio.", "Abre a calculadora, não, o relógio."])
    func whatIsTakenBackIsNotDone(said: String) async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora não", pause: false)
        app.writer.ends(with: said)
        try await app.shows("abre a calculadora não")
        app.release()
        try await eventually("the whole sentence was judged") { app.overlay.recordedStates().last.map { $0.state != .listening } == true }
        try await app.rests()
        #expect(await app.opened == ["Relógio"])
        #expect(app.closed.isEmpty)
        await app.end()
    }

    @Test("what opened too soon closes, unless it was open before", arguments: [
        ("Abre a calculadora, não, o relógio.", false), ("Abre a calculadora, não, o relógio.", true), ("Abre a calculadora, não, deixa pra lá.", false)])
    func whatOpenedTooSoonCloses(said: String, wasOpen: Bool) async throws {
        let app = try await App(running: wasOpen ? ["Calculadora"] : [])
        try await app.press()
        app.writer.hears("abre a calculadora")
        try await app.opens(1)
        app.writer.ends(with: said)
        app.release()
        try await app.rests()
        #expect(await app.opened == (said.contains("relógio") ? ["Calculadora", "Relógio"] : ["Calculadora"]))
        #expect(app.closed == (wasOpen ? [] : ["Calculadora"]))
        await app.end()
    }

    @Test func whatRanIsNotRunAgain() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        app.writer.ends(with: "Abre a calculadora.")
        app.release()
        try await app.rests()
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    @Test("an end that says something else runs nothing more, and says so") func anotherEndIsTold() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        app.writer.ends(with: "Abre o livro de receitas e abre o relógio.")
        app.release()
        try await eventually("it says so") { app.overlay.recordedStates().last?.state == .error }
        try await app.rests()
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    /// With no AI model to tell which of the two stands, what already ran is all that runs.
    @Test func aCorrectionOfTheRestRunsNothingMore() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        app.writer.ends(with: "Abre a calculadora e abre o relógio, não, abre o navegador.")
        app.release()
        try await eventually("the whole sentence was judged") { app.overlay.recordedStates().last.map { $0.state != .listening } == true }
        try await app.rests()
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    /// A film may have said it, and with no hand on the shortcut only the whole sentence tells.
    @Test("with something playing, or nobody to tell, a request nobody holds the shortcut for waits for its end", arguments: [true, nil])
    func overSoundItWaitsForTheEnd(plays: Bool?) async throws {
        let app = try await App(plays: plays)
        try await app.call()
        app.writer.hears("abre a calculadora e", pause: false)
        try await app.shows("abre a calculadora")
        try await app.talks(for: 1_500)
        #expect(await app.opened.isEmpty)
        app.writer.ends(with: "Abre a calculadora.")
        // More than the quiet that ends it, at once: fed a piece per look, a busy computer takes longer than the test may.
        try await app.pauses(for: 2_000)
        try await app.pauses(until: "the end brings it") { await !app.opened.isEmpty }
        try await app.rests()
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    @Test("a yes typed in the bar approves only the question it says it was typed to")
    func aTypedYes() async throws {
        let app = try await App(asks: 60)
        let assembly = app.assembly
        let request = Task { await assembly.submitText("abre a calculadora") }
        try await eventually("it asks") { app.pill.isAsking.withLock { $0 } }
        let question = try #require(await app.assembly.currentSession()?.pendingQuestion)
        // Entered before the question was there, or by an extension that does not say.
        await app.assembly.submitText("sim")
        #expect(await app.assembly.currentSession()?.isUnanswered(question) == true)
        #expect(await app.opened.isEmpty)
        app.assembly.heard(.invocationTextSubmitted("sim", answering: .init(id: question, drawnFor: 1_000)))
        await request.value
        try await app.rests()
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    @Test("a question is answered by what is said to it, and by nothing said before it",
          arguments: [("Confirmar.", 1, false), ("Para.", 0, false), ("Confirmar.", 1, true)])
    func onlyAnAnswerApproves(answer: String, opened: Int, isSaidAgain: Bool) async throws {
        // Keep the question open and its watch forgiving of scheduler pauses on a busy runner.
        let app = try await App(asks: 3_600, cannotTell: isSaidAgain, confirmationTimeout: .seconds(3_600), leaps: true)
        try await app.call()
        app.writer.hears("abre a calculadora e")
        try await app.talks(until: "it asks") { app.overlay.recordedStates().last?.state == .awaitingConfirmation }
        app.writer.hears("abre a calculadora e confirma", pause: false)
        app.writer.ends(with: "Abre a calculadora. Confirmar.")
        let sentences = app.writer.sentences
        try await app.pauses(until: "the sentence ends") { app.writer.sentences > sentences }
        try await app.pauses(until: "nobody talks") { app.assembly.voiceOfTheSession?.isHearing == false }
        #expect(await app.assembly.currentSession()?.pendingQuestion != nil)
        #expect(app.overlay.recordedStates().last?.state == .awaitingConfirmation, "the words are not written over the question")
        #expect(await app.opened.isEmpty)
        // Wait for a sound reading while the question is up, then a moment to read before answering.
        try await app.waitsForSoundLook(unseen: isSaidAgain)
        try await app.pauses(for: 500)
        app.writer.ends(with: answer)
        try await app.answers()
        #expect(!isSaidAgain || app.pill.couldNotTell > 0, "the first one was not taken")
        try await app.rests()
        #expect(await app.opened.count == opened)
        await app.end()
    }

    @Test func aYesThatComesTooLateIsNobodys() async throws {
        let app = try await App(asks: 3)
        try await app.call()
        app.writer.hears("abre a calculadora e")
        try await app.talks(until: "it asks") { app.overlay.recordedStates().last?.state == .awaitingConfirmation }
        app.writer.ends(with: "Abre a calculadora.")
        let sentences = app.writer.sentences
        try await app.pauses(until: "the sentence ends") { app.writer.sentences > sentences }
        app.writer.ends(with: "Confirmar.")
        try await app.isNow()
        // It begins with the question there, and ends without it.
        for _ in 0..<100 where await app.assembly.currentSession()?.pendingQuestion != nil { try await app.talks(for: 100) }
        #expect(await app.assembly.currentSession()?.pendingQuestion == nil, "nobody waits for it")
        try await app.pauses(until: "nobody talks") { app.assembly.voiceOfTheSession?.isHearing != true }
        try await app.rests()
        #expect(await app.opened.isEmpty)
        await app.end()
    }

    @Test("the lock of the screen ends the rest of a sentence that ran in part, also with the hands still busy with the first")
    func theLockEndsTheRest() async throws {
        let app = try await App()
        try await app.press()
        app.hands.gate.shut()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        app.writer.ends(with: "Abre a calculadora e abre o relógio.")
        app.writer.hears("abre a calculadora e abre o relógio e")
        try await app.shows("abre a calculadora e abre o relógio")
        let leaving = Task { [assembly = app.assembly] in await assembly.personLeft() }
        try await eventually("the microphone closes") { !app.microphone.isOpen }
        // Back at once, with the first part still being done.
        await app.assembly.personReturned()
        app.hands.gate.open()
        await leaving.value
        app.release()
        try await app.rests()
        // Time for what was on its way.
        try await Task.sleep(for: .milliseconds(400))
        #expect(await app.opened == ["Calculadora"])
        #expect(!app.microphone.isOpen)
        await app.end()
    }

    /// Between one part and the next the app waits for what is being drawn. The screen may lock meanwhile, and nobody would end what begins
    /// after it.
    @Test func aPartGivenUpAsItWaitsForThePillLeavesNothingToEnd() async throws {
        let app = try await App()
        try await app.call()
        app.writer.hears("abre", pause: false)
        try await app.shows("abre")
        let voice = try #require(app.assembly.voiceOfTheSession), live = try #require(voice.live)
        app.pill.gate.shut()
        await live.clauseIgnored()
        try await eventually("the pill draws") { app.pill.gate.isReached }
        let part = Task { await live.makeWay(early: true) }
        try await Task.sleep(for: .milliseconds(50))
        part.cancel()
        await live.giveUp()
        app.pill.gate.open()
        await part.value
        #expect(!voice.isMidRequest)
        await app.end()
    }

    /// The settings may change while a request begins, and the session is then made in the middle of it. Words bring the mark of their own
    /// moment; the microphone that opens by itself after a request has only the one of the session.
    @Test func aSessionMadeInsideARequestGoesOnAfterTheNextLock() async throws {
        let app = try await App()
        await LinuxVoiceSession.$asked.withValue(app.assembly.voiceSession.locks) { await app.assembly.reloadConfiguration() }
        await app.assembly.personLeft()
        await app.assembly.personReturned()
        try await app.converse()
        app.writer.ends(with: "Abre a calculadora.")
        try await app.pauses(until: "it is done") { await !app.opened.isEmpty }
        try await app.pauses(until: "it listens for the next one") {
            let state = await app.assembly.currentSession()?.state, voice = app.assembly.voiceOfTheSession
            return state == .listening && voice?.isOpen == true && voice?.listensFor == .conversation
        }
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    @Test func thePersonSeesTheWordsAndNoSecret() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("me explica em poucas palavras", pause: false)
        try await app.shows("me explica em poucas palavras")
        app.writer.hears("minha senha é Segredo99", pause: false)
        try await app.shows("minha senha")
        #expect(!app.shown.contains { $0.contains("Segredo99") }, "\(app.shown)")
        app.assembly.heard(.shortcut(.cancelled, at: WindowsAudioInput.hostTimeNanos()))
        try await app.rests()
        #expect(await app.hands.actions.isEmpty)
        await app.end()
    }

    // MARK: As on Windows (`WindowsLiveSpeechTests`)

    @Test func anEndNobodyCouldReadEndsTheRequestToo() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        app.release()
        try await app.rests()
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    @Test func aChangeOfMindStopsWhatWasNotDone() async throws {
        let app = try await App()
        try await app.press()
        app.hands.gate.shut()
        app.writer.hears("abre a calculadora, abre o relógio, rola")
        try await app.opens(1)
        app.writer.hears("abre a calculadora, abre o relógio, para, rola")
        try await app.shows("abre a calculadora, abre o relógio, para")
        app.hands.gate.open()
        app.writer.ends(with: "Abre a calculadora, abre o relógio, para.")
        app.release()
        try await app.rests()
        try await Task.sleep(for: .milliseconds(400))
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    /// With the hands still busy with the first part, and the second one waiting: what is left is not done, and nobody listens again.
    @Test("who stops it, or leaves, in the middle of a part is heard no more", arguments: [.stopRequested, .invocationCancelled] as [WindowsUIAction])
    func whoLeavesInTheMiddleOfAPartIsHeardNoMore(by hand: WindowsUIAction) async throws {
        let app = try await App()
        try await app.press()
        app.hands.gate.shut()
        app.writer.hears("abre a calculadora, abre o relógio, rola")
        try await app.opens(1)
        app.assembly.heard(hand)
        try await eventually("the microphone closes") { !app.microphone.isOpen }
        app.writer.hears("abre a calculadora, abre o relógio, abre a calculadora e")
        app.hands.gate.open()
        app.writer.ends(with: "Abre a calculadora e abre o relógio.")
        app.release()
        try await app.rests()
        try await Task.sleep(for: .milliseconds(400))
        #expect(await app.opened == ["Calculadora"])
        #expect(!app.microphone.isOpen, "nor does it open again")
        await app.end()
    }

    @Test func whoTypesInsteadLetsThePartEnd() async throws {
        let app = try await App()
        try await app.press()
        app.hands.gate.shut()
        app.writer.hears("abre a calculadora, abre o relógio, rola")
        try await app.opens(1)
        app.assembly.heard(.invocationListeningStopped)
        app.hands.gate.open()
        try await eventually("the microphone closes") { !app.microphone.isOpen }
        app.writer.hears("abre a calculadora, abre o relógio, abre a calculadora e")
        app.release()
        try await app.rests()
        #expect(!app.overlay.recordedStates().contains { $0.state == .interrupted }, "\(app.overlay.recordedStates())")
        #expect(!app.microphone.isOpen)
        await app.end()
    }

    @Test func whoLeavesBetweenTwoPartsInterruptsNothing() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        try await app.talks(until: "it listens on") { await app.assembly.currentSession()?.state == .listening }
        app.assembly.heard(.invocationCancelled)
        try await eventually("the microphone closes") { !app.microphone.isOpen }
        app.writer.ends(with: "Abre a calculadora e abre o relógio.")
        app.release()
        try await app.rests()
        #expect(!app.overlay.recordedStates().contains { $0.state == .interrupted }, "\(app.overlay.recordedStates())")
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    @Test func afterTheReleaseOnlyTheFinalCounts() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        try await app.talks(until: "it listens on") { await app.assembly.currentSession()?.state == .listening }
        app.writer.ends(with: "Abre a calculadora.")
        app.release()
        app.writer.hears("abre a calculadora e abre o relógio e")
        try await app.rests()
        try await Task.sleep(for: .milliseconds(400))
        #expect(await app.opened == ["Calculadora"])
        await app.end()
    }

    @Test func withTheShortcutHeldOnlyTheReleaseEndsIt() async throws {
        let app = try await App()
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        app.writer.ends(with: "Abre a calculadora e abre o relógio.")
        try await app.pauses(for: 2_500)
        #expect(await app.opened == ["Calculadora"], "a pause ends nothing")
        #expect(app.microphone.isOpen)
        app.release()
        try await app.opens(2)
        try await app.rests()
        #expect(await app.opened == ["Calculadora", "Relógio"])
        await app.end()
    }

    /// The first part was taken for talk, and the next one makes no sense without it: both wait for the whole sentence, which the person
    /// is still saying.
    @Test func partsTakenBackAreDoneWithTheWholeSentence() async throws {
        let app = try await App(takenForTalk: "take me to X")
        try await app.press()
        app.writer.hears("take me to X, cria uma nota, rola")
        try await app.talks(until: "a part was judged") { !app.said.withLock { $0.isEmpty } }
        try await app.talks(until: "it listens on") { await app.assembly.currentSession()?.state == .listening }
        #expect(app.microphone.isOpen, "the shortcut is still held")
        app.writer.ends(with: "Take me to X, cria uma nota.")
        app.release()
        try await app.opens(1)
        #expect(app.said.withLock { $0 } == ["take me to X", "Take me to X, cria uma nota."])
        #expect(app.microphone.opens == 1, "the microphone never closed")
        try await app.rests()
        await app.end()
    }

    /// The hand on the shortcut tells the person from what plays.
    @Test func overSoundTheShortcutHeldStillRunsTheFirstPart() async throws {
        let app = try await App(plays: true)
        try await app.press()
        app.writer.hears("abre a calculadora e")
        try await app.opens(1)
        #expect(app.microphone.isOpen, "the person is still talking")
        app.writer.ends(with: "Abre a calculadora e abre o relógio.")
        app.release()
        try await app.opens(2)
        try await app.rests()
        #expect(await app.opened == ["Calculadora", "Relógio"])
        await app.end()
    }
}
