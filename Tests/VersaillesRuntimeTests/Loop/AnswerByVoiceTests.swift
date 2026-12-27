import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// The whole session with a scripted microphone: the real router, gate and listener, and the words a recognizer writes.
@Suite("A question answered by voice, without the name", .timeLimit(.minutes(5)))
struct AnswerByVoiceTests {
    private final class Playback: MediaPlaybackProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var playing: Bool? = false, asked = 0
        private var call: Bool?
        init(call: Bool? = false) { self.call = call }
        /// The system stops saying what plays, and whether it is a call.
        func goesDark() { lock.withLock { (playing, call) = (nil, nil) } }
        func play(_ now: Bool?) { lock.withLock { playing = now } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? { lock.withLock { asked += 1; return playing } }
        var timesAsked: Int { lock.withLock { asked } }
        func isInACall() async -> Bool? { lock.withLock { call } }
    }

    /// The volume of this Mac. `answers`: what becomes of being asked for silence.
    private final class Silencer: SoundSilencing, @unchecked Sendable {
        private let lock = NSLock(), playback: Playback, answers: SoundSilence
        private var said: [String] = []
        init(_ playback: Playback, _ answers: SoundSilence) { (self.playback, self.answers) = (playback, answers) }
        /// What was asked of it, in order.
        var log: [String] { lock.withLock { said } }
        func silence(for question: UUID) async -> SoundSilence {
            lock.withLock { said.append("silence") }
            if answers == .silent { playback.play(false) }
            return answers
        }
        func giveBack(after question: UUID) async { lock.withLock { said.append("back") } }
    }

