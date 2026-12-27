import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A yes is a stretch of speech, and all that is asked of it is asked of that stretch: that it began after the question was on the screen,
/// that nothing this computer played was in it, and that nobody refused from its beginning until it counts.
@Suite("One stretch of speech: every yes, however it comes", .timeLimit(.minutes(5)))
struct OneStretchOfSpeechTests {
    private typealias Bench = AnswerToItsOwnQuestionTests.Bench

    /// Where the words come from.
    enum Way: String, CaseIterable { case openMicrophone, byName, shortcut, heldAnswer, listener }
    /// How it is known when they began.
    enum Start: String, CaseIterable {
        case words, microphone, press, nobodyKnows
        /// The shortcut is known by when it went down, even with nothing else, but for a turn whose panel is gone.
        static func known(to way: Way) -> [Start] {
            switch way {
            case .openMicrophone, .byName, .listener: [.words, .microphone, .nobodyKnows]
            case .shortcut: allCases
            case .heldAnswer: [.words, .microphone, .press]
            }
        }
    }
    enum Sound: String, CaseIterable { case none, before, during }
    /// When somebody refused: before the yes began, while it was said, or while it was being weighed.
    enum When: String, CaseIterable { case before, during, after }
    enum Refusal: Equatable, CustomStringConvertible {
        case none, no(When), hesitation(When)
        static let all = [none] + When.allCases.flatMap { [no($0), hesitation($0)] }
        var when: When? { switch self { case .none: nil; case let .no(when), let .hesitation(when): when } }
        /// "Não, acho que era outro" is no answer, but no yes said with it is sure.
        var words: String { if case .hesitation = self { "não, acho que era outro" } else { "não" } }
        var description: String { when.map { "\(words) \($0)" } ?? "nobody refuses" }
    }
    enum Outcome: Equatable { case approved, asksAgain(AnswerSetAside), refused }

    struct Row: CustomStringConvertible {
        var way: Way, start: Start, sound: Sound
        var description: String { "\(way.rawValue), start by \(start.rawValue), sound \(sound.rawValue)" }
        static let all = Way.allCases.flatMap { way in
            Start.known(to: way).flatMap { start in Sound.allCases.map { Row(way: way, start: start, sound: $0) } }
        }
    }

    /// What becomes of "pode apagar", to a question about deleting for good that the person asked for.
    static func expected(_ row: Row, _ refusal: Refusal) -> Outcome {
        if case .no = refusal { return .refused }
        if row.start == .nobodyKnows { return .asksAgain(.unknownStart) }
        if refusal != .none { return .asksAgain(.heardMore) }
        // Neither the name nor a hand on the keys says that the voice is not this computer's.
        return row.sound == .during ? .asksAgain(.saidOverSound) : .approved
    }

    @Test("a yes to what cannot be taken back, by where it comes from, how its beginning is known, and the sound", arguments: Row.all)
    func theTable(row: Row) async throws {
        for refusal in Refusal.all {
            // With no sound to measure, the listener weighs nothing: it answers in the same breath.
            if row.way == .listener, row.sound != .during || row.start != .words, refusal.when == .after { continue }
            #expect(try await Self.outcome(of: "pode apagar", to: "Excluir permanentemente", row, refusal) == Self.expected(row, refusal), "\(refusal)")
        }
    }

    /// What can be undone is no less somebody's to approve.
    @Test("a yes to any question needs its beginning known", arguments: [Way.openMicrophone, .byName, .shortcut, .listener], Sound.allCases)
    func nobodyKnowsWhen(way: Way, sound: Sound) async throws {
        let outcome = try await Self.outcome(of: "confirmar", to: "Enviar", Row(way: way, start: .nobodyKnows, sound: sound), .none)
        #expect(outcome == .asksAgain(.unknownStart))
    }

