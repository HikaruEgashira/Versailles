import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// A sentence still being said, on Windows: the piece the Mac's panel hears it with (`InvocationLiveSpeech`), over the microphone the
/// session itself opened (`CalledVoiceIO`). "Abre o navegador e…" opens it at the pause, and the final brings only the rest.
///
/// A sentence with nothing of it run goes to the session whole, as if this were not here. Once a part of it ran, its end is
/// taken here, and the session listens on in between with the microphone it has.
@MainActor
final class WindowsLiveSpeech {
    let live: InvocationLiveSpeech
    private let session: SessionCoordinator
    /// Owns this.
    private weak var voice: CalledVoiceIO?
    /// Read at every opening: the applications may have changed.
    private let grammar: @MainActor () -> InvocationLiveSpeech.Grammar?
    /// Whether words of the open conversation, with something playing or not, are for the assistant.
    private let isRequest: @Sendable (_ words: String, _ soundPlaying: Bool) -> Bool
    /// The session's own pill, without this in front of it (`absorb`).
    private let pill: any Overlay
    /// Tells whoever waits for the end of the request what the session, already at rest, will not: `.idle`, that it ended here, and
    /// before that `.error`, that something about it is on the pill to be read.
    private let tell: @Sendable (AgentState) async -> Void

    /// The microphone hears a request, or what comes after one. Not the answer to a question of the session.
    private var isOpen = false
    private var isHeld = false
    private var isReleased = false
    private var preparesForSpeech = false
    /// The last sentence taken here for what of it ran, and not as an answer.
    private(set) var lastThatRan: UUID?
    /// Words came, and not their final.
    private(set) var isMidSentence = false
    /// What ran last was a part of a sentence, or a stop said in it: no turn of the session ends the request.
    private var owesTheEnd = false { didSet { voice?.setMidRequest(owesTheEnd) } }
    /// A stop said here is on its way, or arrived: the session being stopped is no reason to drop what is said after it.
    private var stopsItself = false
    private var correction: String?
    private var keepsTheMicrophone = false
    /// How many conversations had ended as this sentence began. One more, and the person left.
    private var endings: Int?
    private(set) var resuming: Task<Void, Never>?
    private(set) var finalCharacters = 0
    /// A whole sentence is on its way to the session, which knows of no request until it gets there.
    private var handover: (arrival: Task<Void, Never>, arrived: AsyncStream<Void>.Continuation)?

    /// The pill goes on listening while a part of the sentence runs.
    private var pillStays = false
    private var drawing: Task<Void, Never>?
    /// What the session showed meanwhile: its last state, and what went wrong.
    private var kept: (state: AgentState?, trouble: (state: AgentState, detail: String)?)

    init(over voice: CalledVoiceIO, session: SessionCoordinator, pill: any Overlay, speechTime: SpeechTime = SpeechTime(),
         grammar: @escaping @MainActor () -> InvocationLiveSpeech.Grammar?,
         isRequest: @escaping @Sendable (_ words: String, _ soundPlaying: Bool) -> Bool,
         frontmostApplication: @escaping @MainActor () async -> String?,
         tell: @escaping @Sendable (AgentState) async -> Void) {
        self.voice = voice
        self.session = session
        self.pill = pill
        self.grammar = grammar
        self.isRequest = isRequest
        self.tell = tell
        live = InvocationLiveSpeech(coordinator: InvocationCoordinatorAdapter(session: session), speechTime: speechTime,
                                    frontmostLimit: .seconds(2), frontmostApplication: frontmostApplication)
        live.host = self
    }

    // MARK: The microphone