    private struct Enrichment: StepGateContextEnrichmentProvider {
        let injection: Double
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(injectionProbability: injection)
        }
    }

    /// The microphone, noting for whom it was left open.
    private struct LeftMicrophone: HandsOverAudioInput {
        let base: FakeAudioInput
        let left = Box<[MicrophoneHandover]>([])
        var level: AsyncStream<Float> { base.level }
        func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> { try await base.start(config) }
        func stop() async { await base.stop() }
        func stop(leavingItFor next: MicrophoneHandover) async {
            left.update { $0.append(next) }
            await base.stop()
        }
        func openAhead(_ configuration: AudioInputConfiguration) async {}
    }

    private struct Bench {
        let time = ManualTimeSource(), playback: Playback, executor = FakeStepExecutor()
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang), recognizer = ScriptedOnDeviceRecognizer()
        let audio = FakeAudioInput.openMicrophone(), microphone: LeftMicrophone
        let voice: FakeVoiceIO, listener: StopOnlyListener, coordinator: SessionCoordinator
        let observer: FakeObserver, screen: ObservationUpdate, silencer: Silencer?
        /// What the microphone makes of words, written in the last digits of when they were said.
        enum Heard: UInt64 { case noProof = 1, room = 7, overNothing = 8, theComputer = 9 }
        private static let portuguese = SpokenMessages.isPortuguese()
        static let yes = AnswerGate.words(portuguese: portuguese)
        static func line(_ reason: AnswerSetAside, shortcut: String? = nil) -> String { reason.line(saying: yes, shortcut: shortcut) }

        /// `labels`: the buttons a plan clicks, one after the other. Each asks.
        /// The text of the screen went to the model, as in every request it plans. `injection`: how much it looks like orders.
        init(_ labels: [String] = ["Enviar"], reading: Duration? = nil, injection: Double? = nil, shortcut: String? = nil,
             silencing: SoundSilence? = nil, call: Bool? = false, isListening: Bool = true) {
            playback = Playback(call: call)
            let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
            let buttons = labels.enumerated().map { index, label in
                ScreenElement(id: ElementID(rawValue: "b\(index)"), role: .button, rawRole: "AXButton", title: label,
                              frame: Rect(x: 0, y: Double(index) * 40, width: 90, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
            }
            let steps = buttons.map { LoopTestFixtures.step(.click(target: .element($0.id), button: .left, count: 1), origin: .planner) }
            let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: buttons, capturedAt: Date(timeIntervalSince1970: 1_000))
            let read = ObservationUpdate(snapshot: snapshot, generation: 1, metadata: ObservationMetadata(
                focusedApp: app, elementOwners: Dictionary(uniqueKeysWithValues: buttons.map { ($0.id, app) }), containsScreenReadText: true))
            observer = FakeObserver(snapshot: snapshot, reobserveHandler: { _, _ in read })
            screen = read
            silencer = silencing.map { [playback] in Silencer(playback, $0) }
            voice = FakeVoiceIO(speakDelay: reading ?? .zero, isListening: isListening, waitClock: time.source)
            microphone = LeftMicrophone(base: audio)
            listener = StopOnlyListener(audioInput: microphone, recognizer: recognizer, names: { WakePhraseDetector(phrases: ["Versailles"]) },
                                        clock: time.source, hostTime: { [time] in time.host })
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream(steps.map { .action($0) } + [.control(.done)])) },
                    gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                    observer: observer, voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    gateContextEnrichmentProvider: injection.map(Enrichment.init), stopListener: listener, mediaPlayback: playback,
                    soundSilencer: silencer, measureVoice: {
                        switch Heard(rawValue: ($1.first ?? 0) % 1_000) {
                        case .room?: .room
                        case .overNothing?: .silence
                        case .theComputer?: .loudspeaker
                        case .noProof?, nil: nil
                        }
                    }, hostTime: { [time] in time.host }),
                configuration: SessionCoordinatorConfiguration(speakReplies: reading != nil, answerShortcut: shortcut), timeSource: time.source)
        }

        /// The request that ends in a question nobody asked for by name.
        /// `inDoubt`: made over sound, about something that is here, with nobody able to tell who made it.
        func ask(_ origin: RequestOrigin = .shortcut, conversation: ConversationSound? = nil, questions: Int = 1,
                 inDoubt measured: MeasuredVoice? = nil) async -> Task<Void, Never> {
            await observer.setObservation(screen)
            var said = LoopTestFixtures.transcript("resolve as minhas mensagens")
            said.origin = origin
            said.soundWhileSaid = measured != nil
            said.conversation = conversation
            (said.measured, said.isJudgedRequest) = (measured, measured != nil)
            let request = said
            let turn = Task { await coordinator.runTurn(transcript: request) }
            await asked(questions)
            return turn
        }

        func asked(_ count: Int) async {
            #expect(await waitUntil { await overlay.confirmationRequests.count >= count }, "question \(count)")
        }

        /// The microphone is open, and time enough passed for what is said now to be about the question.
        func listening() async {
            #expect(await waitUntil {
                if await listener.gaveAudioForTesting { return true }
                time.advance(by: .milliseconds(50))
                return false
            })
            time.advance(by: .seconds(2))
        }

        /// Of words that are said now.
        func times(of words: String, _ heard: Heard) -> [UInt64] {
            Array(repeating: time.host - 1_000 + heard.rawValue, count: WakeText.tokens(in: words).count + 1)
        }

        /// `heard`: nil from a recognizer that does not say when its words were said.
        func say(_ texts: String..., heard: Heard? = .noProof) async {
            guard let session = await recognizer.sessions.last else { return }
            for text in texts {
                let before = await listener.weighedForTesting
                session.say(text, wordTimes: heard.map { times(of: text, $0) })
                #expect(await waitUntil { await listener.weighedForTesting > before }, "\(text)")
            }
        }

        /// The shortcut goes down over the question, and `words` are said with it held.
        func hold(_ words: String, _ heard: Heard = .noProof) async throws {
            let question = try #require(await coordinator.pendingQuestion)
            #expect(await coordinator.beginHeldAnswer(for: question) == question)
            time.advance(by: .seconds(1))
            var said = LoopTestFixtures.transcript(words)
            (said.origin, said.wordTimes) = (.shortcut, times(of: words, heard))
            #expect(await coordinator.answer(said, to: question) == .taken)
            await coordinator.endHeldAnswer()
        }

        /// Words that another microphone brings, begun now, a second after whatever was there before.
        func said(_ words: String, _ origin: RequestOrigin, measured: MeasuredVoice?, overSound: Bool = true) -> Transcript {
            time.advance(by: .seconds(1))
            var said = LoopTestFixtures.transcript(words)
            (said.origin, said.soundWhileSaid, said.measured, said.wordTimes) = (origin, overSound, measured, times(of: words, .noProof))
            return said
        }

        /// With a question on the screen: it plays, or stops, and the watch over the sound knows.
        func plays(_ now: Bool?) async {
            playback.play(now)
            let before = playback.timesAsked
            #expect(await waitUntil { playback.timesAsked > before + 1 })
        }

        /// Nothing more is said.
        func settle() async {
            time.advance(by: StopOnlyListener.unfinishedStopDelay)
            await audio.goOn(until: listener, reading: await recognizer.sessions.last)
        }

        func runs(_ count: Int = 1) async -> Bool { await waitUntil { await executor.executedSteps.count == count } }

        /// Far longer than an accepted answer takes to run its step.
        func staysAsking(steps: Int = 0, after words: String = "") async {
            try? await Task.sleep(for: .milliseconds(250))
            #expect(await executor.executedSteps.count == steps, "\(words)")
            #expect(await coordinator.state == .awaitingConfirmation, "\(words)")
        }

        func end(_ turn: Task<Void, Never>) async {
            await coordinator.stop()
            await turn.value
            #expect(await !listener.isListening)
        }
    }

    // MARK: Yes and no

    @Test("with the text of the screen in the request, the word alone approves in silence, whatever is asked", arguments: [
        ("Enviar", "sim"), ("Send", "yes"), ("Pagar agora", "Sim."), ("Comprar", "sim"), ("Excluir", "pode"), ("Excluir permanentemente", "sim"),
        ("Delete permanently", "yes"), ("Apagar todos os dados", "pode sim"), ("Excluir permanentemente", "confirmar"), ("Instalar", "sim"),
        ("Enviar", "confirmar"), ("Enviar", "Confirma."), ("Enviar", "confirmo"), ("Enviar", "pode confirmar"), ("Enviar", "confirm"),
        ("Enviar", "yes, confirm"), ("Enviar", "pode mandar"), ("Send", "confirm"), ("Publicar", "confirmar"), ("Fechar documento", "pode fechar"), ("Sair", "confirmar"),
        ("Copiar", "confirmar"), ("Close document", "confirm"), ("Submit", "confirm"), ("Pagar agora", "pode pagar"), ("Comprar", "confirmar"),
        ("Compartilhar", "confirmar"), ("Authorize", "confirm"), ("Excluir", "confirmar"), ("Delete", "confirm"), ("Não salvar", "confirmar"),
        ("Instalar", "confirmar"), ("Excluir permanentemente", "pode apagar"), ("Delete permanently", "yes, delete"),
    ], [RequestOrigin.shortcut, .wakePhrase])
    func approves(_ question: (label: String, words: String), origin: RequestOrigin) async {
        let bench = Bench([question.label])
        let turn = await bench.ask(origin)
        await bench.listening()
        await bench.say(question.words)
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("the pill says from the start what answers any question, a deletion for good too", arguments: ["Enviar", "Excluir permanentemente", "Erase All Data"])
    func whatAnswers(label: String) async {
        let bench = Bench([label])
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == SpokenMessages.answerByVoice(saying: Bench.yes) })
        await bench.say(Bench.yes)
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    // MARK: Over sound

    @Test("the sound is taken away for any question, and what is said then is from the room, with the name or without it", arguments: [
        ("Enviar", nil as MeasuredVoice?), ("Pagar agora", nil), ("Excluir permanentemente", nil), ("Fechar documento", nil), ("Enviar", .partly),
    ], ["sim", "Versailles, sim", "Versailles, pode confirmar"])
    func silencedForTheQuestion(_ question: (label: String, inDoubt: MeasuredVoice?), words: String) async {
        let bench = Bench([question.label], silencing: .silent)
        bench.playback.play(true)
        let turn = await bench.ask(inDoubt: question.inDoubt)
        await bench.listening()
        #expect(await waitUntil { bench.silencer?.log == ["silence"] })
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == SpokenMessages.answerByVoice(saying: Bench.yes) })
        await bench.say(words)
        await bench.settle()
        #expect(await bench.runs())
        #expect(await waitUntil { bench.silencer?.log == ["silence", "back"] }, "the sound comes back with the answer")
        await bench.end(turn)
    }

    @Test("however the question ends, the sound comes back", arguments: ["no", "click", "expired", "stop", "interrupted"])
    func theSoundComesBack(ending: String) async {
        let bench = Bench(["Fechar documento"], injection: 0.35, silencing: .silent)
        bench.playback.play(true)
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { bench.silencer?.log == ["silence"] })
        switch ending {
        case "no":
            await bench.say("não")
            await bench.settle()
        case "click":
            if let question = await bench.coordinator.pendingQuestion { await bench.coordinator.resolveConfirmation(id: question, approved: true) }
        case "expired": bench.time.advance(by: .seconds(600))
        case "stop": await bench.coordinator.stop()
        default: await bench.coordinator.interrupt(source: .escapeKey)
        }
        #expect(await waitUntil { bench.silencer?.log == ["silence", "back"] }, "\(ending)")
        await bench.end(turn)
    }

    @Test("on a call, or with no volume to lower, neither the word nor the name approves, and the pill says what to do", arguments: [
        (SoundSilence.inACall as SoundSilence?, AnswerSetAside.mayBeTheCall), (.impossible, .mayBeTheComputer), (nil, .mayBeTheComputer),
    ], ["Enviar", "Pagar agora", "Excluir permanentemente"])
    func soundThatIsLeft(_ sound: (silence: SoundSilence?, reason: AnswerSetAside), label: String) async {
        let bench = Bench([label], silencing: sound.silence)
        bench.playback.play(true)
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == Bench.line(sound.reason) }, "from the start")
        for (count, words) in ["sim", "Versailles, sim"].enumerated() {
            await bench.say(words)
            await bench.settle()
            #expect(await waitUntil { await bench.overlay.hints.count == count + 1 })
            bench.time.advance(by: .seconds(2))
        }
        #expect(await Set(bench.overlay.hints) == [Bench.line(sound.reason)])
        await bench.staysAsking()
        // The person does what it says, and says it again.
        await bench.plays(false)
        bench.time.advance(by: .seconds(3))
        await bench.say("sim")
        await bench.settle()
        #expect(await bench.runs(), "at the first time")
        await bench.end(turn)
    }

    /// What the computer plays reaches nobody else: `isAnySoundPlaying` says no for headphones and for a muted output.
    @Test("with headphones, or on a call muted before the question, the first word counts", arguments: ["sim", "Versailles, sim"])
    func nothingHeardInTheRoom(words: String) async {
        let bench = Bench(["Excluir permanentemente"], injection: 0.35, silencing: .inACall)
        let turn = await bench.ask()
        await bench.listening()
        await bench.say(words)
        await bench.settle()
        #expect(await bench.runs())
        #expect(bench.silencer?.log == [])
        await bench.end(turn)
    }

    @Test("on a call, with a request nobody doubts, the name proves nothing: the other end may say it too", arguments: [
        ("Enviar", "sim"), ("Pagar agora", "pode pagar"), ("Compartilhar", "confirmar"), ("Excluir", "confirmar"), ("Instalar", "confirmar"),
        ("Excluir permanentemente", "sim"),
    ], [(true as Bool?, AnswerSetAside.mayBeTheCall), (nil, .mayBeTheComputer)])
    func theNameOnACall(_ question: (label: String, words: String), _ call: (known: Bool?, reason: AnswerSetAside)) async {
        let bench = Bench([question.label], silencing: .silent, call: call.known)
        let line = Bench.line(call.reason)
        bench.playback.play(true)
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == line }, "from the start")
        for (count, words) in ["Versailles, \(question.words)", question.words].enumerated() {
            await bench.say(words)
            await bench.settle()
            #expect(await waitUntil { await bench.overlay.hints.count == count + 1 }, "\(words)")
            bench.time.advance(by: .seconds(2))
        }
        #expect(await Set(bench.overlay.hints) == [line])
        await bench.staysAsking()
        #expect(bench.silencer?.log == [], "a call is left as it is")
        // Shown to be of the room, the same words count at once.
        await bench.say(question.words, heard: .room)
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("where the system does not say what plays, the pill says so, and the name is no proof", arguments: ["Enviar", "Fechar documento"])
    func nobodyCanTell(label: String) async {
        let bench = Bench([label], silencing: .impossible, call: nil)
        bench.playback.play(nil)
        let turn = await bench.ask()
        await bench.listening()
        // With no shortcut to hold, there is the button.
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == Bench.line(.onlyWithTheShortcut) }, "from the start")
        await bench.say("Versailles, sim")
        await bench.settle()
        #expect(await waitUntil { await bench.overlay.hints == [Bench.line(.onlyWithTheShortcut)] })
        await bench.staysAsking()
        await bench.end(turn)
    }

    /// `sound`: what the system says of it. macOS 14.0 and 14.1 say nothing at all.
    @Test("where the system does not say whether it is a call, a yes counts with the shortcut held, and without it the pill asks for that", arguments: [
        nil, false as Bool?,
    ], ["Enviar", "Pagar agora", "Excluir permanentemente"])
    func aCallNobodyCanTell(sound: Bool?, label: String) async throws {
        let bench = Bench([label], shortcut: "Fn+Control", silencing: .impossible, call: nil), line = Bench.line(.onlyWithTheShortcut, shortcut: "Fn+Control")
        #expect(line.contains("Fn+Control") && line.contains(Bench.yes))
        bench.playback.play(sound)
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == line }, "from the start")
        for (count, words) in ["sim", "Versailles, sim"].enumerated() {
            await bench.say(words)
            await bench.settle()
            #expect(await waitUntil { await bench.overlay.hints.count == count + 1 }, "\(words)")
            bench.time.advance(by: .seconds(2))
        }
        #expect(await Set(bench.overlay.hints) == [line])
        await bench.staysAsking()
        try await bench.hold("sim")
        #expect(await bench.runs(), "at the first time")
        await bench.end(turn)
    }

    /// Nothing is particular to an old macOS: this one said that all was quiet, until it said no more.
    @Test("a system that stops saying what plays is as one that never did", arguments: [true, false])
    func theReadingFails(held: Bool) async throws {
        let bench = Bench(["Excluir permanentemente"], shortcut: "Fn+Control", silencing: .silent)
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == SpokenMessages.answerByVoice(saying: Bench.yes) })
        bench.playback.goesDark()
        await bench.plays(nil)
        bench.time.advance(by: .seconds(3))
        if held {
            try await bench.hold("sim")
            #expect(await bench.runs())
        } else {
            await bench.say("sim")
            await bench.settle()
            #expect(await waitUntil { await bench.overlay.hints == [Bench.line(.onlyWithTheShortcut, shortcut: "Fn+Control")] })
            await bench.staysAsking()
        }
        #expect(bench.silencer?.log == [])
        await bench.end(turn)
    }

    @Test("where nobody can tell whether it is a call, the shortcut is no proof over what is known to play", arguments: [
        (true as Bool?, Bench.Heard.noProof, false), (true, .room, true), (nil, .theComputer, false),
    ])
    private func theShortcutOverWhatPlays(sound: Bool?, heard: Bench.Heard, approves: Bool) async throws {
        let bench = Bench(shortcut: "Fn+Control", silencing: .impossible, call: nil)
        bench.playback.play(sound)
        let turn = await bench.ask()
        await bench.listening()
        try await bench.hold("sim", heard)
        if approves { #expect(await bench.runs()) } else {
            #expect(await waitUntil { await bench.overlay.hints == [Bench.line(sound == true ? .mayBeTheComputer : .loudspeaker)] })
            await bench.staysAsking()
        }
        await bench.end(turn)
    }

    @Test("the same for the words of a conversation, said by name", arguments: [(MeasuredVoice.room as MeasuredVoice?, true), (nil, false), (.partly, false)])
    func theNameOnACallInAConversation(measured: MeasuredVoice?, approves: Bool) async {
        let bench = Bench(call: true)
        bench.playback.play(true)
        let turn = await bench.ask(.wakePhrase)
        await bench.coordinator.handleTranscript(bench.said("confirmar", .wakePhrase, measured: measured))
        if approves { #expect(await bench.runs()) } else {
            #expect(await waitUntil { await bench.overlay.hints == [Bench.line(.mayBeTheCall)] })
            await bench.staysAsking()
        }
        await bench.end(turn)
    }

    @Test("a measure that shows the room counts during a call, also for a deletion")
    func measuredInTheRoomDuringACall() async {
        let bench = Bench(["Excluir permanentemente"], injection: 0.35, silencing: .inACall)
        bench.playback.play(true)
        let turn = await bench.ask()
        await bench.listening()
        await bench.say("pode apagar", heard: .room)
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("the word alone refuses, in silence or not", arguments: [
        "cancelar", "cancela", "não", "cancel", "não apaga não", "cancela isso aí", "não, obrigado", "espera", "deixa pra lá", "sim, mas não", "wait",
    ], [true, false])
    func refuses(words: String, playing: Bool) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        await bench.plays(playing)
        await bench.say(words)
        await bench.settle()
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("what is no answer leaves the question", arguments: [
        "ok", "confirmar presença no evento", "cancela a reunião de amanhã", "confirm the booking",
    ])
    func noAnswer(words: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        await bench.say(words)
        await bench.settle()
        await bench.staysAsking()
        #expect(await bench.overlay.hints.isEmpty, "nobody answered")
        await bench.end(turn)
    }

    @Test("a sentence that goes on while only its first word is written answers nothing", arguments: [
        ("confirmar", "confirmar presença no evento"), ("cancela", "cancela a reunião de amanhã"), ("confirm", "confirm the booking"),
    ])
    func halfWritten(written: String, said: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        await bench.recognizer.sessions.last?.hears(said)
        await bench.say(written)
        await bench.settle()
        #expect(await waitUntil { await bench.recognizer.sessions.last?.finalsAsked == 1 })
        await bench.staysAsking()
        await bench.end(turn)
    }

    // MARK: Whose voice

    /// `overNothing`: the comparison heard no sound, and the system says there was. Who disagrees proves nothing.
    @Test("over sound, only a voice in the room approves, with the name or without it; the pill says why each time, and the question gets its time again once",
          arguments: [(Bench.Heard.room as Bench.Heard?, true), (.overNothing, false), (.noProof, false), (nil, false)], ["confirmar", "Versailles, sim"])
    private func overSound(_ voice: (heard: Bench.Heard?, approves: Bool), words: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        await bench.plays(true)
        await bench.say(words, heard: voice.heard)
        await bench.settle()
        if voice.approves {
            #expect(await bench.runs())
        } else {
            for count in 1...3 {
                #expect(await waitUntil { await bench.overlay.hints.count == count })
                bench.time.advance(by: .seconds(2))
                if count < 3 { await bench.say(words, heard: voice.heard) }
                await bench.settle()
            }
            await bench.staysAsking()
            #expect(await Set(bench.overlay.hints) == [Bench.line(voice.heard == nil ? .unknownStart : .mayBeTheComputer)])
            #expect(await bench.overlay.moreTime == bench.overlay.confirmationRequests.map(\.id))
        }
        await bench.end(turn)
    }

    // MARK: When

    @Test("an answer to a question answers only that one")
    func twoQuestions() async {
        let bench = Bench(["Enviar", "Publicar"])
        let turn = await bench.ask(.wakePhrase)
        await bench.listening()
        await bench.say("confirmar")
        await bench.settle()
        #expect(await bench.runs())
        await bench.asked(2)
        // Written as the second one appears: it was said to the first.
        await bench.say("Confirmar", "Confirmar.")
        await bench.settle()
        await bench.staysAsking(steps: 1)
        bench.time.advance(by: .seconds(2))
        await bench.say("Confirmar")
        await bench.settle()
        #expect(await bench.runs(2))
        await bench.end(turn)
    }

    @Test("with the shortcut each question has a microphone of its own")
    func twoMicrophones() async {
        let bench = Bench(["Enviar", "Publicar"])
        let turn = await bench.ask()
        for count in 1...2 {
            await bench.asked(count)
            #expect(await waitUntil { await bench.recognizer.sessions.count == count })
            await bench.listening()
            await bench.say("confirmar")
            await bench.settle()
            #expect(await bench.runs(count))
            #expect(await waitUntil { await bench.recognizer.sessions[count - 1].wasCancelled }, "closed with its question")
        }
        await turn.value
        #expect(await !bench.listener.isListening)
        #expect(bench.audio.stopCount() == 2)
        await bench.end(turn)
    }

    @Test("a word said before the question approves nothing", arguments: [
        "confirmar", "não", "Versailles, confirmar", "abre o Mail e depois confirmar",
    ])
    func saidBefore(words: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        #expect(await waitUntil { await bench.listener.gaveAudioForTesting })
        // Written as the question appears: it was said before.
        await bench.say(words)
        await bench.settle()
        await bench.staysAsking()
        await bench.end(turn)
    }

    @Test("a question whose time is over is not approved, and its microphone is closed")
    func expired() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        let session = await bench.recognizer.sessions.last
        bench.time.advance(by: .seconds(600))
        #expect(await waitUntil { await !bench.listener.isListening })
        session?.say("confirmar")
        bench.time.advance(by: .seconds(5))
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("a session that reads its own microphone listens for the answer to a request by name only while that one is closed", arguments: [true, false])
    func ownMicrophone(isOpen: Bool) async {
        let bench = Bench(isListening: isOpen)
        await bench.coordinator.start(monitorVoice: true)
        let turn = await bench.ask(.wakePhrase)
        if isOpen {
            bench.time.advance(by: .seconds(2))
            await bench.staysAsking()
            #expect(await bench.recognizer.sessions.isEmpty)
        } else {
            await bench.listening()
            await bench.say("confirmar")
            await bench.settle()
            #expect(await bench.runs())
        }
        await bench.end(turn)
    }

    @Test("a click closes the microphone")
    func clicked() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        if let question = await bench.overlay.confirmationRequests.first { await bench.coordinator.resolveConfirmation(id: question.id, approved: true) }
        #expect(await bench.runs())
        await turn.value
        #expect(await !bench.listener.isListening)
        await bench.end(turn)
    }

    @Test("the assistant reading out a question does not answer it; the person does, when it is over")
    func itsOwnVoice() async {
        let bench = Bench(["Confirmar"], reading: .seconds(30))
        let turn = await bench.ask()
        await bench.listening()
        #expect(await bench.voice.spokenTexts.count == 1)
        for words in ["confirmar", "clicar no botão confirmar"] {
            await bench.say(words, heard: .room)
            await bench.settle()
            await bench.staysAsking()
        }
        await bench.end(turn)
    }

    // MARK: The microphone

    @Test("a typed request opens no microphone and says nothing about voice")
    func typed() async {
        let bench = Bench()
        let turn = await bench.ask(.typed)
        for _ in 0..<10 {
            bench.time.advance(by: .milliseconds(100))
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await bench.recognizer.sessions.isEmpty)
        #expect(await bench.overlay.invitations.isEmpty)
        await bench.end(turn)
    }

    @Test("with the shortcut, nothing listens until there is a question, nor while the shortcut is still held")
    func onlyForTheQuestion() async {
        let bench = Bench()
        await bench.coordinator.beginPanelSpeech(handsOverPartials: true)
        let turn = await bench.ask()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await bench.recognizer.sessions.isEmpty, "the held microphone is the only one")
        await bench.coordinator.endUtterance()
        await bench.listening()
        await bench.say("confirmar")
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("the shortcut held over the question takes the microphone, and gives it back if the question stays")
    func heldMeanwhile() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        #expect(await bench.coordinator.beginHeldAnswer() != nil)
        #expect(await !bench.listener.isListening)
        #expect(bench.microphone.left.value == [.heldAnswer], "what is said while the answer gets ready is heard")
        await bench.coordinator.endHeldAnswer()
        await bench.listening()
        await bench.say("confirmar")
        await bench.settle()
        #expect(await bench.runs())
        await turn.value
        #expect(bench.microphone.left.value == [.heldAnswer], "opened for the question only, it closes with the answer")
        await bench.end(turn)
    }

    /// Another key joined the shortcut: nothing said with it down counts, also not as said without it.
    @Test("words of an answer given up approve nothing when the microphone goes on", arguments: ["confirmar", "pode mandar"])
    func givenUp(words: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        #expect(await bench.coordinator.beginHeldAnswer() != nil)
        await bench.coordinator.endHeldAnswer()
        #expect(await waitUntil { await bench.listener.gaveAudioForTesting })
        await bench.say(words)
        await bench.settle()
        await bench.staysAsking()
        bench.time.advance(by: .seconds(2))
        await bench.say(words)
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    // MARK: The conversation

    @Test("in a conversation the same words answer", arguments: [
        ("confirmar", ConversationSound.silence, Bench.Heard.noProof as Bench.Heard?, true), ("confirm", .silence, .noProof, true),
        ("pode mandar", .silence, .noProof, true), ("sim", .silence, .noProof, true), ("sim", .silence, .overNothing, true), ("sim", .silence, nil, false),
        ("confirmar presença no evento", .silence, .noProof, false),
        ("confirmar", .playing, nil, false), ("confirmar", .playing, .noProof, false), ("confirmar", .playing, .room, true),
        ("confirm", .playing, .overNothing, false), ("sim", .playing, .overNothing, false), ("sim", .playing, .room, true),
    ])
    private func conversation(words: String, sound: ConversationSound, heard: Bench.Heard?, approves: Bool) async {
        let bench = Bench()
        let turn = await bench.ask(.openMicrophone, conversation: .silence)
        #expect(await waitUntil { await !bench.overlay.invitations.isEmpty }, "its microphone is open already")
        var said = LoopTestFixtures.transcript(words)
        said.origin = .openMicrophone
        said.conversation = sound
        bench.time.advance(by: .seconds(1))
        said.wordTimes = heard.map { bench.times(of: words, $0) }
        // What is more than an answer is the next request, which the panel hands over in its own turn.
        if words.count < 20 {
            await bench.coordinator.handleTranscript(said)
        } else {
            #expect(!ConfirmationMatcher.isAnswerAlone(words))
        }
        if approves { #expect(await bench.runs()) } else { await bench.staysAsking() }
        #expect(await bench.recognizer.sessions.isEmpty, "no second microphone")
        await bench.end(turn)
    }

    /// The output it left open is no sound for whoever looks at what comes out of it (`isAnySoundPlaying`).
    @Test("a paused video is silence: it answers a deletion for good and what a video may have asked", arguments: [
        ("Excluir permanentemente", "sim", RequestOrigin.shortcut, nil as ConversationSound?),
        ("Delete permanently", "yes, delete", .shortcut, nil), ("Enviar", "sim", .openMicrophone, .playing),
    ])
    func overAPausedVideo(label: String, words: String, origin: RequestOrigin, conversation: ConversationSound?) async {
        for name in ["", "Versailles, "] {
            let bench = Bench([label])
            bench.playback.play(true)
            let turn = await bench.ask(origin, conversation: conversation)
            await bench.plays(false)
            if conversation == nil {
                await bench.listening()
                await bench.say(name + words, heard: .overNothing)
                await bench.settle()
            } else {
                bench.time.advance(by: .seconds(1))
                var said = LoopTestFixtures.transcript(words)
                said.origin = name.isEmpty ? .openMicrophone : .wakePhrase
                said.conversation = .silence
                said.wordTimes = bench.times(of: words, .overNothing)
                await bench.coordinator.handleTranscript(said)
            }
            #expect(await bench.runs(), "\(name)\(words)")
            await bench.end(turn)
        }
    }

    // MARK: Measured when it was heard

    /// What the microphone said of an answer called by name over sound: a video says the name too.
    @Test("by name over sound, only what is known to come from the room counts", arguments: [
        (MeasuredVoice.room as MeasuredVoice?, true), (.silence, false), (nil, false), (.partly, false), (.mixed, false), (.loudspeaker, false),
    ], [("Enviar", "sim"), ("Pagar agora", "pode pagar"), ("Excluir permanentemente", "sim"), ("Delete permanently", "yes, delete")])
    func measuredByName(_ voice: (measured: MeasuredVoice?, counts: Bool), _ question: (label: String, words: String)) async {
        let bench = Bench([question.label])
        let turn = await bench.ask()
        await bench.plays(true)
        await bench.coordinator.handleTranscript(bench.said(question.words, .wakePhrase, measured: voice.measured))
        if voice.counts {
            #expect(await bench.runs())
            #expect(await bench.overlay.hints.isEmpty)
        } else {
            await bench.staysAsking()
            #expect(await bench.overlay.hints.count == 1)
        }
        await bench.end(turn)
    }

    @Test("words already measured are not measured again, and measuring them approves no more than before")
    func measuredOnce() async {
        // Its times say it is the loudspeaker's: the measure that came with it is the one that counts.
        let bench = Bench()
        let turn = await bench.ask()
        await bench.coordinator.handleTranscript(bench.said("confirmar", .openMicrophone, measured: .room))
        #expect(await bench.runs())
        await bench.end(turn)
        // What a video may have asked for is answered by whoever is here: the proof is of the answer, not of the request.
        let video = Bench()
        video.playback.play(true)
        let asked = await video.ask(.openMicrophone, conversation: .playing)
        await video.coordinator.handleTranscript(video.said("confirmar", .openMicrophone, measured: .partly))
        await video.staysAsking()
        await video.plays(false)
        await video.coordinator.handleTranscript(video.said("confirmar", .openMicrophone, measured: .silence, overSound: false))
        #expect(await video.runs())
        await video.end(asked)
    }

    /// The video that may have asked may answer too, and may know the name.
    @Test("a request nobody knows who made over sound is not approved over sound, with the name or without it, and is once it is known to be the room",
          arguments: [MeasuredVoice.partly, .mixed], [nil, ConversationSound.playing])
    func bornInDoubt(measured: MeasuredVoice, conversation: ConversationSound?) async {
        for proof in [MeasuredVoice.silence, .room] {
            let bench = Bench()
            bench.playback.play(true)
            let turn = await bench.ask(.openMicrophone, conversation: conversation, inDoubt: measured)
            for (words, origin) in [("pode mandar", RequestOrigin.openMicrophone), ("yes, send", .openMicrophone), ("pode mandar", .wakePhrase)] {
                for unproven in [MeasuredVoice.partly, .mixed, .loudspeaker] {
                    await bench.coordinator.handleTranscript(bench.said(words, origin, measured: unproven))
                    await bench.staysAsking(after: "\(words), \(origin), \(unproven)")
                }
            }
            // Silence is of the whole Mac, and not of the words alone.
            if proof == .silence { await bench.plays(false) }
            await bench.coordinator.handleTranscript(bench.said("pode mandar", .openMicrophone, measured: proof, overSound: proof == .room))
            #expect(await bench.runs(), "\(proof)")
            await bench.end(turn)
        }
    }

    @Test("what this Mac itself said answers nothing, not even no")
    func theLoudspeakerDoesNotAnswer() async {
        let bench = Bench()
        let turn = await bench.ask()
        for words in ["não", "confirmar", "abre o Safari"] {
            await bench.coordinator.handleTranscript(bench.said(words, .openMicrophone, measured: .loudspeaker))
            await bench.staysAsking()
        }
        await bench.coordinator.handleTranscript(bench.said("não", .openMicrophone, measured: .room))
        #expect(await waitUntil { await bench.coordinator.hasPendingConfirmation == false })
        await bench.end(turn)
    }

    /// The words took a moment to be compared, and the person clicked meanwhile.
    @Test func anAnswerThatComesAfterTheClickIsNoRequest() async throws {
        let bench = Bench()
        let turn = await bench.ask(.shortcut, conversation: .playing)
        let question = try #require(await bench.coordinator.pendingQuestion)
        await bench.coordinator.resolveConfirmation(id: question, approved: true)
        #expect(await bench.runs())
        var late = bench.said("confirmar", .openMicrophone, measured: .room)
        late.conversation = .playing
        await bench.coordinator.handleAnswer(late, to: question)
        // Far longer than a request takes to ask its own.
        try await Task.sleep(for: .milliseconds(400))
        #expect(await bench.coordinator.pendingQuestion == nil)
        #expect(await bench.overlay.confirmationRequests.count == 1)
        await bench.end(turn)
    }

    /// Whoever keeps other requests in line asks this before the words take the place of the question.
    @Test("another request is no answer to the question, a yes that is not enough still is, and after it only an answer is", arguments: [
        ("pode mandar", true), ("sim", true), ("não", true), ("abre o Safari", false), ("rola para baixo", false),
    ])
    func whatAnswersIt(words: String, isAnswer: Bool) async throws {
        let bench = Bench()
        let turn = await bench.ask()
        let question = try #require(await bench.coordinator.pendingQuestion)
        #expect(await bench.coordinator.answers(words, to: question) == isAnswer)
        #expect(await bench.coordinator.isSaid(words, to: question), "nothing answered it yet")
        await bench.coordinator.resolveConfirmation(id: question, approved: true)
        #expect(await bench.runs())
        #expect(await bench.coordinator.isSaid(words, to: question) == isAnswer)
        await bench.end(turn)
    }

    @Test("a sentence of a video that starts as a stop does stops nothing", arguments: [
        "Para quem não me conhece, eu sou o apresentador", "Para começar, abra o aplicativo", "Espera que eu vou te mostrar",
        "Segura essa informação", "cancela",
    ], [MeasuredVoice.loudspeaker, nil] as [MeasuredVoice?])
    func aVideoStopsNothing(words: String, measured: MeasuredVoice?) async {
        // Nobody can tell who said "cancela": it is a no, which does no harm.
        guard measured != nil || words != "cancela" else { return }
        let bench = Bench()
        let turn = await bench.ask(.shortcut, conversation: .playing)
        var said = bench.said(words, .openMicrophone, measured: measured)
        said.conversation = .playing
        await bench.coordinator.handleTranscript(said)
        await bench.staysAsking()
        await bench.end(turn)
    }

    @Test("somebody near stops it, and \"pare\" alone does whoever says it", arguments: [
        ("para de rolar", MeasuredVoice.room as MeasuredVoice?), ("pare", nil), ("pare", .loudspeaker),
    ])
    func aPersonStopsIt(words: String, measured: MeasuredVoice?) async {
        let bench = Bench()
        let turn = await bench.ask(.shortcut, conversation: .playing)
        var said = bench.said(words, .openMicrophone, measured: measured)
        said.conversation = .playing
        await bench.coordinator.handleTranscript(said)
        #expect(await waitUntil { await !bench.coordinator.hasPendingConfirmation })
        await bench.end(turn)
    }

    // MARK: The pill

    @Test("the pill says it can be answered by voice once somebody hears, and takes it back when nobody does")
    func invitation() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await !bench.overlay.invitations.isEmpty })
        #expect(await bench.overlay.invitations.first?.text == SpokenMessages.answerByVoice(saying: Bench.yes))
        #expect(await bench.overlay.invitations.first?.question == bench.overlay.confirmationRequests.first?.id)
        for count in 1...2 {
            #expect(await waitUntil { await bench.recognizer.sessions.count == count })
            #expect(await waitUntil { await bench.listener.gaveAudioForTesting })
            await bench.recognizer.sessions.last?.die()
        }
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == nil })
        await bench.staysAsking()
        await bench.end(turn)
        #expect(SpokenMessages.answerByVoice(saying: "pode apagar", preferredLanguages: ["pt-BR"]) == "Diga “pode apagar” ou “cancelar”")
        #expect(SpokenMessages.answerByVoice(saying: "confirm", preferredLanguages: ["en-US"]) == "Say “confirm” or “cancel”")
        #expect(SpokenMessages.answerWithTheShortcut("Fn+Control", saying: "pode apagar", preferredLanguages: ["pt-BR"])
            == "Segure Fn+Control e diga “pode apagar”")
        #expect(SpokenMessages.answerWithTheShortcut("Fn+Control", saying: "yes, delete", preferredLanguages: ["en-US"])
            == "Hold Fn+Control and say “yes, delete”")
    }

    @Test("a line about an answer set aside says what to do", arguments: AnswerSetAside.allCases)
    func whatToDo(_ reason: AnswerSetAside) {
        for (language, words) in [("pt-BR", "sim"), ("en-US", "yes")] {
            let line = reason.line(saying: words, shortcut: "Fn+Control", preferredLanguages: [language])
            #expect(line.contains("\(words)”") == (reason != .onlyByHand), "a voice answers with them, and what only a hand answers names none")
        }
        #expect(AnswerSetAside.mayBeTheCall.line(saying: "confirmar", preferredLanguages: ["pt-BR"])
            == "Silencie a chamada e diga “confirmar”, ou clique")
        #expect(AnswerSetAside.mayBeTheCall.line(saying: "confirm", preferredLanguages: ["en-US"])
            == "Mute the call and say “confirm”, or click")
    }
}
