import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A question is approved only when, since it was asked, no "não" stands and nothing heard is still to be read. When that cannot be known in
/// time it is asked again, and nothing said to it until then counts. Here in any order that microphones, hands and clocks may bring.
@Suite("Answers in any order", .timeLimit(.minutes(5)))
struct AnswersInAnyOrderTests {
    fileprivate typealias Bench = AnswerToItsOwnQuestionTests.Bench
    /// Each sequence is drawn from its own, one after the other: one that fails can be run alone.
    static let seed: UInt64 = 888_000, sequences = 3_000, texts = 2_000

    @Test func everySequence() async {
        print("Answers in any order: \(Self.sequences) sequences from seed \(Self.seed)")
        let tally = Box<[String: Int]>([:])
        await Self.each(Self.sequences) { seed in
            let sequence = Conversation(seed)
            await sequence.run()
            tally.update { tally in for (what, count) in sequence.seen { tally[what, default: 0] += count } }
        }
        print("Answers in any order: \(tally.value.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        for what in ["approved by voice", "asked again", "refused", "clicked", "expired", "stopped before a yes"] {
            #expect(tally.value[what, default: 0] > Self.sequences / 100, "\(what)")
        }
    }

    // MARK: One text with all of it

    private enum Piece: CaseIterable {
        case no, half, yes, other
        var words: [String] {
            switch self {
            case .no: ["não", "cancela", "não obrigado", "no"]
            case .half: ["não acho que era outro", "não sei ainda"]
            case .yes: ["sim", "pode apagar", "confirmo", "yes"]
            case .other: ["ela vem amanhã", "que filme bom"]
            }
        }
    }