    /// It is about to open. `runsEarly`: not to the answer of what the session asked, nor after the name.
    func opened(runsEarly: Bool, held: Bool) async {
        // What was said before this and still waits its turn is done all the same.
        let goesOn = live.hasOneWaiting
        if goesOn { endSentence() } else if runsEarly || live.queueTask == nil { giveUp() }
        isOpen = runsEarly
        if preparesForSpeech { await session.cancelPanelSpeech() }
        preparesForSpeech = runsEarly
        guard runsEarly else { return }
        (isHeld, isReleased, endings) = (held, false, voice?.conversationsEnded)
        if let grammar = grammar() {
            if !goesOn { live.startOver() }
            live.configure(grammar)
        }
        await session.beginPanelSpeech(handsOverPartials: true)
    }

    /// The shortcut went down over the microphone that is open, or its keys were for something else.
    func isHeldNow(_ held: Bool) { (isHeld, isReleased) = (held, false) }

    /// The key came up: what is still being said waits for the final.
    func released() {
        isReleased = true
        live.released()
    }

    /// A part of the sentence ran, and the person may still be saying the rest: whoever opens the microphone finds it open.
    var isMidRequest: Bool { isMidSentence && owesTheEnd }

    /// The session ends the listening of a request that ended here. The conversation, which goes on or not, closes it.
    func takesTheMicrophoneBack() -> Bool {
        defer { keepsTheMicrophone = false }
        return keepsTheMicrophone
    }

    /// Closed, or dead. A request of the session under way (a long scroll closes it) still has what was said after it.
    func closed() async {
        isOpen = false
        switch await session.state {
        case .thinking, .acting, .awaitingConfirmation: endSentence()
        // Between two requests of the queue the session is at rest too.
        case .idle, .listening: if live.hasOneWaiting { endSentence() } else { giveUp() }
        // A stop closes it too, and what was said after the stop may be here already.
        case .interrupted:
            await live.dropWhatWasStopped()
            if live.hasOneWaiting { endSentence() } else { giveUp() }
        case .error: giveUp()
        }
        guard preparesForSpeech else { return }
        preparesForSpeech = false
        await session.cancelPanelSpeech()
    }

    /// Nothing said so far runs any more. What already runs is the session's to stop.
    func giveUp() {
        // The session came to rest in the middle of it, and nobody was told.
        if owesTheEnd { Task { [session, tell] in if await session.state == .idle { await tell(.idle) } } }
        live.reset()
        hasArrived()
        endSentence()
        owesTheEnd = false
        pillStays = false
        stopsItself = false
        correction = nil
        kept = (nil, nil)
    }

    /// The person left in the middle of a request: the part that runs stops, what waits behind it never starts, and the microphone
    /// closes. The conversation was ended before. `byItself`: nobody closed it, and a whole request that waits is done all the same.
    func leave(byItself: Bool = false) async {
        // It listens again by now, or found that the person left.
        await resuming?.value
        guard owesTheEnd else {
            if !byItself { live.dropWhatWaits() }
            return
        }
        // With nothing running there is nothing to tell was interrupted.
        if await session.state == .listening { await session.endListening() } else { await session.interrupt(source: .ui) }
        // Between two parts the session is at rest, and closes nothing.
        giveUp()
        if let voice, voice.isOpen { await voice.stopListening() }
    }

    // MARK: The words

    /// The sentence being said already ran in part: its final is no longer somebody else's, nor in another language.
    var hasActed: Bool { !live.utteranceEnded && (live.speech?.actedCount ?? 0) > 0 }

    /// Whether a final is taken here, for something of it ran or runs. The session still shows the partials, all of them.
    /// `question`: the one on the screen as a final came.
    func takes(_ transcript: Transcript, soundPlaying: Bool, saidTo question: UUID?) async -> Bool {
        guard isOpen else { return false }
        live.beginUtteranceIfNeeded()
        if transcript.isFinal { return await end(transcript, saidTo: question) }
        // Over a question, only finished words answer.
        guard transcript.text.contains(where: \.isLetter), await session.pendingQuestion == nil, isOpen else { return false }
        isMidSentence = true
        var words = transcript
        // The hand on the shortcut says whose words they are, with something playing too.
        if soundPlaying, !isHeld {
            words.conversation = .playing
        } else if words.origin != .shortcut {
            words.conversation = .silence
        }
        live.hear(words)
        return false
    }

