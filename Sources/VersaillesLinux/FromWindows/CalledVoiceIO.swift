// PORT: an older form of `VersaillesWindows/CalledVoiceIO.swift`, until Linux has what that one asks of the system.
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The session's voice, as the Mac's `CalledVoice` and its open conversation do it. The sentence said after pressing
/// Falar is marked as a request (`RequestOrigin.shortcut`). What the same microphone hears next goes on to the session
/// only when it is for the assistant (`isRequest`), answers its question or stops it: talk with somebody else in the
/// room ends here.
final class CalledVoiceIO: VoiceIO, @unchecked Sendable {
    /// Who the next sentence is for.
    private enum Next { case request, answer, anybody }
    /// What the microphone was last opened for.
    enum Reason: Equatable, Sendable {
        /// `held`: the shortcut ends it, and not a pause.
        case request(held: Bool)
        /// To a question that ended the turn before.
        case answer
        case conversation
    }

    private let base: any WindowsRequestVoice
    private let soundPlaying: @Sendable () async -> Bool
    private let isRequest: @Sendable (_ words: String, _ soundPlaying: Bool) async -> Bool
    /// Who said words heard over that sound.
    private let measure: @Sendable (Transcript) async -> MeasuredVoice?
    /// Whether what an order is about is on this computer (`TargetHere`), for one that sound proves neither way.
    private let isItsTargetHere: @Sendable (_ words: String, MeasuredVoice) async -> Bool
    /// Before the session gets words. False: the person types instead.
    private let wordsCount: @Sendable () -> Bool
    private let names: @Sendable () -> [String]
    /// The one `base` hears with. While the screen is locked no microphone opens, whoever asks, and what was heard before is not done
    /// after it.
    private let recognizer: HeardSinceTheLock?
    private let onTheirWay: WordsOnTheirWay?
    private let lock = NSLock()
    private var opening = Next.answer
    /// What the listening for the name did not write of the call that opened this microphone.
    private var unfinishedCall: UnwrittenCall?
    private var called = RequestOrigin.shortcut
    private var next = Next.anybody
    private var open = false
    /// How many times it opened with the person here: whoever took too long to open closes nothing of who came after.
    private var openings = 0
    /// Of the microphone of a listening that ended by itself.
    private var closing: Task<Void, Never>?
    /// The microphone that is open is the one the person asked for (`OnlyTheRequestLeaves.isAsked`).
    private var isAsked = false
    private var talking = false
    private var heardSound = false
    private var conversing = false
    private var asking = false
    private var reason = Reason.answer
    /// The presses whose microphone is on its way, by how it is held.
    private var pressing: [Bool] = []
    /// Replies being read aloud.
    private var readings = 0
    /// Told of everything that went on to the session.
    private let heard: (@Sendable (VoiceEvent) -> Void)?
    /// Told of the words of the open conversation, and of the ones left alone.
    private let hears: (@Sendable (WakeHearing) -> Void)?
    /// How many conversations ended: words said in one of them are no request in the next.
    private var ended = 0
    private var question: Question?
    /// The question on the screen as each final came, by the final: judging the words takes a moment, and it may be gone after it.
    private var saidTo: [UUID: UUID] = [:]
    private var speaking: WindowsLiveSpeech?
    private var midRequest = false
    /// Finals `live` took: they ran in part, or run there.
    private var taken: Set<UUID> = []

    /// The question on the screen, for who hears words said to it.
    struct Question: Sendable {
        var pending: @Sendable () async -> UUID?
        /// Whether these words can only be an answer to it.
        var isAnswer: @Sendable (String) async -> Bool
        /// Told of all words as they come, before they are judged (`SessionCoordinator.heard`).
        var heard: @Sendable (Transcript) async -> Void = { _ in }
    }

