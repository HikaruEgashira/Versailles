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
    private final class Playback: MediaPlaybackProbing, @unchecked Sendable {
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

    private struct Silencer: SoundSilencing {
        let playback: Playback
        func silence(for question: UUID) async -> SoundSilence {
            playback.play(false)
            return .silent
        }
        func giveBack(after question: UUID) async {}
    }

    private struct Bench {
        let time = ManualTimeSource(), playback = Playback(), executor = FakeStepExecutor(), listener = FakeStopListener()
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang), coordinator: SessionCoordinator
        /// Held, the check of who is at the computer waits for it. The same for the measure of a voice.
        let presence = Box<LoopLatch?>(nil), measuring = Box<LoopLatch?>(nil)
        private let observer: FakeObserver, screen: ObservationUpdate

        /// `labels`: the buttons the plan clicks, one after the other. Each asks.
        init(_ labels: [String], silences: Bool = false) {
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
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream(steps.map { .action($0) } + [.control(.done)])) },
                    gate: SafetyStepGate(confirmationTimeout: .seconds(3_600), preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    stopListener: listener, mediaPlayback: playback, soundSilencer: silences ? Silencer(playback: playback) : nil,
                    measureVoice: { [measuring] _, _ in
                        await measuring.value?.enterAndWait()
                        return .room
                    },
                    hostTime: { [time] in Self.nanoseconds(time) },
                    confirmPresent: { [presence] in
                        await presence.value?.enterAndWait()
                        return true
                    }),
                timeSource: time.source)
        }

        /// The clock of the words, which runs with the other one and began long before.
        private static func nanoseconds(_ time: ManualTimeSource) -> UInt64 { 1_000_000_000_000 + UInt64(time.elapsed / .nanoseconds(1)) }
        var now: UInt64 { Self.nanoseconds(time) }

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
        }

        func said(_ words: String, _ origin: RequestOrigin = .openMicrophone, conversation: ConversationSound? = .silence,
                  sound: Bool? = nil, measured: MeasuredVoice? = nil) -> Transcript {
            var said = LoopTestFixtures.transcript(words)
            (said.origin, said.conversation, said.soundWhileSaid, said.measured) = (origin, conversation, sound, measured)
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
        bench.measuring.value = measure
        await bench.listener.hearAnswer("confirmar", wordTimes: [1, 2])
        #expect(await measure.waitUntilEntered())
        await bench.listener.hearAnswer("não")
        await bench.coordinator.resolveConfirmation(id: first, approved: true)
        #expect(await bench.runs(1))
        await bench.asked(2)
        bench.measuring.value = nil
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
        let words = switch mark {
        case .conversation: bench.said("pode apagar")
        case .sound: bench.said("pode apagar", conversation: nil, sound: false)
        case .measured: bench.said("pode apagar", conversation: nil, measured: .silence)
        }
        bench.time.advance(by: .seconds(2))
        await bench.coordinator.handleVoiceEvent(.userSpeechStarted)
        bench.time.advance(by: .milliseconds(200))
        bench.playback.play(true, call: true)
        await bench.isHeard()
        await bench.isQuiet()
        bench.time.advance(by: .milliseconds(700))
        await bench.coordinator.handleTranscript(words)
        await bench.staysAsking("\(mark)")
        // Said again with nothing playing, it counts at once.
        bench.time.advance(by: .seconds(2))
        await bench.coordinator.handleVoiceEvent(.userSpeechStarted)
        bench.time.advance(by: .milliseconds(700))
        await bench.coordinator.handleTranscript(bench.said("pode apagar"))
        #expect(await bench.runs())
        await bench.end(turn)
    }

    /// What the loudspeaker said last is still in the room for a moment. A voice is told apart 300 ms after it begins.
    @Test("an answer begun right after a sound was not said in silence", arguments: [(Duration.milliseconds(500), false), (.milliseconds(900), true)])
    func rightAfterASound(after: Duration, counts: Bool) async {
        let bench = Bench(["Excluir permanentemente"])
        let turn = await bench.ask()
        bench.time.advance(by: .seconds(2))
        bench.playback.play(true)
        await bench.isHeard()
        await bench.isQuiet()
        bench.time.advance(by: after)
        await bench.coordinator.handleVoiceEvent(.userSpeechStarted)
        bench.time.advance(by: .milliseconds(700))
        await bench.coordinator.handleTranscript(bench.said("pode apagar"))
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

    @Test("on a call, the shortcut held answers as a click does only what nobody doubts who asked for")
    func theShortcutOnACall() async throws {
        for (inDoubt, measured, counts) in [(true, nil, false), (true, .partly, false), (true, .room, true), (false, nil, true)] as [(Bool, MeasuredVoice?, Bool)] {
            let bench = Bench(["Enviar"])
            bench.playback.play(true, call: true)
            let turn = await bench.ask(inDoubt ? .openMicrophone : .shortcut, inDoubt: inDoubt)
            let question = try #require(await bench.coordinator.pendingQuestion)
            #expect(await bench.coordinator.beginHeldAnswer(for: question) == question)
            _ = await bench.coordinator.answer(bench.said("pode mandar", .shortcut, conversation: nil, measured: measured), to: question)
            let comment = "doubt=\(inDoubt) measured=\(String(describing: measured))"
            if counts { #expect(await bench.runs(), "\(comment)") } else {
                await bench.staysAsking(comment)
                #expect(await bench.overlay.hints == [AnswerSetAside.mayBeTheCall.line(
                    saying: SpokenMessages.isPortuguese() ? "confirmar" : "confirm", name: "Versailles")])
            }
            await bench.end(turn)
        }
    }

    /// The app takes the sound away for such a question: what is said with the shortcut held after that is of the room.
    @Test("over music, a request in doubt is answered with the shortcut held as soon as the sound is gone")
    func theShortcutOverMusic() async throws {
        let bench = Bench(["Enviar"], silences: true)
        bench.playback.play(true)
        let turn = await bench.ask(.openMicrophone, inDoubt: true)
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