    private func end(_ final: Transcript, saidTo question: UUID?) async -> Bool {
        // It ends the conversation, whatever its first words stopped already.
        if voice?.isConversing == true, StopPhrases.endsTheConversation(final.text) {
            giveUp()
            return false
        }
        let acted = hasActed
        // Its own request asks, and only the session has the answer.
        // With another one waiting already, a new request goes behind it, and the question still waits for its answer.
        var isAnswer = question != nil && !acted
        if isAnswer, let question, live.hasOneWaiting { isAnswer = await session.answers(final.text, to: question) }
        let waits = !isAnswer && !acted ? await waitsForTheOneBefore(final) : false
        let isAnswered = question != nil && !acted && !waits && !live.isTurnRunning
        guard !isAnswered, acted || live.hasRequestRunning || waits else {
            // What ran of it was taken back: all of it is the session's, once it listens again.
            if owesTheEnd {
                await resuming?.value
                (owesTheEnd, pillStays, kept) = (false, false, (nil, nil))
            }
            endSentence()
            isOnItsWay()
            return false
        }
        // Stopping waits for nothing, and nothing said before it starts any more. The session does the rest.
        if !acted, StopPhrases.stopsTheAssistant(final.text) {
            giveUp()
            return false
        }
        // What asks runs in the queue: behind it, the answer would wait for its own question. The rest of the sentence that made
        // the question is no answer to it, and does wait.
        if let question, !acted, !waits, live.isTurnRunning {
            live.takeover = (final, Task { [session] in await session.handleAnswer(final, to: question) })
            endSentence()
            return true
        }
        finalCharacters = final.text.count
        var requests = live.requests(ofTheFinal: final, isRequest: true)
        if final.origin != .shortcut {
            let overSound = final.conversation == .playing
            // What comes after a stop is judged by itself.
            if case .stop? = requests.first?.kind, !overSound {
                requests.removeAll { if case let .finalTurn(rest) = $0.kind { !isRequest(rest.text, false) } else { false } }
            }
            // So is the rest of what ran over sound.
            if overSound, !isRequestOverSound(final) { requests = requests.filter(live.passesOverSound) }
        }
        live.logFinal(requests, finalCharacters: final.text.count)
        endSentence()
        lastThatRan = final.id
        await session.endUtterance()
        live.enqueue(requests)
        return true
    }

    /// Said whole, the request before is the session's alone, and the next one would take its place. As on the Mac, it waits instead. Not a
    /// stop, which the session reads.
    private func waitsForTheOneBefore(_ final: Transcript) async -> Bool {
        let normalized = TextNormalizer.normalize(final.text)
        guard live.speech != nil, !normalized.isEmpty, !StopPhrases.isStop(normalized: normalized, config: .default, isAtWork: true,
                                                                       isQuestion: StopPhrases.endsAsAQuestion(final.text)) else { return false }
        return live.queueTask != nil || handover != nil ? true : await session.hasRequest
    }

    private func isOnItsWay() {
        hasArrived()
        let (arrives, arrived) = AsyncStream<Void>.makeStream()
        handover = (Task { for await _ in arrives {} }, arrived)
    }

    private func hasArrived() {
        handover?.arrived.finish()
        handover = nil
    }

    /// The session has a whole sentence. The person is done talking for it too: a question about it may open a microphone of its own.
    func handedOver() async {
        hasArrived()
        if preparesForSpeech { await session.endUtterance() }
    }

    /// The silence after a sentence. Its final came before, unless nobody could read it or it was for somebody else.
    func sentenceEnded() async {
        endSentence()
        if owesTheEnd, live.queueTask == nil { await finish() }
    }

    private func endSentence() {
        isMidSentence = false
        if !live.utteranceEnded { live.endUtterance() }
    }

    // MARK: Between the parts of a sentence