    init(_ base: any WindowsRequestVoice, soundPlaying: @escaping @Sendable () async -> Bool = { false },
         isRequest: @escaping @Sendable (_ words: String, _ soundPlaying: Bool) async -> Bool = { _, _ in true },
         measure: @escaping @Sendable (Transcript) async -> MeasuredVoice? = { _ in nil },
         isItsTargetHere: @escaping @Sendable (_ words: String, MeasuredVoice) async -> Bool = { _, _ in false },
         wordsCount: @escaping @Sendable () -> Bool = { true },
         names: @escaping @Sendable () -> [String] = { WakeSettings.load().phrases },
         heard: (@Sendable (VoiceEvent) -> Void)? = nil,
         hears: (@Sendable (WakeHearing) -> Void)? = nil,
         recognizer: HeardSinceTheLock? = nil, onTheirWay: WordsOnTheirWay? = nil) {
        self.onTheirWay = onTheirWay
        self.base = base
        self.soundPlaying = soundPlaying
        self.isRequest = isRequest
        self.measure = measure
        self.isItsTargetHere = isItsTargetHere
        self.wordsCount = wordsCount
        self.names = names
        self.recognizer = recognizer
        (self.heard, self.hears) = (heard, hears)
    }

    /// Of one microphone: the first that opens because of it.
    private final class Press: Sendable {
        private let origin: OSAllocatedUnfairLock<RequestOrigin?>
        let held: Bool, unfinishedCall: UnwrittenCall?, isLate: Bool
        init(_ origin: RequestOrigin, held: Bool, _ unfinishedCall: UnwrittenCall?, isLate: Bool = false) {
            (self.origin, self.held, self.unfinishedCall, self.isLate) = (.init(initialState: origin), held, unfinishedCall, isLate)
        }
        func take() -> RequestOrigin? {
            origin.withLock {
                defer { $0 = nil }
                return $0
            }
        }
    }
    @TaskLocal private static var press: Press?

    /// The person pressed the button, or said the name: the microphone that `open` opens is for their request. No other is, that opens
    /// meanwhile or after it. `held`: until `finishUtterance`, whatever the pauses. `conversation`: "Ativar escuta", which listens after
    /// each request until told otherwise. `unfinishedCall`: they went on talking after the name, and this microphone hears the call again.
    /// `isLate`: said long ago, and nothing of it runs before the person is asked (`LateRequest`).
    func press<Failure>(by origin: RequestOrigin = .shortcut, held: Bool = false, conversation: Bool = false, unfinishedCall: UnwrittenCall? = nil,
                        isLate: Bool = false, _ open: () async throws(Failure) -> Void) async throws(Failure) {
        lock.withLock {
            conversing = conversation && !held
            pressing.append(held)
        }
        defer { lock.withLock { _ = pressing.firstIndex(of: held).map { pressing.remove(at: $0) } } }
        let press = Press(origin, held: held, unfinishedCall, isLate: isLate)
        let result = await Self.$press.withValue(press) { () async -> Result<Void, Failure> in
            do throws(Failure) { return .success(try await open()) } catch { return .failure(error) }
        }
        _ = press.take()
        try result.get()
    }
    /// The same, over a session that may refuse: `open` is false when another request goes on instead, whose conversation stays as it was.
    /// "Ativar escuta" listens after that one. Returns the same.
    func asks(by origin: RequestOrigin = .shortcut, held: Bool = false, conversation: Bool = false, unfinishedCall: UnwrittenCall? = nil,
              isLate: Bool = false, _ open: () async -> Bool) async -> Bool {
        let before = lock.withLock { (conversing, ended) }
        var isOver = true
        await press(by: origin, held: held, conversation: conversation, unfinishedCall: unfinishedCall, isLate: isLate) { isOver = await open() }
        if !isOver, !conversation { lock.withLock { if ended == before.1 { conversing = before.0 } } }
        return isOver
    }
    /// How loud the voice that called was: what is much lower is somebody else's.
    func expectVoice(like level: Float?) async {
        // The one of the protocol does nothing, and would be taken for the pipeline's.
        if let pipeline = base as? VoicePipeline { await pipeline.expectVoice(like: level) } else { await base.expectVoice(like: level) }
    }
    /// The next microphone to open goes on with the conversation.
    func goOn() { lock.withLock { opening = .anybody } }
    func endConversation() {
        lock.withLock {
            (conversing, ended) = (false, ended + 1)
            if opening == .anybody { opening = .answer }
        }
    }
    /// The shortcut came up: what was said until then is the request.
    func finishUtterance() async {
        await live?.released()
        await base.finishUtterance()
    }
    /// A confirmation waits for its yes or no.
    func setAsking(_ value: Bool) { lock.withLock { asking = value } }