    /// The question before was clicked while the yes to it was said.
    @Test("a yes that began before the question answers another, however its beginning is known", arguments: Way.allCases)
    func beganBeforeTheQuestion(way: Way) async throws {
        for start in Start.known(to: way) where start != .nobodyKnows && !(way == .heldAnswer && start == .press) {
            let bench = Bench(["Enviar", "Excluir permanentemente"])
            let turn = await bench.ask(way == .listener ? .wakePhrase : .shortcut)
            let first = try #require(await bench.coordinator.pendingQuestion)
            bench.time.advance(by: .seconds(2))
            let yes = try await Self.begin("pode apagar", way, start, in: bench)
            bench.time.advance(by: .milliseconds(500))
            await bench.coordinator.resolveConfirmation(id: first, approved: true)
            #expect(await bench.runs(1))
            await bench.asked(2)
            if way == .heldAnswer {
                let second = try #require(await bench.coordinator.pendingQuestion)
                #expect(await bench.coordinator.beginHeldAnswer(for: second) == second)
            }
            bench.time.advance(by: .milliseconds(200))
            if way == .listener { #expect(await waitUntil { await bench.listener.expected?.id == bench.coordinator.pendingQuestion }) }
            await yes.deliver()
            #expect(await waitUntil { await bench.overlay.hints == [Self.line(.saidBeforeTheQuestion)] }, "\(start)")
            #expect(await bench.executor.executedSteps.count == 1, "\(start)")
            await bench.end(turn)
        }
    }

    @Test("what is typed is said as it arrives, whatever plays")
    func typed() async throws {
        let bench = Bench(["Excluir permanentemente"])
        let turn = await bench.ask()
        bench.playback.play(true)
        await bench.coordinator.runTurn(transcript: bench.said("pode apagar", .typed, conversation: nil))
        #expect(await bench.runs())
        await bench.end(turn)
    }

    // MARK: A refusal waits for nothing

    enum Reader: CaseIterable { case session, listener, anotherReader }

    /// The one reader of a microphone is busy with the yes, and the "não" is behind it.
    @Test("a no said while a yes is weighed wins at once, whoever reads the microphone", arguments: Reader.allCases, ["não", "cancela", "pare"])
    func theNoBehindTheYes(reader: Reader, words: String) async throws {
        let bench = Bench(["Excluir permanentemente"]), weighing = LoopLatch()
        if reader == .session { await bench.coordinator.start() }
        let turn = await bench.ask(.wakePhrase)
        if reader == .listener { await Self.opens(bench) }
        bench.time.advance(by: .seconds(1))
        bench.playback.play(true)
        await bench.isHeard()
        bench.measuring.value = weighing
        func said(_ words: String) -> Transcript {
            var said = bench.said(words, conversation: nil)
            said.wordTimes = [bench.now, bench.now]
            bench.time.advance(by: .milliseconds(500))
            return said
        }
        let yes = said("pode apagar"), no = said(words)
        var other: Task<Void, Never>?
        switch reader {
        case .session:
            await bench.voice.emit(.transcript(yes))
            #expect(await weighing.waitUntilEntered())
            await bench.voice.emit(.transcript(no))
        case .listener:
            await bench.listener.hearAnswer(yes.text, isByName: false, wordTimes: yes.wordTimes)
            #expect(await weighing.waitUntilEntered())
            if words == "pare" { await bench.listener.hearStop() } else { await bench.listener.hearAnswer(no.text, isByName: false) }
        case .anotherReader:
            let (events, line) = AsyncStream<VoiceEvent>.makeStream(), coordinator = bench.coordinator
            other = Task {
                for await event in events.telling(bench.onTheirWay, { await coordinator.heard($0) }) { await coordinator.handleVoiceEvent(event) }
            }
            line.yield(.transcript(yes))
            #expect(await weighing.waitUntilEntered())
            line.yield(.transcript(no))
            line.finish()
        }
        #expect(await waitUntil { await bench.coordinator.pendingQuestion == nil }, "with the yes still being weighed")
        await weighing.open()
        await other?.value
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("what this Mac itself said refuses nothing, and words first written as a no may be none")
    func aRefusalTakenBack() async throws {
        for isTheLoudspeaker in [true, false] {
            let bench = Bench(["Excluir permanentemente"])
            let turn = await bench.ask()
            bench.time.advance(by: .seconds(1))
            let yes = try await Self.begin("pode apagar", .openMicrophone, .words, in: bench)
            bench.time.advance(by: .milliseconds(500))
            var no = bench.said("não", conversation: nil)
            no.isFinal = false
            await bench.coordinator.heard(no)
            no.isFinal = true
            if isTheLoudspeaker { no.measured = .loudspeaker } else { no.text = "novembro" }
            await bench.coordinator.heard(no)
            await yes.deliver()
            #expect(await bench.runs(), "\(isTheLoudspeaker)")
            await bench.end(turn)
        }
    }

    /// Each refusal stands until its own words are read as something else.
    @Test("what is said after a no takes back nothing of it", arguments: [true, false])
    func anotherTakesBackNothing(isByTheListener: Bool) async throws {
        let bench = Bench(["Excluir permanentemente"])
        let turn = await bench.ask(.wakePhrase)
        let question = try #require(await bench.coordinator.pendingQuestion)
        if isByTheListener { await Self.opens(bench) }
        bench.time.advance(by: .seconds(1))
        let yes = try await Self.begin("pode apagar", isByTheListener ? .listener : .openMicrophone, .words, in: bench)
        bench.time.advance(by: .milliseconds(500))
        if isByTheListener {
            await bench.listener.hearAnswer("não, acho que era outro", isByName: true)
            await bench.listener.hearAnswer("o de ontem", isByName: true)
        } else {
            await bench.coordinator.heard(bench.said("não, acho que era outro", conversation: nil))
            var next = bench.said("para", conversation: nil)
            next.isFinal = false
            await bench.coordinator.heard(next)
            next.text = "parabéns"
            next.isFinal = true
            await bench.coordinator.heard(next)
        }
        let answering = Task { await yes.deliver() }
        #expect(await waitUntil {
            Self.passesWhileItWaits(bench)
            return await bench.overlay.hints == [Self.line(.heardMore)]
        })
        await answering.value
        #expect(await bench.coordinator.isUnanswered(question))
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    // MARK: A refusal still on its way

    /// Who says "não" while the yes is about to count. Each microphone has a recognizer of its own, and what is typed has none.
    enum NoFrom: String, CaseIterable { case listener, openMicrophone, byName, shortcut, typed }

    /// "Não", written by who heard it, which gets to the session only once `latch` opens.
    private static func holdANo(_ words: String = "não", from who: NoFrom, in bench: Bench, until latch: LoopLatch) async {
        let coordinator = bench.coordinator
        func said(_ origin: RequestOrigin) -> Transcript { bench.said(words, origin, conversation: nil) }
        switch who {
        case .listener:
            await bench.listener.holdWhatIsHeard(until: latch)
            await bench.listener.hearAnswer(words, isByName: true)
        case .typed:
            let no = said(.typed)
            coordinator.isComing(no)
            Task {
                await latch.enterAndWait()
                await coordinator.runTurn(transcript: no)
            }
        case .openMicrophone, .byName, .shortcut:
            // As the microphone of a request hands it over, and whoever reads that one.
            let no = said(who == .openMicrophone ? .openMicrophone : who == .byName ? .wakePhrase : .shortcut)
            let (events, line) = AsyncStream<VoiceEvent>.makeStream()
            bench.onTheirWay.came(no)
            line.yield(.transcript(no))
            line.finish()
            let told = events.telling(bench.onTheirWay) {
                await latch.enterAndWait()
                await coordinator.heard($0)
            }
            Task { for await event in told { await coordinator.handleVoiceEvent(event) } }
        }
    }

    /// The yes began first, and all that is asked of it is right: only the "não" that was heard, and that nobody read yet, is against it.
    private static func yesAgainstAHeldNo(_ words: String, _ way: Way?, _ who: NoFrom, until latch: LoopLatch) async throws
        -> (bench: Bench, turn: Task<Void, Never>, question: UUID, yes: Task<Void, Never>) {
        let bench = Bench(["Excluir permanentemente"])
        let turn = await bench.ask(way == .listener || who == .listener ? .wakePhrase : .shortcut)
        let question = try #require(await bench.coordinator.pendingQuestion)
        if way == .listener || who == .listener { await opens(bench) }
        bench.time.advance(by: .seconds(1))
        let coordinator = bench.coordinator, yes: Said
        // The shortcut that goes down over the question closes the other microphone: what that one had heard came before.
        if way == .heldAnswer, who == .listener { await holdANo(words, from: who, in: bench, until: latch) }
        if let way {
            yes = try await begin("pode apagar", way, .words, in: bench)
        } else {
            yes = Said { await coordinator.runTurn(transcript: bench.said("pode apagar", .typed, conversation: nil)) }
        }
        bench.time.advance(by: .milliseconds(500))
        if way != .heldAnswer || who != .listener {
            await holdANo(words, from: who, in: bench, until: latch)
        }
        return (bench, turn, question, Task { await yes.deliver() })
    }

    /// By every way to say yes, typed too (nil), over every way to say no. The microphone of the answer gives both of its own in their
    /// order: `theNoBehindTheYes`.
    static let everyPair = (Way.allCases.map(Optional.some) + [nil]).flatMap { way in NoFrom.allCases.map { (way, $0) } }
        .filter { $0.0 != .listener || $0.1 != .listener }

    @Test("a no that was heard and is still on its way wins over a yes that began before it, whoever heard each", arguments: everyPair.filter { $0.0 != .heldAnswer || $0.1 != .listener })
    func aNoOnItsWay(way: Way?, who: NoFrom) async throws {
        let latch = LoopLatch()
        let (bench, turn, question, yes) = try await Self.yesAgainstAHeldNo("não", way, who, until: latch)
        #expect(await waitUntil { let isOver = await !bench.coordinator.isUnanswered(question); return isOver || bench.onTheirWay.waitersForTesting > 0 })
        #expect(await bench.coordinator.isUnanswered(question), "nothing is decided with words still to be read")
        await latch.open()
        await yes.value
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await !bench.coordinator.isUnanswered(question))
        await bench.end(turn)
    }