    /// The session came to rest after a part of it: it listens again, so that all that closes the microphone finds it listening.
    private func resume() {
        resuming = Task {
            await live.stopTask?.value
            // Stopped by the hand: the session is closing the microphone.
            if await session.wasStopped, !stopsItself { return giveUp() }
            guard isMidRequest, live.queueTask == nil, let voice else { return }
            guard voice.isOpen, endings.map({ $0 == voice.conversationsEnded }) ?? true else {
                // Left meanwhile.
                giveUp()
                return await voice.stopListening()
            }
            await session.beginListening()
            stopsItself = false
        }
    }

    /// The end of a sentence that asks for nothing else: the session rests, and the conversation goes on from there.
    private func finish() async {
        owesTheEnd = false
        await resuming?.value
        await live.stopTask?.value
        guard live.queueTask == nil else { return }
        if live.ignoredClause { return await fail(InvocationLiveSpeech.ignoredClauseFinal) }
        await drawing?.value
        pillStays = false
        let (state, trouble, wasAtRest) = (await session.state, kept.trouble, kept.state == .idle)
        kept = (nil, nil)
        if trouble != nil { await tell(.error) }
        if state == .listening {
            keepsTheMicrophone = true
            await session.endListening()
            keepsTheMicrophone = false
        }
        if let trouble {
            await pill.show(state: trouble.state, detail: trouble.detail)
        } else if state == .idle, wasAtRest {
            await pill.show(state: .idle, detail: nil)
        }
        if state == .idle { await tell(.idle) }
    }

    /// Nothing more of this sentence can be trusted: told on the pill, with the microphone closed.
    private func fail(_ detail: String) async {
        await resuming?.value
        owesTheEnd = false
        giveUp()
        voice?.endConversation()
        await tell(.error)
        let state = await session.state
        await session.endListening()
        if let voice, voice.isOpen { await voice.stopListening() }
        await pill.show(state: .error, detail: detail)
        if state == .idle { await tell(.idle) }
    }

    // MARK: The pill

    /// What the session shows while a part of the sentence runs. True: it was taken, and the pill goes on listening.
    func absorb(_ state: AgentState, _ detail: String?) -> Bool {
        guard pillStays else { return false }
        let words = detail.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        switch state {
        case .awaitingConfirmation:
            pillStays = false
            return false
        case .error, .interrupted:
            live.actionFailed = true
            if let words { kept.trouble = (state, words) }
            // Stopped by the hand: the microphone is closing too.
            if state == .interrupted, !stopsItself { pillStays = false; return false }
        case .idle, .listening, .thinking, .acting:
            break
        }
        kept.state = state
        // What it says while it thinks or acts is of the part, and was shown already. A question comes with the listening.
        if let words, state != .thinking, state != .acting { draw(words) }
        return true
    }

    /// A whole answer has a place of its own, larger.
    func answerTakesThePlace() -> Bool {
        pillStays = false
        return true
    }

    private func draw(_ detail: String, unlessStopped: Bool = false) {
        drawing = Task { [before = drawing, pill, session] in
            await before?.value
            if unlessStopped, await session.wasStopped { return }
            await pill.show(state: .listening, detail: detail)
        }
    }
}

// MARK: Speech that runs before its end

extension WindowsLiveSpeech: InvocationLiveSpeechHost {
    var actsOnPartials: Bool { isOpen && !isReleased }
    var isConversing: Bool { !isHeld }

    func isRequestOverSound(_ transcript: Transcript) -> Bool {
        guard transcript.measured != .loudspeaker else { return false }
        return live.hasRequestRunning && StopPhrases.isAboutWhatRuns(normalized: TextNormalizer.normalize(transcript.text))
            || isRequest(transcript.text, true)
    }

    /// Only while the person talks: the session shows its own turn. Nor what a stop is about to drop.
    func show(_ detail: String) {
        if isMidSentence, !detail.isEmpty { draw(detail, unlessStopped: !stopsItself) }
    }

