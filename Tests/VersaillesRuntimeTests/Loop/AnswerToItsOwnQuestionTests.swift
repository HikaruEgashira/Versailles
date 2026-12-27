import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// An answer by voice is weighed for a moment. Meanwhile its question may be over, another may be on the screen, and sound may have come
/// and gone.
@Suite("An answer by voice: its own question, its whole length, its time", .timeLimit(.minutes(5)))
struct AnswerToItsOwnQuestionTests {
    final class Playback: MediaPlaybackProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var sound: Bool? = false, call: Bool? = false, heard = 0, asked = 0
        func play(_ sound: Bool?, call: Bool? = false) { lock.withLock { (self.sound, self.call) = (sound, call) } }
        /// How many looks found sound.
        var timesHeard: Int { lock.withLock { heard } }
        var timesAsked: Int { lock.withLock { asked } }
        func isAudioPlaying() async -> Bool? { lock.withLock { sound } }
        func isAnySoundPlaying() async -> Bool? {
            lock.withLock {
                asked += 1
                if sound != false { heard += 1 }
                return sound
            }
        }
        func isInACall() async -> Bool? { lock.withLock { call } }
    }

    struct Silencer: SoundSilencing {
        let playback: Playback
        /// Held, the volume takes until it opens to go down.
        let isSlow: Box<LoopLatch?>
        func silence(for question: UUID) async -> SoundSilence {
            await isSlow.value?.enterAndWait()
            playback.play(false)
            return .silent
        }
        func giveBack(after question: UUID) async {}
    }

    struct Bench {
        let time: ManualTimeSource, playback = Playback(), executor: FakeStepExecutor, listener: FakeStopListener
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang), coordinator: SessionCoordinator
        /// Held, the check of who is at the computer waits for it. The same for the measure of a voice.
        let presence = Box<LoopLatch?>(nil), measuring = Box<LoopLatch?>(nil), silencing = Box<LoopLatch?>(nil), voice = FakeVoiceIO()
        /// What every microphone heard, and what was typed.
        let onTheirWay = WordsOnTheirWay()
        /// What the microphone makes of any words.
        let measure = Box<MeasuredVoice?>(.room)
        /// What was asked for, in the words that got there.
        let router: FakeTurnRouter
        /// What the session says of itself.
        let notes = Box<[String]>([])
        private let observer: FakeObserver, screen: ObservationUpdate

        /// `labels`: the buttons the plan clicks, one after the other. Each asks.
        /// `running`: held, a step runs until it opens.
        init(_ labels: [String], silences: Bool = false, running: LoopLatch? = nil) {
            executor = running.map { latch in
                FakeStepExecutor { step in
                    await latch.enterAndWait()
                    return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                }
            } ?? FakeStepExecutor()
            let time = ManualTimeSource()
            (self.time, listener) = (time, FakeStopListener(now: time.source.now, onTheirWay: onTheirWay))
            let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
            let buttons = labels.enumerated().map { index, label in
                ScreenElement(id: ElementID(rawValue: "b\(index)"), role: .button, rawRole: "AXButton", title: label,
                              frame: Rect(x: 0, y: Double(index) * 40, width: 90, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
            }
            let steps = buttons.map { LoopTestFixtures.step(.click(target: .element($0.id), button: .left, count: 1), origin: .planner) }
            let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: buttons, capturedAt: Date(timeIntervalSince1970: 1_000))
            let read = ObservationUpdate(snapshot: snapshot, generation: 1, metadata: ObservationMetadata(
                focusedApp: app, elementOwners: Dictionary(uniqueKeysWithValues: buttons.map { ($0.id, app) }), containsScreenReadText: true))
            (screen, observer) = (read, FakeObserver(snapshot: snapshot, reobserveHandler: { _, _ in read }))
            router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream(steps.map { .action($0) } + [.control(.done)])) }
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: router,
                    gate: SafetyStepGate(confirmationTimeout: .seconds(3_600), preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: executor, observer: observer, voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    diagnostics: { [notes, time] line in notes.update { $0.append("\(time.elapsed) \(line)") } },
                    stopListener: listener, mediaPlayback: playback, soundSilencer: silences ? Silencer(playback: playback, isSlow: silencing) : nil,
                    measureVoice: { [measuring, measure] _, _ in
                        await measuring.value?.enterAndWait()
                        return measure.value
                    },
                    hostTime: { [time] in time.host },
                    confirmPresent: { [presence] in
                        await presence.value?.enterAndWait()
                        return true
                    },
                    onTheirWay: onTheirWay),
                timeSource: time.source)
        }

        var now: UInt64 { time.host }

        func ask(_ origin: RequestOrigin = .shortcut, inDoubt: Bool = false) async -> Task<Void, Never> {
            await observer.setObservation(screen)
            var said = LoopTestFixtures.transcript("resolve as minhas mensagens")
            said.origin = origin
            (said.soundWhileSaid, said.measured, said.isJudgedRequest) = (inDoubt, inDoubt ? .partly : nil, inDoubt)
            let request = said
            let turn = Task { await coordinator.runTurn(transcript: request) }
            await asked(1)
            return turn
        }

        func asked(_ count: Int) async {
            #expect(await waitUntil { await overlay.confirmationRequests.count >= count }, "question \(count)")
            #expect(await waitUntil { await coordinator.pendingQuestion == overlay.confirmationRequests.last?.id })
            // Nobody answers sooner than this.
            time.advance(by: .milliseconds(500))
        }

        func said(_ words: String, _ origin: RequestOrigin = .openMicrophone, conversation: ConversationSound? = .silence,
                  sound: Bool? = nil, measured: MeasuredVoice? = nil) -> Transcript {
            var said = LoopTestFixtures.transcript(words)
            (said.origin, said.conversation, said.soundWhileSaid, said.measured, said.heardSince) = (origin, conversation, sound, measured, now)
            return said
        }

        /// The watch over the sound found it playing.
        func isHeard() async {
            let before = playback.timesHeard
            #expect(await waitUntil { playback.timesHeard > before + 1 })
        }

        /// The sound is over, and the look that found it last is too.
        func isQuiet() async {
            playback.play(false)
            let before = playback.timesAsked
            #expect(await waitUntil { playback.timesAsked > before + 1 })
        }

        func runs(_ count: Int = 1) async -> Bool { await waitUntil { await executor.executedSteps.count == count } }

        /// Far longer than an accepted answer takes to run its step.
        func staysAsking(steps: Int = 0, _ comment: String = "") async {
            try? await Task.sleep(for: .milliseconds(250))
            #expect(await executor.executedSteps.count == steps, "\(comment)")
            #expect(await coordinator.state == .awaitingConfirmation, "\(comment)")
        }

        func end(_ turn: Task<Void, Never>) async {
            await coordinator.stop()
            await turn.value
        }
    }

    // MARK: Its own question

    @Test("an answer that was still being weighed when its question was clicked says nothing to the next one",
          arguments: [RequestOrigin.openMicrophone, .wakePhrase, .shortcut])
    func theNextQuestion(origin: RequestOrigin) async throws {
        let bench = Bench(["Enviar", "Excluir"])
        let turn = await bench.ask()
        let first = try #require(await bench.coordinator.pendingQuestion)
        if origin == .shortcut { #expect(await bench.coordinator.beginHeldAnswer(for: first) == first) }
        let check = LoopLatch()
        bench.presence.value = check
        let answer = bench.said("confirmar", origin)
        let late = Task {
            if origin == .shortcut { _ = await bench.coordinator.answer(answer, to: first) } else { await bench.coordinator.handleTranscript(answer) }
        }
        #expect(await check.waitUntilEntered())
        // Only the answer waits: each step asks who is at the computer too.
        bench.presence.value = nil
        await bench.coordinator.resolveConfirmation(id: first, approved: true)
        #expect(await bench.runs(1))
        await bench.asked(2)
        await check.open()
        await late.value
        await bench.staysAsking(steps: 1, "\(origin)")
        // Its own answer does.
        await bench.coordinator.handleTranscript(bench.said("confirmar"))
        #expect(await bench.runs(2))
        await bench.end(turn)
    }

    /// Read again, or by a slower recognizer, the words come when the next question is already on the screen.
    @Test("an answer that began under the question before says nothing to this one, however late it comes",
          arguments: [RequestOrigin.openMicrophone, .wakePhrase, .shortcut])
    func begunBeforeTheQuestion(origin: RequestOrigin) async throws {
        let bench = Bench(["Enviar", "Excluir"])
        let turn = await bench.ask()
        let first = try #require(await bench.coordinator.pendingQuestion)
        bench.time.advance(by: .seconds(2))
        let began = bench.now
        bench.time.advance(by: .milliseconds(600))
        var late = bench.said("confirmar", origin)
        late.wordTimes = [began, bench.now]
        await bench.coordinator.resolveConfirmation(id: first, approved: true)
        #expect(await bench.runs(1))
        await bench.asked(2)
        bench.time.advance(by: .milliseconds(300))
        await bench.coordinator.runTurn(transcript: late)
        await bench.staysAsking(steps: 1, "\(origin)")
        // Said to this one, it counts, also when the pause before it is in the time of its word.
        bench.time.advance(by: .seconds(2))
        var next = bench.said("confirmar", origin)
        next.voiceSince = bench.now
        bench.time.advance(by: .milliseconds(400))
        next.wordTimes = [began, bench.now]
        await bench.coordinator.runTurn(transcript: next)
        #expect(await bench.runs(2))
        await bench.end(turn)
    }

    @Test("an answer whose question is gone is no request either")
    func noQuestionLeft() async throws {
        let bench = Bench(["Enviar"])
        let turn = await bench.ask()
        let question = try #require(await bench.coordinator.pendingQuestion), check = LoopLatch()
        bench.presence.value = check
        let answer = bench.said("confirmar")
        let late = Task { await bench.coordinator.handleTranscript(answer) }
        #expect(await check.waitUntilEntered())
        bench.presence.value = nil
        await bench.coordinator.resolveConfirmation(id: question, approved: true)
        #expect(await bench.runs())
        #expect(await waitUntil { await bench.coordinator.pendingQuestion == nil })
        await check.open()
        await late.value
        try? await Task.sleep(for: .milliseconds(250))
        #expect(await bench.overlay.confirmationRequests.count == 1)
        #expect(await bench.coordinator.pendingQuestion == nil)
        await bench.end(turn)
    }

    /// The microphone of the answers goes on from one question to the next, and what it heard may still wait its turn.
    @Test("nor does a no said to the question before refuse this one")
    func aNoThatWaitedItsTurn() async throws {
        let bench = Bench(["Enviar", "Excluir"])
        let turn = await bench.ask(.wakePhrase)
        let first = try #require(await bench.coordinator.pendingQuestion), measure = LoopLatch()
        #expect(await waitUntil {
            bench.time.advance(by: .milliseconds(50))
            return await bench.listener.isOpen
        })
        bench.playback.play(true)
        await bench.isHeard()
        bench.time.advance(by: .milliseconds(100))
        bench.measuring.value = measure
        await bench.listener.hearAnswer("confirmar", wordTimes: [1, 2])
        #expect(await measure.waitUntilEntered())
        await bench.coordinator.resolveConfirmation(id: first, approved: true)
        #expect(await bench.runs(1))
        await bench.asked(2)
        bench.measuring.value = nil
        await bench.listener.hearAnswer("não", to: first)
        await measure.open()
        await bench.staysAsking(steps: 1)
        await bench.listener.hearAnswer("confirmar", wordTimes: [1, 2])
        #expect(await bench.runs(2))
        await bench.end(turn)
    }

    // MARK: Its whole length

    enum Mark: CaseIterable { case conversation, sound, measured }

    @Test("a call that came and went during an answer is not silence, whatever the words bring written", arguments: Mark.allCases)
    func aCallInTheMiddle(mark: Mark) async {
        let bench = Bench(["Excluir permanentemente"])
        let turn = await bench.ask()
        var words = switch mark {
        case .conversation: bench.said("pode apagar")
        case .sound: bench.said("pode apagar", conversation: nil, sound: false)
        case .measured: bench.said("pode apagar", conversation: nil, measured: .silence)
        }
        bench.time.advance(by: .seconds(2))
        words.heardSince = bench.now
        bench.time.advance(by: .milliseconds(200))
        bench.playback.play(true, call: true)
        await bench.isHeard()
        await bench.isQuiet()
        bench.time.advance(by: .milliseconds(700))
        await bench.coordinator.handleTranscript(words)
        await bench.staysAsking("\(mark)")
        // Said again with nothing playing, it counts at once.
        bench.time.advance(by: .seconds(2))
        var again = bench.said("pode apagar")
        again.heardSince = bench.now
        bench.time.advance(by: .milliseconds(700))
        await bench.coordinator.handleTranscript(again)
        #expect(await bench.runs())
        await bench.end(turn)
    }

    /// When a word began is known to within `StopOnlyListener.wordStartError`: a sound that ended that close to it may have been in it.
    @Test("an answer begun right after a sound was not said in silence", arguments: [(Duration.milliseconds(300), false), (.milliseconds(350), true)])
    func rightAfterASound(after: Duration, counts: Bool) async {
        let bench = Bench(["Excluir permanentemente"])
        let turn = await bench.ask()
        bench.time.advance(by: .seconds(2))
        bench.playback.play(true)
        await bench.isHeard()
        await bench.isQuiet()
        bench.time.advance(by: after)
        var words = bench.said("pode apagar")
        words.heardSince = bench.now
        bench.time.advance(by: .milliseconds(700))
        await bench.coordinator.handleTranscript(words)
        if counts { #expect(await bench.runs()) } else { await bench.staysAsking() }
        await bench.end(turn)
    }

    // MARK: Its time

    enum Way: CaseIterable { case conversation, shortcut, listener, click }

    /// `jump` lets the time pass and wakes nobody, as on a busy computer: the timer of the question did not run yet.
    @Test("a question whose time is over approves nothing, though its timer did not run yet", arguments: Way.allCases)
    func tooLate(way: Way) async throws {
        for (late, counts) in [(Duration.seconds(16), false), (.seconds(14), true)] {
            let bench = Bench(["Enviar"])
            let turn = await bench.ask(way == .listener ? .wakePhrase : .shortcut)
            let question = try #require(await bench.coordinator.pendingQuestion)
            if way == .shortcut { #expect(await bench.coordinator.beginHeldAnswer(for: question) == question) }
            if way == .listener {
                #expect(await waitUntil {
                    bench.time.advance(by: .milliseconds(10))
                    return await bench.listener.isOpen
                })
            }
            bench.time.jump(by: late - bench.time.elapsed)
            switch way {
            case .conversation: await bench.coordinator.handleTranscript(bench.said("confirmar"))
            case .shortcut: _ = await bench.coordinator.answer(bench.said("confirmar", .shortcut, conversation: nil), to: question)
            case .listener: await bench.listener.hearAnswer("confirmar")
            case .click: await bench.coordinator.resolveConfirmation(id: question, approved: true)
            }
            if counts { #expect(await bench.runs(), "\(way)") } else {
                #expect(await waitUntil { await bench.coordinator.questionExpired(question) }, "\(way)")
                #expect(await bench.executor.executedSteps.isEmpty, "\(way)")
            }
            await bench.end(turn)
        }
    }

    @Test("nor does an answer that does not count give it more time then")
    func noMoreTimeForWhatIsOver() async throws {
        let bench = Bench(["Enviar"])
        let turn = await bench.ask()
        let question = try #require(await bench.coordinator.pendingQuestion)
        bench.time.jump(by: .seconds(16))
        await bench.coordinator.handleTranscript(bench.said("sim"))
        #expect(await waitUntil { await bench.coordinator.questionExpired(question) })
        #expect(await bench.overlay.moreTime.isEmpty)
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    // MARK: The shortcut held

    @Test("on a call, the shortcut held answers only with a voice measured to be in the room, whoever asked", arguments: [true, false])
    func theShortcutOnACall(inDoubt: Bool) async throws {
        for (measured, counts) in [(nil, false), (.partly, false), (.mixed, false), (.silence, false), (.room, true)] as [(MeasuredVoice?, Bool)] {
            let bench = Bench(["Enviar"])
            bench.playback.play(true, call: true)
            let turn = await bench.ask(inDoubt ? .openMicrophone : .shortcut, inDoubt: inDoubt)
            let question = try #require(await bench.coordinator.pendingQuestion)
            #expect(await bench.coordinator.beginHeldAnswer(for: question) == question)
            _ = await bench.coordinator.answer(bench.said("pode mandar", .shortcut, conversation: nil, measured: measured), to: question)
            let comment = "measured=\(String(describing: measured))"
            if counts { #expect(await bench.runs(), "\(comment)") } else {
                await bench.staysAsking(comment)
                #expect(await bench.overlay.hints == [AnswerSetAside.mayBeTheCall.line(saying: SpokenMessages.isPortuguese() ? "sim" : "yes")])
            }
            await bench.end(turn)
        }
    }

    /// The app takes the sound away for every question: what is said after that, by the shortcut too, is of the room.
    @Test("over music, a question is answered with the shortcut held as soon as the sound is gone", arguments: [true, false])
    func theShortcutOverMusic(inDoubt: Bool) async throws {
        let bench = Bench(["Enviar"], silences: true)
        bench.playback.play(true)
        let turn = await bench.ask(inDoubt ? .openMicrophone : .shortcut, inDoubt: inDoubt)
        let question = try #require(await bench.coordinator.pendingQuestion)
        #expect(await waitUntil { await bench.playback.isAnySoundPlaying() == false })
        await bench.isQuiet()
        bench.time.advance(by: .milliseconds(900))
        #expect(await bench.coordinator.beginHeldAnswer(for: question) == question)
        bench.time.advance(by: .milliseconds(1_200))
        _ = await bench.coordinator.answer(bench.said("pode mandar", .shortcut, conversation: nil), to: question)
        #expect(await bench.runs())
        await bench.end(turn)
    }
}