    /// The session that asks. Without one, only the words that answer any question do.
    func answers(_ question: Question) { lock.withLock { self.question = question } }
    /// The question that was on the screen when `heard` came. Asked once.
    func question(of heard: Transcript) -> UUID? { lock.withLock { saidTo.removeValue(forKey: heard.id) } }

    /// Runs what is said before its end. Without it, only finished sentences go on.
    var live: WindowsLiveSpeech? {
        get { lock.withLock { speaking } }
        set { lock.withLock { speaking = newValue } }
    }
    /// A part of a sentence ran, and its end is still to be said or done: the session at rest is not the end of the request.
    func setMidRequest(_ value: Bool) { lock.withLock { midRequest = value } }
    var isMidRequest: Bool { lock.withLock { midRequest } }
    /// Nothing of `heard` is the session's to run. Asked once.
    func wasTaken(_ heard: Transcript) -> Bool { lock.withLock { taken.remove(heard.id) } != nil }
    var conversationsEnded: Int { lock.withLock { ended } }
    /// The microphone they came from is open, and the screen did not lock since.
    func stillHears(_ words: Transcript) -> Bool { isOpen && recognizer?.has(words) != false }
    /// What to do with the words of a sentence, unless the screen locked since it was heard: what they start is refused after the next
    /// lock too.
    func whileItCounts(_ heard: Transcript, _ act: () async -> Void) async {
        guard let recognizer else { return await act() }
        guard let presence = recognizer.presence(of: heard) else { return }
        await LinuxVoiceSession.$asked.withValue(presence) { await act() }
    }
    /// Something else could be heard as the person began to speak.
    var isOverSound: Bool { lock.withLock { heardSound } }

    /// It listens until it is told otherwise ("Ativar escuta").
    var isConversing: Bool { lock.withLock { conversing } }
    /// The assistant reads something aloud, a question too.
    var isSpeaking: Bool { lock.withLock { readings > 0 } }
    /// The session says it listens before it opens the microphone: until then it is what the next one is for.
    var listensFor: Reason {
        lock.withLock {
            if let held = pressing.last { return .request(held: held) }
            return open && opening == .answer ? reason : opening == .anybody ? .conversation : .answer
        }
    }
    var isOpen: Bool { lock.withLock { open } }
    var isListening: Bool { isOpen }
    /// Somebody is in the middle of a sentence.
    var isHearing: Bool { lock.withLock { open && talking } }

    var events: AsyncStream<VoiceEvent> {
        let (events, passed) = AsyncStream<VoiceEvent>.makeStream()
        let told = base.events.telling(onTheirWay) { [weak self] in await self?.tell($0) }
        let forwarding = Task { [weak self] in
            for await event in told {
                guard let self else { break }
                for event in await forwarded(event) {
                    passed.yield(event)
                    heard?(event)
                }
            }
            passed.finish()
        }
        passed.onTermination = { _ in forwarding.cancel() }
        return events
    }

    private func tell(_ transcript: Transcript) async { await lock.withLock({ question })?.heard(transcript) }

    private func forwarded(_ event: VoiceEvent) async -> [VoiceEvent] {
        let saidFor = lock.withLock { next }
        guard let event = await pass(event) else { return [] }
        return lock.withLock {
            guard let events = unfinishedCall?.take(event) else { return [event] }
            // Only the name, heard again: the request is still to come.
            if events.isEmpty, case let .transcript(said) = event, said.isFinal { next = saidFor }
            return events
        }
    }

    private func pass(_ event: VoiceEvent) async -> VoiceEvent? {
        switch event {
        case .userSpeechStarted:
            let playing = await soundPlaying()
            lock.withLock { (talking, heardSound) = (true, playing) }
            return event
        case .endpointReached:
            lock.withLock { talking = false }
            await live?.sentenceEnded()
            return event
        case let .transcript(transcript):
            // Before they are judged, too: the request the person asks for now is still to come.
            guard recognizer?.has(transcript) != false else { return nil }
            let asked = transcript.isFinal ? await lock.withLock({ question })?.pending() : nil
            guard let heard = await judged(transcript), recognizer?.has(transcript) != false else { return nil }
            guard TextNormalizer.normalize(heard.text).isEmpty || wordsCount() else { return nil }
            if let live {
                let playing = lock.withLock { heardSound }
                let playsNow = playing || heard.isFinal ? playing : await soundPlaying()
                // The session may be on its way back to a sentence of which a part ran, and is to find it still being said.
                if heard.isFinal { await live.resuming?.value }
                var isTaken = false
                await whileItCounts(heard) { isTaken = await live.takes(heard, soundPlaying: playsNow, saidTo: asked) }
                if isTaken {
                    if heard.isFinal { _ = lock.withLock { taken.insert(heard.id) } }
                    return .transcript(heard)
                }
            }
            if let asked { lock.withLock { saidTo[heard.id] = asked } }
            return .transcript(heard)
        default:
            return event
        }
    }