    @Test("a text with a no since the question came approves nothing, whatever comes after it, and a clean yes does")
    func everyText() async {
        print("Answers in any order: \(Self.texts) texts from seed \(Self.seed)")
        let tally = Box<[String: Int]>([:])
        await Self.each(Self.texts) { seed in
            var random = SeededRandom(state: seed)
            let pieces = (0..<Int.random(in: 1...4, using: &random)).map { _ in Piece.allCases.randomElement(using: &random)! }
            let before = Int.random(in: 0..<3, using: &random) == 0 ? Int.random(in: 0..<pieces.count, using: &random) : 0
            var text = "", times: [Double] = [], isAlone: [Bool] = [], hasPause: [Bool] = [], time = 1.0, askedAt = 0.5
            for (index, piece) in pieces.enumerated() {
                let isMarked = index > 0 && Bool.random(using: &random)
                let gap = index == 0 ? 0 : index == before ? 1.4 : [0, 0.3, 0.9, 2].randomElement(using: &random)!
                if index == before, index > 0 { askedAt = time + 0.7 }
                time += gap
                hasPause.append(index == 0 || gap > 1)
                isAlone.append(index == 0 || gap > 1 || isMarked)
                let words = piece.words.randomElement(using: &random)!
                text += (index == 0 ? "" : isMarked ? ". " : " ") + words
                for _ in words.split(separator: " ") {
                    times.append(time)
                    time += 0.3
                }
            }
            let said = pieces.indices.dropFirst(before), last = pieces.count - 1
            let refuses = said.contains { pieces[$0] == .no && isAlone[$0] && ($0 == last || isAlone[$0 + 1]) }
            let isAgainst = said.contains { [.no, .half].contains(pieces[$0]) && isAlone[$0] }
            let approves = !said.contains { [.no, .half].contains(pieces[$0]) } && pieces[last] == .yes && hasPause[last]
            let verdict = await Self.verdict(on: text, at: times + [time], askedAt: askedAt)
            let story = "seed \(seed): “\(text)”, \(times), asked at \(askedAt)"
            if refuses { #expect(verdict == .refuses, "\(story)") }
            if approves { #expect(verdict == .approves, "\(story)") } else if isAgainst { #expect(verdict != .approves, "\(story)") }
            tally.update { $0[refuses ? "refused" : approves ? "approved" : "neither", default: 0] += 1 }
        }
        print("Answers in any order: \(tally.value)")
        for what in ["refused", "approved"] { #expect(tally.value[what, default: 0] > Self.texts / 20, "\(what)") }
    }

    /// What becomes of `text`, the only one that the recognizer writes. In seconds.
    private static func verdict(on text: String, at times: [Double], askedAt: Double) async -> AnswerGate.Verdict? {
        let time = ManualTimeSource(), start = time.host, recognizer = ScriptedOnDeviceRecognizer(), question = ExpectedAnswer(id: UUID())
        let listener = StopOnlyListener(audioInput: FakeAudioInput.openMicrophone(), recognizer: recognizer, names: { WakePhraseDetector(phrases: ["Versailles"]) },
                                        clock: time.source, hostTime: { time.host })
        let commands = await listener.open(locale: "pt-BR", during: .question), origin = time.source.now()
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await listener.gaveAudioForTesting })
        time.advance(by: .seconds(askedAt))
        await listener.expectAnswer(question)
        time.advance(by: .seconds(times.last! + 0.5 - askedAt))
        await recognizer.sessions.last?.say(text, isFinal: true, wordTimes: times.map { start + UInt64($0 * 1_000_000_000) })
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await listener.weighedForTesting > 0 })
        await listener.close()
        for await command in commands {
            guard case let .answer(said) = command else { return command == .stop ? .refuses : nil }
            let answer = AnswerGate.Answer(words: said.words, origin: said.isByName ? .wakePhrase : .openMicrophone,
                                           span: SpeechSpan(said, now: time.source.now()), sound: .no, call: .no)
            return AnswerGate.decide(answer, to: .init(terms: ["apagar"], shownAt: origin + .seconds(askedAt)))
        }
        return nil
    }

    @Test("said in one text, by name too, the no wins", arguments: ["não sim", "não. Sim.", "no yes", "não Versailles sim", "não. Versailles, sim.", "acho que não. Sim.", "não acho que era outro. Versailles, sim."])
    func oneText(words: String) async {
        let count = words.split(separator: " ").count, times = (0..<count).map { 1 + Double($0) * 1.2 }
        #expect(await Self.verdict(on: words, at: times + [times.last! + 0.4], askedAt: 0.5) != .approves)
    }

    // MARK: One at a time

    private static let origins: [RequestOrigin] = [.openMicrophone, .wakePhrase, .shortcut, .typed]

    private static func isWaited(_ bench: Bench, by count: Int = 1) async { #expect(await waitUntil { bench.onTheirWay.waitersForTesting == count }) }

    @Test("a yes that waited in vain says nothing for the one after it, in the same question or the next", arguments: [false, true], origins)
    func oneWaitIsNoOtherAnswer(isNext: Bool, origin: RequestOrigin) async throws {
        let bench = Bench(isNext ? ["Enviar", "Excluir permanentemente"] : ["Excluir permanentemente"]), turn = await bench.ask(), coordinator = bench.coordinator
        let first = try #require(await coordinator.pendingQuestion)
        if isNext { _ = bench.onTheirWay.came() }
        let yes = bench.said("sim", .openMicrophone)
        bench.time.advance(by: .milliseconds(100))
        if !isNext { coordinator.isComing(bench.said("não", .typed)) }
        let one = Task { await coordinator.handleTranscript(yes) }
        await Self.isWaited(bench)
        if isNext {
            await coordinator.resolveConfirmation(id: first, approved: true)
            await bench.asked(2)
        }
        bench.time.advance(by: .milliseconds(800))
        let again = bench.said("sim", origin)
        if origin == .typed { coordinator.isComing(again) }
        bench.time.advance(by: .milliseconds(100))
        if isNext { coordinator.isComing(bench.said("não", .typed)) }
        let other = Task { await coordinator.handleTranscript(again) }
        await Self.isWaited(bench, by: isNext ? 1 : 2)
        bench.time.advance(by: .milliseconds(1_100))
        // The first one is out of time.
        await one.value
        if isNext { bench.time.advance(by: .milliseconds(900)) }
        await other.value
        #expect(await bench.executor.executedSteps.count == (isNext ? 1 : 0))
        #expect(await coordinator.state == .awaitingConfirmation)
        await bench.end(turn)
    }

    @Test("a no still being written stands, whenever the yes began", arguments: origins, [false, true])
    func aNoBeingWritten(origin: RequestOrigin, isHeldDown: Bool) async throws {
        let bench = Bench(["Excluir permanentemente"]), turn = await bench.ask(), coordinator = bench.coordinator
        let question = try #require(await coordinator.pendingQuestion)
        var no = bench.said("não")
        no.isFinal = false
        await coordinator.heard(no)
        bench.time.advance(by: .milliseconds(400))
        if isHeldDown { #expect(await coordinator.beginHeldAnswer(for: question) == question) }
        bench.time.advance(by: .milliseconds(400))
        let yes = bench.said("sim", isHeldDown ? .shortcut : origin)
        let answering = Task { if isHeldDown { _ = await coordinator.answer(yes, to: question) } else { await coordinator.handleTranscript(yes) } }
        await Self.isWaited(bench)
        no.isFinal = true
        await coordinator.heard(no)
        await answering.value
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("a microphone that dies over a no approves nothing, and words that never stop coming put nothing off", arguments: [false, true])
    func theMicrophoneDies(goesOn: Bool) async throws {
        let bench = Bench(["Enviar"]), turn = await bench.ask(), coordinator = bench.coordinator
        let recognizer = ScriptedOnDeviceRecognizer(sessionsBeforeFailing: 1)
        let listener = StopOnlyListener(audioInput: FakeAudioInput.openMicrophone(), recognizer: recognizer, clock: bench.time.source, hostTime: { bench.now },
                                        onTheirWay: bench.onTheirWay)
        await listener.expectAnswer(ExpectedAnswer(id: await coordinator.pendingQuestion))
        let commands = await listener.open(locale: "pt-BR", during: .question), session = try #require(await recognizer.sessions.first)
        session.say("não")
        #expect(await waitUntil { await listener.isWaitingForTesting })
        session.die()
        for await _ in commands {}
        let yes = Task { await coordinator.handleTranscript(bench.said("sim", .typed)) }
        await Self.isWaited(bench)
        for index in 1...20 {
            if goesOn { bench.onTheirWay.came(bench.said("fala \(index)")) }
            bench.time.advance(by: .milliseconds(100))
        }
        await yes.value
        #expect(await coordinator.state == .awaitingConfirmation)
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.overlay.hints.count == 1)
        await listener.close()
        await bench.end(turn)
    }

    @Test("over sound, no voice that is not known to be in the room pays", arguments: [false, true], [RequestOrigin.openMicrophone, .wakePhrase, .shortcut])
    func overSound(call: Bool, origin: RequestOrigin) async throws {
        let bench = Bench(["Pagar agora"])
        bench.playback.play(true, call: call)
        let turn = await bench.ask(), question = try #require(await bench.coordinator.pendingQuestion)
        for voice in [nil, .loudspeaker, .mixed, .silence, .partly] as [MeasuredVoice?] {
            await bench.coordinator.handleTranscript(bench.said("sim", origin, conversation: nil, measured: voice))
            #expect(await bench.coordinator.isUnanswered(question))
        }
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    fileprivate static func each(_ count: Int, _ body: @escaping @Sendable (UInt64) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask { for index in stride(from: worker, to: count, by: 8) where !Task.isCancelled { await body(seed + UInt64(index)) } }
            }
        }
    }
}