    /// The bar already gave way to the first words (`CalledVoiceIO`), and the pill never takes the keyboard.
    func makeWay(early: Bool) async {
        await resuming?.value
        // The session may have one that came whole, not from this queue, or be about to.
        await handover?.arrival.value
        await session.whenTheRequestEnds()
        // Given up by a stop said here, which owes the end.
        guard live.starting != nil else { return }
        // The hand stopped what ran: what waited behind it was stopped too.
        if !stopsItself, await session.wasStopped {
            await live.dropWhatWasStopped()
            guard live.starting != nil else { return live.hasOneWaiting ? () : giveUp() }
        }
        await drawing?.value
        // Given up meanwhile, as the screen locked: it will not run, and nobody would end it.
        guard !Task.isCancelled else { return }
        (stopsItself, owesTheEnd, pillStays) = (false, early, early)
        kept = (nil, nil)
    }

    func turnEnded() {}
    func clauseIgnored() { show(InvocationLiveSpeech.ignoredClauseDetail) }
    func clauseEnded(_ request: LiveSpeechRequest) {
        if isMidSentence, !live.actionFailed { draw(InvocationLiveSpeech.doneDetail(for: request), unlessStopped: true) }
    }

    func stopSaid() {
        (stopsItself, owesTheEnd, pillStays) = (true, true, true)
        show(InvocationLiveSpeech.stoppedDetail)
        // Nothing of it reaches a turn, which would end an open "Which one: …?".
        Task { [session] in await session.dropWhichOne() }
        // With nothing running there is no queue to end, and the session listens no more.
        if live.queueTask == nil, isMidSentence { resume() }
    }

    /// The conversation goes on when the queue ends (`finish`).
    func nothingLeftToRun() {}
    func corrected(_ detail: String) { correction = detail }

    func queueEnded() async {
        guard !Task.isCancelled else { return }
        if let correction { return await fail(correction) }
        // The person is still talking, even when all that ran was taken back for the whole sentence to do.
        if isMidRequest { return resume() }
        live.finalHandled = false
        live.createdItem = nil
        if owesTheEnd { await finish() }
    }
}

extension WindowsSessionAssembly {
    /// What a session hears runs before its end, as with the shortcut held or a conversation open on the Mac.
    func actBeforeTheEnd(of coordinator: SessionCoordinator, over called: CalledVoiceIO, _ conversation: OpenConversation, _ requests: RequestUnderWay) async {
        called.live = await WindowsLiveSpeech(
            over: called, session: coordinator, pill: overlay,
            grammar: { [weak self] in
                guard let self, let fastPath = stateLock.withLock({ self.fastPath }) else { return nil }
                return (fastPath, { [catalog] in catalog.snapshot().map(\.displayName) }, { [recentRequest] in recentRequest.line() })
            },
            isRequest: { [weak self] in self?.isForTheConversation($0, soundPlaying: $1) ?? false },
            frontmostApplication: { [accessibility] in (try? await accessibility.frontmostApplication())?.bundleID },
            tell: {
                await conversation.handle(.stateChanged($0))
                await requests.handle(.stateChanged($0))
            }
        )
    }

    /// The pill of a session: it goes on listening while a part of what is being said runs.
    func overlayWhileSpeaking() -> any Overlay {
        let speaking: @MainActor @Sendable () -> WindowsLiveSpeech? = { [weak self] in
            guard let self else { return nil }
            return stateLock.withLock { voiceState.called }?.live
        }
        return HeldSpeechOverlay(base: overlay, answerTakesThePlace: { speaking()?.answerTakesThePlace() ?? true },
                                 absorb: { [weak self] state, detail in
            // What was said while another request ended is handed over with the microphone closed: nobody is listened to.
            if state == .listening, let self, listening.theHoldIsOver {
                uiOverlay?.showTranscribing()
                return true
            }
            return speaking()?.absorb(state, detail) ?? false
        })
    }
}