    /// "Versais, quanto é 2 mais 2?": once the conversation is open nobody needs the name, and a recognizer may write it as a word
    /// the grammar does not know. Before a mark, what only sounds like it goes. Nil when `text` opens with nothing like it.
    static func withoutTheName(_ text: String, names: [String]) -> String? {
        guard let mark = text.firstIndex(where: { ",.!?".contains($0) }), !NameInTheSound.isForSomebodyElse(text) else { return nil }
        let words = TextNormalizer.normalize(String(text[..<mark])).split(separator: " ").map(String.init)
        let rest = text[mark...].drop { !$0.isLetter && !$0.isNumber }
        let isTheName = (1...3).contains(words.count) && names.contains { name in
            TextNormalizer.normalize(name).split(separator: " ").last.map { SoundOfAName.isNear(words, to: String($0)) } == true
        }
        return isTheName && !rest.isEmpty ? String(rest) : nil
    }

    private func judged(_ said: Transcript) async -> Transcript? {
        var heard = said
        if heard.isFinal, let request = Self.withoutTheName(heard.text, names: names()) { heard.text = request }
        var transcript = heard
        let (saidFor, answers, called, overSound, conversation) = lock.withLock {
            defer { if heard.isFinal { next = .anybody } }
            return (next, asking, self.called, heardSound, ended)
        }
        if saidFor == .request {
            transcript.origin = called
            // A video may say the name too, and what comes after it.
            if called != .shortcut {
                transcript.soundWhileSaid = overSound
                if overSound, heard.isFinal { transcript.measured = await measure(said) }
            }
            // After a name that only the sound had.
            if called == .openMicrophone {
                transcript.isJudgedRequest = !overSound || transcript.measured?.isSomebodyNear == true
                if heard.isFinal, !transcript.isJudgedRequest { transcript.isJudgedRequest = await hasItsTarget(transcript) }
            }
        }
        guard saidFor == .anybody else { return transcript }
        guard heard.isFinal else {
            hears?(.words(heard.text))
            return transcript
        }
        if StopPhrases.isStop(normalized: TextNormalizer.normalize(heard.text), config: .default) { return transcript }
        // An answer keeps its own proof of who said it.
        if answers, await isAnswer(heard.text) { return transcript }
        let playsNow = await soundPlaying()
        let playing = lock.withLock { heardSound } || playsNow
        if playing { transcript.measured = await measure(said) }
        // Said by somebody in the room, words are judged as in silence.
        // What ran of a sentence is not judged again: only the rest is, by `live`.
        var isAsked = await live?.hasActed == true
        if !isAsked, transcript.measured != .loudspeaker { isAsked = await isRequest(heard.text, playing && transcript.measured?.isSomebodyNear != true) }
        if !isAsked, await hasItsTarget(transcript) { (isAsked, transcript.isJudgedRequest) = (true, true) }
        // The conversation ended meanwhile: what was said in it is let go.
        guard lock.withLock({ ended == conversation }) else { return nil }
        guard isAsked else {
            // Not words from before the screen was locked.
            if recognizer?.has(said) != false {
                hears?(.setAside(heard.text, playing && transcript.measured?.isSomebodyNear != true ? .soundPlaying : .notARequest))
            }
            WindowsTrace.log("conversation: not a request, ignored chars=\(heard.text.count) sound=\(playing) said=\(transcript.measured?.rawValue ?? "?")")
            return nil
        }
        transcript.conversation = playing && transcript.measured != .silence ? .playing : .silence
        if transcript.measured == .room { transcript.isJudgedRequest = true }
        return transcript
    }

    private func isAnswer(_ words: String) async -> Bool {
        guard let question = lock.withLock({ question }) else { return ConfirmationMatcher.isAnswer(words) }
        return await question.isAnswer(words)
    }