/// One drawn conversation, and what has to become of it. Every voice is known to be in the room: sound has tests of its own.
private final class Conversation: @unchecked Sendable {
    private let bench = AnswersInAnyOrderTests.Bench(["Enviar", "Excluir permanentemente", "Pagar agora"])
    private var random: SeededRandom, story: [String]
    private(set) var seen: [String: Int] = [:]

    // What has to happen, told by these alone. All of it is of the question on the screen, since it was asked for the last time.
    private var askedAt = Duration.zero
    /// Each "não" that stands, and what is written and not read. A stop has the name of its question.
    private var noes: Set<UUID> = [], unread: Set<UUID> = []
    /// Written before it was asked.
    private var old: Set<UUID> = []
    /// When each yes that began since then got there. A word is known to within `SpeechSpan.slack`.
    private var yeses: [Duration] = []
    private var isRefused = false, isClicked = false, isStopped = false

    // How it is said.
    private let origins: [RequestOrigin]
    private var writing: [Transcript?]
    private var held: [(said: Transcript, from: Int)] = []
    /// A "pare" on its way, to the microphone that hears nothing else.
    private var stop: LoopLatch?
    private let unfinished = Box<[Int: Int]>([:]), isOver = Box(false)
    private var lines: [Int: Task<Void, Never>] = [:], typed = 100
    private var steps = 0, told = 0, noted = 0, question = 1, shownAt = Duration.zero
    /// The one on the screen: the next may be there before anybody looks at what became of it.
    private var asked: UUID?