    @Test("words nobody reads in time approve nothing: it asks again, and the next yes counts by itself", arguments: everyPair)
    func wordsThatGetLost(way: Way?, who: NoFrom) async throws {
        let latch = LoopLatch()
        let (bench, turn, question, yes) = try await Self.yesAgainstAHeldNo("não", way, who, until: latch)
        #expect(await waitUntil { let isOver = await !bench.coordinator.isUnanswered(question); return isOver || bench.onTheirWay.waitersForTesting > 0 })
        #expect(await waitUntil {
            bench.time.advance(by: .milliseconds(100))
            let isOver = await !bench.coordinator.isUnanswered(question), isTold = await !bench.overlay.hints.isEmpty
            return isOver || isTold
        })
        await yes.value
        #expect(await bench.overlay.hints == [Self.line(.heardMore)])
        try #require(await bench.coordinator.isUnanswered(question))
        #expect(await bench.executor.executedSteps.isEmpty)
        if way == .heldAnswer { await bench.coordinator.endHeldAnswer() }
        bench.time.advance(by: .seconds(1))
        await bench.coordinator.handleTranscript(bench.said("pode apagar"))
        #expect(await bench.runs())
        await latch.open()
        await bench.end(turn)
    }

    @Test("a stop on its way wins too, and other words only make the yes wait for them", arguments: ["pare", "que horas são"])
    func aStopOnItsWay(words: String) async throws {
        let latch = LoopLatch(), bench = Bench(["Excluir permanentemente"])
        let turn = await bench.ask(.wakePhrase)
        let question = try #require(await bench.coordinator.pendingQuestion)
        await Self.opens(bench)
        bench.time.advance(by: .seconds(1))
        let yes = try await Self.begin("pode apagar", .openMicrophone, .words, in: bench)
        bench.time.advance(by: .milliseconds(500))
        await bench.listener.holdWhatIsHeard(until: latch)
        if words == "pare" { await bench.listener.hearStop() } else { await bench.listener.hearAnswer(words, isByName: false) }
        let answering = Task { await yes.deliver() }
        #expect(await waitUntil { let isOver = await !bench.coordinator.isUnanswered(question); return isOver || bench.onTheirWay.waitersForTesting > 0 })
        #expect(await bench.coordinator.isUnanswered(question))
        await latch.open()
        await answering.value
        await turn.value
        #expect(await bench.executor.executedSteps.count == (words == "pare" ? 0 : 1))
        await bench.end(turn)
    }

    // MARK: Words that come when their question is over

    /// How the question ended with the words still on their way.
    enum End: String, CaseIterable { case refused, declined, approved, stopped }
    /// Every way in which words get to the session with no question named: `answer(_:to:)` and the stop-only microphone name theirs.
    static let waysIn: [(way: Way?, start: Start)] = [Way.openMicrophone, .byName, .shortcut].flatMap { way in Start.known(to: way).map { (way, $0) } } + [(nil, .words)]

    /// `words`, begun with the question on the screen, or sent when they are typed.
    private static func sayUnderTheQuestion(_ words: String, _ way: Way?, _ start: Start, in bench: Bench) async throws -> Said {
        if let way { return try await begin(words, way, start, in: bench) }
        let typed = bench.said(words, .typed, conversation: nil), coordinator = bench.coordinator
        coordinator.isComing(typed)
        return Said { await coordinator.runTurn(transcript: typed) }
    }

    /// The question is over, and the turn that asked it too, before the words of `said` get there.
    private static func endTheQuestion(_ end: End, _ turn: Task<Void, Never>, in bench: Bench) async throws {
        let question = try #require(await bench.coordinator.pendingQuestion)
        switch end {
        case .refused: await bench.coordinator.heard(bench.said("não", conversation: nil))
        case .declined: await bench.coordinator.resolveConfirmation(id: question, approved: false)
        case .approved: await bench.coordinator.resolveConfirmation(id: question, approved: true)
        case .stopped: await bench.coordinator.interrupt(source: .voice)
        }
        await turn.value
        #expect(await waitUntil { await bench.coordinator.pendingQuestion == nil })
    }

    /// What was asked for after `said` got there, besides the first request. A new request asks its own question, which nobody answers.
    private static func asksFor(_ said: Said, in bench: Bench) async -> [String] {
        let isOver = Box(false)
        let delivery = Task {
            await said.deliver()
            isOver.value = true
        }
        #expect(await waitUntil {
            let asked = await bench.overlay.confirmationRequests.count, isResting = await !bench.coordinator.hasTurn
            return asked > 1 || isOver.value && isResting
        })
        let asked = await bench.router.routedTranscripts.dropFirst().map(\.text)
        await bench.coordinator.stop()
        await delivery.value
        return asked
    }

    @Test("an answer that comes when its question is over is no request, however it is said and however the question ended", arguments: waysIn, End.allCases)
    func theQuestionIsOver(said: (way: Way?, start: Start), end: End) async throws {
        for words in ["pode apagar", "sim", "Pode apagar, por favor."] {
            let bench = Bench(["Excluir permanentemente"]), turn = await bench.ask()
            bench.time.advance(by: .seconds(1))
            let yes = try await Self.sayUnderTheQuestion(words, said.way, said.start, in: bench)
            bench.time.advance(by: .milliseconds(500))
            try await Self.endTheQuestion(end, turn, in: bench)
            bench.time.advance(by: .milliseconds(300))
            #expect(await Self.asksFor(yes, in: bench) == [], "\(words)")
            #expect(await bench.overlay.confirmationRequests.count == 1, "\(words): nobody is asked again")
            #expect(await bench.executor.executedSteps.count == (end == .approved ? 1 : 0), "\(words)")
        }
    }

    @Test("what is asked for after the answer is done, without the answer", arguments: waysIn)
    func moreThanTheAnswer(way: Way?, start: Start) async throws {
        let bench = Bench(["Excluir permanentemente"]), turn = await bench.ask()
        bench.time.advance(by: .seconds(1))
        let yes = try await Self.sayUnderTheQuestion("pode apagar, e abre o Safari", way, start, in: bench)
        bench.time.advance(by: .milliseconds(500))
        try await Self.endTheQuestion(.refused, turn, in: bench)
        #expect(await Self.asksFor(yes, in: bench) == ["abre o Safari"])
    }

    @Test("the same words said with no question on the screen are a request, soon after one too", arguments: waysIn, [true, false])
    func noQuestionThere(said: (way: Way?, start: Start), isAfterOne: Bool) async throws {
        let bench = Bench(["Excluir permanentemente"])
        if isAfterOne {
            let turn = await bench.ask()
            bench.time.advance(by: .seconds(1))
            try await Self.endTheQuestion(.declined, turn, in: bench)
            // Told by nothing, they may still be of the question for a while.
            bench.time.advance(by: said.start == .nobodyKnows ? SessionCoordinator.longestToWrite : .milliseconds(700))
        } else {
            #expect(await bench.coordinator.pendingQuestion == nil)
            let first = Task { await bench.coordinator.runTurn(transcript: bench.said("resolve as minhas mensagens", .shortcut, conversation: nil)) }
            await bench.asked(1)
            await bench.coordinator.interrupt(source: .voice)
            await first.value
            bench.time.advance(by: .seconds(60))
        }
        let request = try await Self.sayUnderTheQuestion("pode apagar", said.way, said.start, in: bench)
        bench.time.advance(by: .milliseconds(500))
        #expect(await Self.asksFor(request, in: bench).count == 1)
    }

    @Test("what was typed to a question that is over says nothing to the next one")
    func typedToTheOneBefore() async throws {
        let bench = Bench(["Enviar", "Excluir permanentemente"]), turn = await bench.ask()
        let first = try #require(await bench.coordinator.pendingQuestion)
        let yes = try await Self.sayUnderTheQuestion("sim", nil, .words, in: bench)
        await bench.coordinator.resolveConfirmation(id: first, approved: true)
        #expect(await bench.runs(1))
        await bench.asked(2)
        await yes.deliver()
        #expect(await waitUntil {
            let isTold = await !bench.overlay.hints.isEmpty, ran = await bench.executor.executedSteps.count
            return isTold || ran > 1
        })
        #expect(await bench.overlay.hints == [Self.line(.saidBeforeTheQuestion)])
        #expect(await bench.executor.executedSteps.count == 1)
        await bench.end(turn)
    }

    @Test("a stop said to a question that was clicked meanwhile still stops what it let run")
    func aStopIsNoLateAnswer() async throws {
        let running = LoopLatch(), bench = Bench(["Excluir permanentemente"], running: running), turn = await bench.ask()
        bench.time.advance(by: .seconds(1))
        let stop = try await Self.sayUnderTheQuestion("cancela", .shortcut, .words, in: bench)
        let question = try #require(await bench.coordinator.pendingQuestion)
        await bench.coordinator.resolveConfirmation(id: question, approved: true)
        #expect(await running.waitUntilEntered())
        #expect(await bench.coordinator.pendingQuestion == nil)
        let stopping = Task { await stop.deliver() }
        #expect(await waitUntil { await bench.coordinator.wasStopped })
        await running.open()
        await stopping.value
        await bench.end(turn)
    }

    // MARK: How it is said and answered

    /// Words that began, to be handed over once they were said.
    private struct Said: Sendable { var deliver: @Sendable () async -> Void }

    private static func line(_ reason: AnswerSetAside) -> String {
        let isPortuguese = SpokenMessages.isPortuguese()
        return reason.line(saying: isPortuguese ? "sim" : "yes")
    }

    /// Time goes on only for a yes that waits for what else was heard.
    private static func passesWhileItWaits(_ bench: Bench) {
        if bench.onTheirWay.waitersForTesting > 0 { bench.time.advance(by: .milliseconds(100)) }
    }

    /// The stop-only microphone opens a moment into the request.
    private static func opens(_ bench: Bench) async {
        #expect(await waitUntil {
            bench.time.advance(by: .milliseconds(10))
            return await bench.listener.isOpen
        })
    }

    private static func begin(_ words: String, _ way: Way, _ start: Start, in bench: Bench) async throws -> Said {
        let coordinator = bench.coordinator
        let origin: RequestOrigin = switch way { case .openMicrophone, .listener: .openMicrophone; case .byName: .wakePhrase; default: .shortcut }
        // The panel says silence of its own utterance: the question listens too.
        var said = bench.said(words, origin, conversation: way == .openMicrophone ? .silence : nil)
        said.heardSince = nil
        switch start {
        case .words: said.wordTimes = [bench.now, bench.now + 300_000_000]
        case .microphone: said.heardSince = bench.now
        case .press, .nobodyKnows: break
        }
        let transcript = said, began = bench.time.source.now() - StopOnlyListener.wordStartError
        switch way {
        case .openMicrophone, .byName: return Said { await coordinator.handleTranscript(transcript) }
        case .shortcut:
            if start != .nobodyKnows { await coordinator.beginPanelSpeech(handsOverPartials: true) }
            return Said { await coordinator.runTurn(transcript: transcript) }
        case .heldAnswer:
            _ = await coordinator.beginHeldAnswer(for: await coordinator.pendingQuestion)
            return Said { if let question = await coordinator.pendingQuestion { _ = await coordinator.answer(transcript, to: question) } }
        case .listener:
            return Said {
                await bench.listener.hearAnswer(words, since: began, isGuessed: start == .nobodyKnows, isByName: false, wordTimes: transcript.wordTimes)
            }
        }
    }

    private static func outcome(of words: String, to label: String, _ row: Row, _ refusal: Refusal) async throws -> Outcome {
        let bench = Bench([label])
        // A capture that misses what plays says that the words were said over nothing.
        bench.measure.value = .silence
        let turn = await bench.ask(row.way == .listener ? .wakePhrase : .shortcut)
        let question = try #require(await bench.coordinator.pendingQuestion)
        if row.way == .listener { await opens(bench) }
        bench.time.advance(by: .seconds(1))
        /// Told as it comes, and handed over in its turn.
        func refuse() async -> Transcript {
            let no = bench.said(refusal.words, conversation: nil)
            await bench.coordinator.heard(no)
            return no
        }
        if refusal.when == .before {
            let no = await refuse()
            if refusal == .no(.before) {
                await bench.coordinator.handleTranscript(no)
                await turn.value
                return await bench.executor.executedSteps.isEmpty ? .refused : .approved
            }
            bench.time.advance(by: .seconds(1))
        }
        if row.sound == .before {
            bench.playback.play(true)
            await bench.isHeard()
            await bench.isQuiet()
            bench.time.advance(by: .milliseconds(400))
        }
        let yes = try await begin(words, row.way, row.start, in: bench)
        bench.time.advance(by: .milliseconds(200))
        if row.sound == .during {
            bench.playback.play(true)
            await bench.isHeard()
            await bench.isQuiet()
        }
        let no = refusal.when == .during ? await refuse() : nil
        bench.time.advance(by: .milliseconds(500))
        let weighed: Task<Void, Never>
        if refusal.when == .after {
            let weighing = LoopLatch(), latch = row.way == .listener ? bench.measuring : bench.presence
            latch.value = weighing
            weighed = Task { await yes.deliver() }
            #expect(await weighing.waitUntilEntered(), "\(row), \(refusal)")
            latch.value = nil
            _ = await refuse()
            if refusal == .no(.after) { #expect(await !bench.coordinator.isUnanswered(question), "\(row): at once") }
            await weighing.open()
        } else {
            weighed = Task { await yes.deliver() }
        }
        if refusal == .no(.during), let no { await bench.coordinator.handleTranscript(no) }
        #expect(await waitUntil {
            passesWhileItWaits(bench)
            let isOver = await bench.coordinator.pendingQuestion == nil, isTold = await !bench.overlay.hints.isEmpty
            return if case .no = refusal { isOver } else { isOver || isTold }
        }, "\(row), \(refusal)")
        await weighed.value
        let outcome: Outcome
        if await bench.coordinator.pendingQuestion != nil {
            let hints = await bench.overlay.hints
            #expect(await bench.executor.executedSteps.isEmpty)
            outcome = .asksAgain(try #require(AnswerSetAside.allCases.first { hints == [line($0)] }, "\(hints)"))
        } else {
            await turn.value
            outcome = await bench.executor.executedSteps.isEmpty ? .refused : .approved
        }
        await bench.end(turn)
        return outcome
    }
}
