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
        private var playing: Bool? = false
        private let call: Bool?
        init(call: Bool? = false) { self.call = call }
        func play(_ now: Bool?) { lock.withLock { playing = now } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? { lock.withLock { playing } }
        func isInACall() async -> Bool? { call }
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
        /// The words said by somebody in the room, by when they were said.
        static let room: UInt64 = 7
        static let aWordInTheRoom = [room, room]
        /// The same while an output was open and played nothing.
        static let nothing: UInt64 = 8
        static let aWordOverNothing = [nothing, nothing]
        private static let portuguese = SpokenMessages.isPortuguese()
        static let confirm = portuguese ? "confirmar" : "confirm", delete = portuguese ? "pode apagar" : "yes, delete"
        static func line(_ reason: AnswerSetAside, _ words: String = confirm) -> String { reason.line(saying: words, name: "Versailles") }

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
                                        clock: time.source)
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream(steps.map { .action($0) } + [.control(.done)])) },
                    gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                    observer: observer, voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    gateContextEnrichmentProvider: injection.map(Enrichment.init), stopListener: listener, mediaPlayback: playback,
                    soundSilencer: silencer, measureVoice: {
                        $1.allSatisfy { $0 == Bench.room } ? .room : $1.allSatisfy { $0 == Bench.nothing } ? .silence : nil
                    }),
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

        func say(_ texts: String..., wordTimes: [UInt64]? = nil) async {
            guard let session = await recognizer.sessions.last else { return }
            for text in texts {
                let before = await listener.weighedForTesting
                session.say(text, wordTimes: wordTimes)
                #expect(await waitUntil { await listener.weighedForTesting > before }, "\(text)")
            }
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

    @Test("a deletion for good is named, and the pill says so from the start and to who leaves it out", arguments: [
        "Excluir permanentemente", "Apagar todos os dados", "Erase All Data",
    ])
    func erasingForGood(label: String) async {
        let bench = Bench([label])
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == SpokenMessages.answerByVoice(saying: Bench.delete) })
        await bench.say("confirmar")
        await bench.settle()
        #expect(await waitUntil { await bench.overlay.hints == [Bench.line(.notTheWords, Bench.delete)] })
        await bench.staysAsking()
        bench.time.advance(by: .seconds(2))
        await bench.say("pode apagar")
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    // MARK: Over sound

    @Test("over sound the name before the words answers anything asked here, and the pill asks for it", arguments: [
        ("Enviar", "confirmar"), ("Pagar agora", "pode pagar"), ("Compartilhar", "confirmar"), ("Excluir", "confirmar"), ("Instalar", "confirmar"),
        ("Excluir permanentemente", "pode apagar"),
    ])
    func theNameOverSound(label: String, words: String) async {
        let bench = Bench([label], silencing: .silent)
        bench.playback.play(true)
        let turn = await bench.ask()
        await bench.listening()
        let asked = label == "Excluir permanentemente" ? Bench.delete : Bench.confirm
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == SpokenMessages.answerByVoice(saying: asked, after: "Versailles") })
        await bench.say(words)
        await bench.settle()
        #expect(await waitUntil { await bench.overlay.hints == [Bench.line(.needsTheName, asked)] })
        await bench.staysAsking()
        bench.time.advance(by: .seconds(2))
        await bench.say("Versailles, \(words)")
        await bench.settle()
        #expect(await bench.runs())
        #expect(bench.silencer?.log == [], "the sound is left alone where the name is enough")
        await bench.end(turn)
    }

    @Test("a screen that seems to give orders, or a request that may be the computer's, silences it: what is said then is from the room", arguments: [
        ("Fechar documento", "confirmar", 0.35 as Double?), ("Excluir permanentemente", "pode apagar", 0.35), ("Enviar", "confirmar", nil),
    ])
    func silencedForTheQuestion(label: String, words: String, injection: Double?) async {
        let bench = Bench([label], injection: injection, silencing: .silent)
        bench.playback.play(true)
        let turn = await bench.ask(inDoubt: injection == nil ? .partly : nil)
        await bench.listening()
        #expect(await waitUntil { bench.silencer?.log == ["silence"] })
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
        (SoundSilence.inACall, AnswerSetAside.mayBeTheCall), (.impossible, .mayBeTheComputer),
    ])
    func soundThatIsLeft(silence: SoundSilence, reason: AnswerSetAside) async {
        let bench = Bench(["Excluir permanentemente"], injection: 0.35, silencing: silence)
        bench.playback.play(true)
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == Bench.line(reason, Bench.delete) }, "from the start")
        for (count, words) in ["pode apagar", "Versailles, pode apagar"].enumerated() {
            await bench.say(words)
            await bench.settle()
            #expect(await waitUntil { await bench.overlay.hints.count == count + 1 })
            bench.time.advance(by: .seconds(2))
        }
        #expect(await Set(bench.overlay.hints) == [Bench.line(reason, Bench.delete)])
        await bench.staysAsking()
        // The person does what it says, and says it again. Untimed words may have begun a while before they were written.
        bench.playback.play(false)
        bench.time.advance(by: .seconds(3))
        await bench.say("pode apagar")
        await bench.settle()
        #expect(await bench.runs(), "at the first time")
        await bench.end(turn)
    }

    /// What the computer plays reaches nobody else: `isAnySoundPlaying` says no for headphones and for a muted output.
    @Test("with headphones, or on a call muted before the question, the first word counts", arguments: ["pode apagar", "Versailles, pode apagar"])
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
        ("Enviar", "confirmar"), ("Pagar agora", "pode pagar"), ("Compartilhar", "confirmar"), ("Excluir", "confirmar"), ("Instalar", "confirmar"),
        ("Excluir permanentemente", "pode apagar"),
    ], [(true as Bool?, AnswerSetAside.mayBeTheCall), (nil, .mayBeTheComputer)])
    func theNameOnACall(_ question: (label: String, words: String), _ call: (known: Bool?, reason: AnswerSetAside)) async {
        let bench = Bench([question.label], silencing: .silent, call: call.known)
        let line = Bench.line(call.reason, question.label == "Excluir permanentemente" ? Bench.delete : Bench.confirm)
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
        await bench.say(question.words, wordTimes: [Bench.room] + question.words.split(separator: " ").map { _ in Bench.room })
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("where the system does not say what plays, the pill asks for the shortcut, if it answers", arguments: [
        ("⌥Espaço" as String?, nil as Double?, AnswerSetAside.cannotTell), (nil, nil, .mayBeTheComputer), ("⌥Espaço", 0.35, .mayBeTheComputer),
    ])
    func nobodyCanTell(shortcut: String?, injection: Double?, reason: AnswerSetAside) async {
        let bench = Bench(["Fechar documento"], injection: injection, shortcut: shortcut, silencing: .impossible, call: nil)
        bench.playback.play(nil)
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == Bench.line(reason) }, "from the start")
        await bench.say("Versailles, confirmar")
        await bench.settle()
        #expect(await waitUntil { await bench.overlay.hints == [Bench.line(reason)] })
        await bench.staysAsking()
        await bench.end(turn)
    }

    @Test("the same for the words of a conversation, said by name", arguments: [(MeasuredVoice.room as MeasuredVoice?, true), (nil, false), (.partly, false)])
    func theNameOnACallInAConversation(measured: MeasuredVoice?, approves: Bool) async {
        let bench = Bench(call: true)
        bench.playback.play(true)
        let turn = await bench.ask(.wakePhrase)
        var answer = LoopTestFixtures.transcript("confirmar")
        (answer.origin, answer.soundWhileSaid, answer.measured) = (.wakePhrase, true, measured)
        await bench.coordinator.handleTranscript(answer)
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
        await bench.say("pode apagar", wordTimes: Bench.aWordInTheRoom + [Bench.room])
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("the word alone refuses, in silence or not", arguments: ["cancelar", "cancela", "não", "cancel"], [true, false])
    func refuses(words: String, playing: Bool) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        bench.playback.play(playing)
        await bench.say(words)
        await bench.settle()
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("what is no answer leaves the question", arguments: [
        "Sim.", "sim", "pode", "ok", "yes", "confirmar presença no evento", "cancela a reunião de amanhã", "confirm the booking",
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

    @Test("over sound, only a voice in the room approves with no name; the pill says why each time, and the question gets its time again once", arguments: [
        (Bench.aWordInTheRoom as [UInt64]?, true), (Bench.aWordOverNothing, true), ([1, 2], false), (nil, false),
    ])
    func overSound(wordTimes: [UInt64]?, approves: Bool) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        bench.playback.play(true)
        await bench.say("confirmar", wordTimes: wordTimes)
        await bench.settle()
        if approves {
            #expect(await bench.runs())
        } else {
            for count in 1...3 {
                #expect(await waitUntil { await bench.overlay.hints.count == count })
                bench.time.advance(by: .seconds(2))
                if count < 3 { await bench.say("confirmar", wordTimes: wordTimes) }
                await bench.settle()
            }
            await bench.staysAsking()
            #expect(await Set(bench.overlay.hints) == [Bench.line(.needsTheName)])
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
            await bench.say(words, wordTimes: Bench.aWordInTheRoom + words.split(separator: " ").dropFirst().map { _ in Bench.room })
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
        ("confirmar", ConversationSound.silence, nil as [UInt64]?, true), ("confirm", .silence, nil, true), ("pode mandar", .silence, nil, true),
        ("sim", .silence, nil, false), ("confirmar presença no evento", .silence, nil, false),
        ("confirmar", .playing, nil, false), ("confirmar", .playing, [1, 2], false), ("confirmar", .playing, Bench.aWordInTheRoom, true),
        ("confirm", .playing, Bench.aWordOverNothing, true), ("sim", .playing, Bench.aWordOverNothing, false),
        ("sim", .playing, Bench.aWordInTheRoom, false),
    ])
    func conversation(words: String, sound: ConversationSound, wordTimes: [UInt64]?, approves: Bool) async {
        let bench = Bench()
        let turn = await bench.ask(.openMicrophone, conversation: .silence)
        #expect(await waitUntil { await !bench.overlay.invitations.isEmpty }, "its microphone is open already")
        var said = LoopTestFixtures.transcript(words)
        said.origin = .openMicrophone
        said.conversation = sound
        said.wordTimes = wordTimes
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

    @Test("over a paused video the name answers too")
    func byNameOverAPausedVideo() async {
        let bench = Bench()
        bench.playback.play(true)
        let turn = await bench.ask()
        await bench.listening()
        await bench.say("Versailles, confirmar", wordTimes: Bench.aWordOverNothing + [Bench.nothing])
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("a paused video is silence: it answers a deletion for good and what a video may have asked", arguments: [
        ("Excluir permanentemente", "pode apagar", RequestOrigin.shortcut, nil as ConversationSound?),
        ("Delete permanently", "yes, delete", .shortcut, nil), ("Enviar", "confirmar", .openMicrophone, .playing),
    ])
    func overAPausedVideo(label: String, words: String, origin: RequestOrigin, conversation: ConversationSound?) async {
        for name in ["", "Versailles, "] {
            let bench = Bench([label])
            bench.playback.play(true)
            let turn = await bench.ask(origin, conversation: conversation)
            let times = Array(repeating: Bench.nothing, count: (name + words).split(separator: " ").count + 1)
            if conversation == nil {
                await bench.listening()
                await bench.say(name + words, wordTimes: times)
                await bench.settle()
            } else {
                var said = LoopTestFixtures.transcript(words)
                said.origin = name.isEmpty ? .openMicrophone : .wakePhrase
                said.conversation = conversation
                said.wordTimes = times
                await bench.coordinator.handleTranscript(said)
            }
            #expect(await bench.runs(), "\(name)\(words)")
            await bench.end(turn)
        }
    }

    // MARK: Measured when it was heard

    /// What the microphone said of an answer called by name over sound. A deletion for good takes the act in any case.
    @Test("by name over sound, only what is known to be the computer's is set aside", arguments: [
        (MeasuredVoice.silence as MeasuredVoice?, true), (.room, true), (nil, true), (.partly, true), (.mixed, false), (.loudspeaker, false),
    ], [("Enviar", "confirmar", true), ("Send", "confirm", true), ("Excluir permanentemente", "confirmar", false),
        ("Excluir permanentemente", "pode apagar", true), ("Delete permanently", "confirm", false), ("Delete permanently", "yes, delete", true)])
    func measuredByName(_ voice: (measured: MeasuredVoice?, counts: Bool), _ question: (label: String, words: String, areTheWords: Bool)) async {
        let bench = Bench([question.label])
        let turn = await bench.ask()
        bench.playback.play(true)
        await bench.coordinator.handleTranscript(Self.said(question.words, .wakePhrase, measured: voice.measured))
        if voice.counts, question.areTheWords {
            #expect(await bench.runs())
            #expect(await bench.overlay.hints.isEmpty)
        } else {
            await bench.staysAsking()
            // What this Mac said, and is no answer, is not told to anybody.
            #expect(await bench.overlay.hints.count == (voice.measured == .loudspeaker && !question.areTheWords ? 0 : 1))
        }
        await bench.end(turn)
    }

    @Test("words already measured are not measured again, and measuring them approves no more than before")
    func measuredOnce() async {
        // Its times say it is the loudspeaker's: the measure that came with it is the one that counts.
        let bench = Bench()
        let turn = await bench.ask()
        await bench.coordinator.handleTranscript(Self.said("confirmar", .openMicrophone, measured: .room, wordTimes: [1, 2]))
        #expect(await bench.runs())
        await bench.end(turn)
        for words in ["sim", "ok", "yes"] {
            let bench = Bench()
            let turn = await bench.ask()
            await bench.coordinator.handleTranscript(Self.said(words, .openMicrophone, measured: .silence))
            await bench.staysAsking()
            await bench.end(turn)
        }
        // What a video may have asked for is answered by whoever is here: the proof is of the answer, not of the request.
        let video = Bench()
        video.playback.play(true)
        let asked = await video.ask(.openMicrophone, conversation: .playing)
        await video.coordinator.handleTranscript(Self.said("confirmar", .openMicrophone, measured: .partly))
        await video.staysAsking()
        await video.coordinator.handleTranscript(Self.said("confirmar", .openMicrophone, measured: .silence))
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
                    await bench.coordinator.handleTranscript(Self.said(words, origin, measured: unproven))
                    await bench.staysAsking(after: "\(words), \(origin), \(unproven)")
                }
            }
            await bench.coordinator.handleTranscript(Self.said("pode mandar", .openMicrophone, measured: proof))
            #expect(await bench.runs(), "\(proof)")
            await bench.end(turn)
        }
    }

    @Test("what this Mac itself said answers nothing, not even no")
    func theLoudspeakerDoesNotAnswer() async {
        let bench = Bench()
        let turn = await bench.ask()
        for words in ["não", "confirmar", "abre o Safari"] {
            await bench.coordinator.handleTranscript(Self.said(words, .openMicrophone, measured: .loudspeaker))
            await bench.staysAsking()
        }
        await bench.coordinator.handleTranscript(Self.said("não", .openMicrophone, measured: .room))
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
        var late = Self.said("confirmar", .openMicrophone, measured: .room)
        late.conversation = .playing
        await bench.coordinator.handleAnswer(late, to: question)
        // Far longer than a request takes to ask its own.
        try await Task.sleep(for: .milliseconds(400))
        #expect(await bench.coordinator.pendingQuestion == nil)
        #expect(await bench.overlay.confirmationRequests.count == 1)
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
        var said = Self.said(words, .openMicrophone, measured: measured)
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
        var said = Self.said(words, .openMicrophone, measured: measured)
        said.conversation = .playing
        await bench.coordinator.handleTranscript(said)
        #expect(await waitUntil { await !bench.coordinator.hasPendingConfirmation })
        await bench.end(turn)
    }

    private static func said(
        _ words: String, _ origin: RequestOrigin, measured: MeasuredVoice?, wordTimes: [UInt64]? = nil
    ) -> Transcript {
        var said = LoopTestFixtures.transcript(words)
        said.origin = origin
        said.soundWhileSaid = true
        said.measured = measured
        said.wordTimes = wordTimes
        return said
    }

    // MARK: The pill

    @Test("the pill says it can be answered by voice once somebody hears, and takes it back when nobody does")
    func invitation() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await !bench.overlay.invitations.isEmpty })
        #expect(await bench.overlay.invitations.first?.text == SpokenMessages.answerByVoice(saying: Bench.confirm))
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
        #expect(SpokenMessages.answerByVoice(saying: "confirmar", after: "Versailles", preferredLanguages: ["pt-BR"])
            == "Diga “Versailles, confirmar” ou “cancelar”")
        #expect(SpokenMessages.answerByVoice(saying: "confirm", after: "Versailles", preferredLanguages: ["en-US"])
            == "Say “Versailles, confirm” or “cancel”")
        #expect(SpokenMessages.answerWithTheShortcut("Fn+Control", saying: "pode apagar", preferredLanguages: ["pt-BR"])
            == "Segure Fn+Control e diga “pode apagar”")
        #expect(SpokenMessages.answerWithTheShortcut("Fn+Control", saying: "yes, delete", preferredLanguages: ["en-US"])
            == "Hold Fn+Control and say “yes, delete”")
    }

    @Test("a line about an answer set aside says what to do", arguments: AnswerSetAside.allCases)
    func whatToDo(_ reason: AnswerSetAside) {
        for (language, words) in [("pt-BR", "pode apagar"), ("en-US", "yes, delete")] {
            #expect(reason.line(saying: words, name: "Versailles", preferredLanguages: [language]).contains("\(words)”"), "the words are always there")
        }
        #expect(AnswerSetAside.mayBeTheCall.line(saying: "confirmar", name: "Versailles", preferredLanguages: ["pt-BR"])
            == "Silencie a chamada e diga “confirmar”, ou clique")
        #expect(AnswerSetAside.mayBeTheCall.line(saying: "confirm", name: "Versailles", preferredLanguages: ["en-US"])
            == "Mute the call and say “confirm”, or click")
    }
}