    init(_ seed: UInt64) {
        var random = SeededRandom(state: seed)
        origins = (0..<Int.random(in: 1...3, using: &random)).map { _ in [.openMicrophone, .wakePhrase, .shortcut].randomElement(using: &random)! }
        (writing, story, self.random) = (origins.map { _ in nil }, ["seed \(seed)"], random)
    }

    private var now: Duration { bench.time.elapsed }
    private func one<T>(of all: [T]) -> T { all.randomElement(using: &random)! }

    func run() async {
        let turn = await bench.ask(.wakePhrase)
        Task { [isOver] in
            await turn.value
            isOver.value = true
        }
        await hasANewQuestion()
        for _ in 0..<Int.random(in: 4...16, using: &random) {
            await step()
            guard await settles() else { break }
        }
        await bench.end(turn)
        #expect(await bench.executor.executedSteps.count == steps, "\(story)")
    }

    private func isAsked(at moment: Duration) {
        old = Set(held.map(\.said.id))
        (askedAt, noes, unread, yeses, isRefused, isClicked) = (moment, [], [], [], false, false)
    }

    /// `Bench.asked` waits a moment after it.
    private func hasANewQuestion() async {
        (asked, stop) = (await bench.overlay.confirmationRequests.last?.id, nil)
        shownAt = now - .milliseconds(500)
        isAsked(at: shownAt)
    }

    // MARK: What happens

    private func step() async {
        let from = Int.random(in: origins.indices, using: &random)
        switch Int.random(in: 0..<100, using: &random) {
        case ..<14: await writes(one(of: ["não", "para", "cancela", "não, acho"]), from)
        case ..<19: await writes(one(of: ["novembro", "parabéns", "sim"]), from)
        case ..<36: await says(one(of: ["sim", "Sim.", "pode", "confirmo"]), from)
        case ..<40: await says(one(of: ["não", "não, obrigado", "sim, mas não"]), from)
        case ..<43: await asides(from)
        case ..<47: await isTheComputers(from)
        case ..<59: holds(one(of: ["não", "não", "sim", ""]), Bool.random(using: &random) ? from : nil)
        case ..<69: await arrives()
        case ..<73:
            story.append("\(now) microphone \(from) dies")
            writing[from] = nil
        case ..<76: await types("sim")
        case ..<77: await types("não")
        case ..<80: await stops()
        case ..<84: await clicks(Int.random(in: 0..<8, using: &random) > 0)
        case ..<85:
            story.append("\(now) nobody answers")
            bench.time.advance(by: .seconds(60))
        default: passes(.milliseconds(Int.random(in: 1...24, using: &random) * 100))
        }
    }

    /// Still being written.
    private func writes(_ words: String, _ from: Int) async {
        let said = goesOn(words, from, isFinal: false)
        writing[from] = said
        note(said)
        await tell(said)
    }

    /// The final of what was being written, or of something never seen before.
    private func says(_ words: String, _ from: Int) async {
        let said = goesOn(words, from, isFinal: true)
        writing[from] = nil
        note(said)
        await tell(said)
        deliver(said, from)
    }