    private func hasItsTarget(_ said: Transcript) async -> Bool {
        // Without the name, when it is in the sound too.
        let words = lock.withLock { unfinishedCall?.words(of: said) } ?? said.text
        guard let measured = said.measured, measured.isInDoubt, await isRequest(words, false) else { return false }
        return await isItsTargetHere(words, measured)
    }

    var errors: AsyncStream<VersaillesError> {
        let (errors, passed) = AsyncStream<VersaillesError>.makeStream()
        let forwarding = Task { [source = base.errors, weak self] in
            for await error in source {
                // Only who hears after a request says this of a microphone the person asked for: the request was heard and goes on, and
                // that microphone just closes.
                let isAfterTheRequest = error == OnlyTheRequestLeaves.nobodyHears && self?.lock.withLock { self?.isAsked } == true
                await self?.failed()
                if !isAfterTheRequest { passed.yield(error) }
            }
            passed.finish()
        }
        passed.onTermination = { _ in forwarding.cancel() }
        return errors
    }

    /// The microphone or the recognizer died: it does not open again by itself.
    private func failed() async {
        lock.withLock { (open, talking, conversing, unfinishedCall) = (false, false, false, nil) }
        await live?.closed()
    }

    func startListening(locale: String, format: AudioFormat) async throws {
        let press = Self.press, origin = press?.take(), held = origin != nil && press?.held == true
        if origin == nil {
            // The sentence goes on, and with it whose it is and what ends it. Nobody pressed anything.
            if lock.withLock({ open && opening == .answer }), await live?.isMidRequest == true { return }
            // The open conversation goes on with its microphone, which hears somebody in the middle of a sentence.
            if lock.withLock({ open && opening == .anybody && next == .anybody }), await live?.isMidSentence == true {
                return lock.withLock { opening = .answer }
            }
        }
        let (isAsked, runsEarly) = lock.withLock {
            next = origin == nil ? opening : .request
            reason = origin != nil ? .request(held: held) : opening == .anybody ? .conversation : .answer
            // Opened by nobody else: the session itself, for the answer to what it just asked.
            opening = .answer
            called = origin ?? called
            unfinishedCall = origin == nil ? nil : press?.unfinishedCall
            open = true
            // After the name, whose words they are is only known at the end.
            isAsked = origin == .shortcut
            return (isAsked, isAsked && press?.isLate != true || next == .anybody)
        }
        let presence = recognizer?.presence ?? { 0 }
        guard let present = presence() else {
            await failed()
            throw CancellationError()
        }
        let (mine, closing) = lock.withLock {
            openings += 1
            return (openings, closing)
        }
        await closing?.value
        await live?.opened(runsEarly: runsEarly, held: held)
        do {
            await base.setManualEndpointing(held)
            try await OnlyTheRequestLeaves.$isAsked.withValue(isAsked) { try await base.startListening(locale: locale, format: format) }
            // The person stopped it or the screen locked while it opened, with nothing open yet to close.
            if presence() != present || lock.withLock({ openings == mine && !open }) {
                if lock.withLock({ openings == mine }) { await base.stopListening() }
                throw CancellationError()
            }
        } catch {
            if lock.withLock({ openings == mine }) { await failed() }
            throw error
        }
    }

    func stopListening() async {
        if await live?.takesTheMicrophoneBack() == true { return }
        lock.withLock { (open, talking, next, unfinishedCall) = (false, false, .anybody, nil) }
        await live?.closed()
        await base.stopListening()
    }

    /// The listening that is open, for ``stopListening(_:)``.
    var listening: Int? { lock.withLock { open ? openings : nil } }

    /// Only that one: another may have opened since. The next waits for this to end, and is not closed by it.
    func stopListening(_ listening: Int) async {
        let closing = lock.withLock { () -> Task<Void, Never>? in
            guard open, openings == listening else { return nil }
            (open, talking, next) = (false, false, .anybody)
            closing = Task { [base, speaking] in
                await speaking?.closed()
                await base.stopListening()
            }
            return closing
        }
        await closing?.value
    }

    func speak(_ text: String, voice: String?, locale: String) async throws {
        lock.withLock { readings += 1 }
        defer { lock.withLock { readings -= 1 } }
        try await base.speak(WindowsOverlay.asCalledHere(text), voice: voice, locale: locale)
    }

    func stopSpeaking() async { await base.stopSpeaking() }
}