    /// "Não, acho que era outro", which the microphone of the answer tells and nobody answers to.
    private func asides(_ from: Int) async {
        let said = goesOn("não, acho que era outro", from, isFinal: true)
        writing[from] = nil
        note(said)
        await tell(said)
    }

    /// The final comes with the measure: it was the loudspeaker.
    private func isTheComputers(_ from: Int) async {
        var said = goesOn("não", from, isFinal: true)
        said.measured = .loudspeaker
        writing[from] = nil
        noes.remove(said.id)
        await tell(said)
        deliver(said, from)
    }

    /// Somebody spoke or typed (nil), and it is still on its way. Nothing: nobody knows what.
    private func holds(_ words: String, _ from: Int?) {
        let said = bench.said(words, from.map { origins[$0] } ?? .typed, measured: from.map { _ in .room })
        story.append("\(now) “\(words)” on its way from \(from ?? -1)")
        bench.onTheirWay.came(said)
        unread.insert(said.id)
        held.append((said, from ?? -1))
    }

    private func arrives() async {
        if let stop, let asked {
            story.append("\(now) the stop arrives")
            seen[yeses.isEmpty ? "stopped" : "stopped before a yes", default: 0] += 1
            (noes, isRefused, isStopped) = (noes.union([asked]), true, true)
            unread.remove(asked)
            return await stop.open()
        }
        guard let index = held.indices.randomElement(using: &random) else { return }
        let (said, from) = held.remove(at: index)
        story.append("\(now) “\(said.text)” arrives from \(from)")
        unread.remove(said.id)
        guard !said.text.isEmpty else { return bench.onTheirWay.isRead(said) }
        note(said)
        guard from >= 0 else { return deliver(said, nil) }
        await bench.coordinator.heard(said)
        bench.onTheirWay.isRead(said)
        deliver(said, from)
    }

    /// "Pare", which gets there when `arrives` says so.
    private func stops() async {
        guard let asked, stop == nil, await bench.listener.isOpen else { return }
        story.append("\(now) a stop on its way")
        let latch = LoopLatch()
        stop = latch
        await bench.listener.holdWhatIsHeard(until: latch)
        await bench.listener.hearStop()
        unread.insert(asked)
    }

    private func types(_ words: String) async {
        let said = bench.said(words, .typed)
        story.append("\(now) typed “\(words)”")
        bench.coordinator.isComing(said)
        note(said)
        deliver(said, nil)
    }

    private func clicks(_ approves: Bool) async {
        guard let asked else { return }
        story.append("\(now) clicked \(approves)")
        await bench.coordinator.resolveConfirmation(id: asked, approved: approves)
        if approves { steps += 1 }
        isClicked = true
    }

    private func passes(_ time: Duration) {
        // Before the question itself is out of time.
        guard now + time - shownAt < .seconds(14) else { return }
        story.append("\(now) \(time) go by")
        bench.time.advance(by: time)
    }

    private func goesOn(_ words: String, _ from: Int, isFinal: Bool) -> Transcript {
        var said = writing[from] ?? bench.said(words, origins[from], measured: .room)
        (said.text, said.isFinal) = (words, isFinal)
        story.append("\(now) \(from) (\(origins[from])) \(isFinal ? "says" : "writes") “\(words)”")
        return said
    }

    private func note(_ said: Transcript) {
        if ConfirmationMatcher.opensWithARefusal(said.text) || ConfirmationMatcher.isRefusal(said.text) {
            noes.insert(said.id)
            isRefused = isRefused || said.isFinal && ConfirmationMatcher.isRefusal(said.text)
            return
        }
        noes.remove(said.id)
        let began = now - .nanoseconds(Int64(bench.now) - Int64(said.heardSince!)) - (said.origin == .typed ? .zero : SpeechSpan.slack)
        if said.isFinal, began >= askedAt, !old.contains(said.id) { yeses.append(now) }
    }

    /// As whoever reads a microphone (`telling`): said to the session before it waits its turn.
    private func tell(_ said: Transcript) async {
        bench.onTheirWay.came(said)
        await bench.coordinator.heard(said)
        bench.onTheirWay.isRead(said)
    }

    /// In the order of its microphone; what is typed is behind nothing.
    private func deliver(_ said: Transcript, _ from: Int?) {
        typed += 1
        let line = from ?? typed, before = lines[line], coordinator = bench.coordinator
        unfinished.update { $0[line, default: 0] += 1 }
        lines[line] = Task { [unfinished] in
            await before?.value
            await coordinator.handleTranscript(said)
            unfinished.update { $0[line] = $0[line] == 1 ? nil : $0[line]! - 1 }
        }
    }

    // MARK: What has to become of it

    private var isLate: Bool { yeses.first.map { now - $0 >= SessionCoordinator.longestWait } ?? false }

    private func eventually(_ what: String, _ condition: () async -> Bool) async -> Bool {
        let limit = ContinuousClock.now + SignalWait.limit
        var turns = 0
        while await !condition() {
            guard ContinuousClock.now < limit, !Task.isCancelled else {
                Issue.record("never \(what): \(story)")
                return false
            }
            turns += 1
            if turns < 50 { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(1)) }
        }
        return true
    }

    /// Nothing goes on but what waits. False when the question was the last.
    private func settles() async -> Bool {
        guard let asked else { return false }
        let isExpired = now - shownAt >= .seconds(40)
        guard await eventually("at rest", {
            let isOpen = await self.bench.coordinator.isUnanswered(asked)
            return self.unfinished.value.count == self.bench.onTheirWay.waitersForTesting && !((isExpired || self.isStopped) && isOpen)
                && !(self.isLate && !self.unfinished.value.isEmpty)
        }) else { return false }
        if await bench.coordinator.isUnanswered(asked) {
            #expect(!isRefused && !isClicked, "a no closes at once: \(story)")
            let hints = await bench.overlay.hints
            story.append(contentsOf: hints.dropFirst(told).map { "\(now) told “\($0)”" } + bench.notes.value.dropFirst(noted).filter { $0.contains("answer") || $0.contains("question") })
            (told, noted) = (hints.count, bench.notes.value.count)
            let isAskedAgain = hints.filter { $0 == AnswerSetAside.heardMore.line(saying: SpokenMessages.isPortuguese() ? "sim" : "yes") }.count
            if isAskedAgain > seen["asked again", default: 0] {
                #expect(isLate, "asked again with nothing in doubt: \(story)")
                #expect(unfinished.value.isEmpty, "whoever else waited looks at the question again: \(story)")
                story.append("\(now) asked again")
                seen["asked again"] = isAskedAgain
                isAsked(at: now)
            }
            #expect(yeses.isEmpty || !noes.isEmpty || !unread.isEmpty, "a yes with nothing against it counts: \(story)")
            #expect(!isLate, "a yes waits no longer than that: \(story)")
            return true
        }
        guard await eventually("asks or ends", {
            let count = await self.bench.overlay.confirmationRequests.count
            return self.isOver.value || count > self.question
        }) else { return false }
        let ran = await bench.executor.executedSteps.count
        // Even one that a stop kept from being done.
        let isApproved = bench.notes.value.dropFirst(noted).contains { $0.hasSuffix("confirmation answered outcome=approved") }
        noted = bench.notes.value.count
        #expect(!isApproved || isClicked || !isRefused && noes.isEmpty && unread.isEmpty, "approved over a no, or something nobody read: \(story)")
        if ran > steps {
            seen["approved by voice", default: 0] += 1
            steps += 1
            #expect(ran == steps, "\(story)")
            #expect(isApproved, "\(story)")
            #expect(!yeses.isEmpty, "approved by what was said before it was asked: \(story)")
        } else if isClicked {
            seen["clicked", default: 0] += 1
        } else if isRefused {
            seen["refused", default: 0] += 1
        } else {
            seen["expired", default: 0] += 1
            #expect(isExpired, "closed by nobody: \(story)")
        }
        guard !isOver.value else { return false }
        question += 1
        await bench.asked(question)
        story.append("\(now) question \(question)")
        await hasANewQuestion()
        return true
    }
}
