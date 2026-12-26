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
    private let lock = NSLock()
    private var opening = Next.answer
    private var called = RequestOrigin.shortcut
    private var next = Next.anybody
    private var open = false
    /// The shortcut came up, and the microphone closed by itself.
    private var closedItself = false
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
    /// The person asked to be listened to until told otherwise.
    private var untilTold = false
    private var reason = Reason.answer
    /// The presses whose microphone is on its way, by how it is held.
    private var pressing: [Bool] = []
    /// Replies being read aloud.
    private var readings = 0
    /// Told of everything that went on to the session.
    private let heard: (@Sendable (VoiceEvent) -> Void)?
    /// Told of the words of the open conversation, and of the ones left alone.
    private let hears: (@Sendable (WakeHearing) -> Void)?

    init(_ base: any WindowsRequestVoice, soundPlaying: @escaping @Sendable () async -> Bool = { false },
         isRequest: @escaping @Sendable (_ words: String, _ soundPlaying: Bool) async -> Bool = { _, _ in true },
         measure: @escaping @Sendable (Transcript) async -> MeasuredVoice? = { _ in nil },
         isItsTargetHere: @escaping @Sendable (_ words: String, MeasuredVoice) async -> Bool = { _, _ in false },
         wordsCount: @escaping @Sendable () -> Bool = { true },
         names: @escaping @Sendable () -> [String] = { WakeSettings.load().phrases },
         heard: (@Sendable (VoiceEvent) -> Void)? = nil,
         hears: (@Sendable (WakeHearing) -> Void)? = nil,
         recognizer: HeardSinceTheLock? = nil) {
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
        let held: Bool
        init(_ origin: RequestOrigin, held: Bool) { (self.origin, self.held) = (.init(initialState: origin), held) }
        func take() -> RequestOrigin? {
            origin.withLock {
                defer { $0 = nil }
                return $0
            }
        }
    }
    @TaskLocal private static var press: Press?

    /// The person pressed the button, or said the name: a conversation starts, and the microphone that `open` opens is for their
    /// request. No other is, that opens meanwhile or after it. `held`: until `finishUtterance`, whatever the pauses. `untilTold`: "Ativar
    /// escuta".
    func press<Failure>(by origin: RequestOrigin = .shortcut, held: Bool = false, untilTold: Bool = false,
                        _ open: () async throws(Failure) -> Void) async throws(Failure) {
        lock.withLock {
            (conversing, self.untilTold) = (true, untilTold)
            pressing.append(held)
        }
        defer { lock.withLock { _ = pressing.firstIndex(of: held).map { pressing.remove(at: $0) } } }
        let press = Press(origin, held: held)
        let result = await Self.$press.withValue(press) { () async -> Result<Void, Failure> in
            do throws(Failure) { return .success(try await open()) } catch { return .failure(error) }
        }
        _ = press.take()
        try result.get()
    }
    /// The request came with the name: the conversation starts after it.
    func converse() { lock.withLock { conversing = true } }
    /// The next microphone to open goes on with the conversation.
    func goOn() { lock.withLock { opening = .anybody } }
    func endConversation() { lock.withLock { (conversing, untilTold) = (false, false) } }
    /// The shortcut came up: what was said until then is the request.
    func finishUtterance() async { await base.finishUtterance() }
    /// A confirmation waits for its yes or no.
    func setAsking(_ value: Bool) { lock.withLock { asking = value } }

    var isConversing: Bool { lock.withLock { conversing } }
    var isUntilTold: Bool { lock.withLock { conversing && untilTold } }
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
    /// After a request made with the shortcut held it is closed, and the session opens another one for the answer to its question.
    var isListening: Bool { lock.withLock { open && !closedItself } }
    /// Somebody is in the middle of a sentence.
    var isHearing: Bool { lock.withLock { open && talking } }

    var events: AsyncStream<VoiceEvent> {
        let (events, passed) = AsyncStream<VoiceEvent>.makeStream()
        let forwarding = Task { [source = base.events, weak self] in
            for await event in source {
                guard let self else { break }
                guard let event = await pass(event) else { continue }
                passed.yield(event)
                heard?(event)
            }
            passed.finish()
        }
        passed.onTermination = { _ in forwarding.cancel() }
        return events
    }

    /// Before the session gets the words: what it asks about them may need another microphone at once.
    private func noteWhetherItClosed() async {
        let before = lock.withLock { openings }
        guard await !base.isListeningNow else { return }
        // Not of the next one, which may be on its way.
        lock.withLock { if openings == before { closedItself = true } }
    }

    private func pass(_ event: VoiceEvent) async -> VoiceEvent? {
        switch event {
        case .userSpeechStarted:
            let playing = await soundPlaying()
            lock.withLock { (talking, heardSound) = (true, playing) }
            return event
        case .endpointReached:
            await noteWhetherItClosed()
            lock.withLock { talking = false }
            return event
        case let .transcript(transcript):
            if transcript.isFinal { await noteWhetherItClosed() }
            // Before they are judged, too: the request the person asks for now is still to come.
            guard recognizer?.has(transcript) != false, let heard = await judged(transcript), recognizer?.has(transcript) != false else { return nil }
            guard TextNormalizer.normalize(heard.text).isEmpty || wordsCount() else { return nil }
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
        let (saidFor, answers, called, overSound) = lock.withLock {
            defer { if heard.isFinal { next = .anybody } }
            return (next, asking, self.called, heardSound)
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
        if answers, ConfirmationMatcher.isAnswer(heard.text) { return transcript }
        let playsNow = await soundPlaying()
        let playing = lock.withLock { heardSound } || playsNow
        if playing { transcript.measured = await measure(said) }
        // Said by somebody in the room, words are judged as in silence.
        var isAsked = false
        if transcript.measured != .loudspeaker { isAsked = await isRequest(heard.text, playing && transcript.measured?.isSomebodyNear != true) }
        if !isAsked, await hasItsTarget(transcript) { (isAsked, transcript.isJudgedRequest) = (true, true) }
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

    private func hasItsTarget(_ said: Transcript) async -> Bool {
        guard let measured = said.measured, measured.isInDoubt, await isRequest(said.text, false) else { return false }
        return await isItsTargetHere(said.text, measured)
    }

    var errors: AsyncStream<VersaillesError> {
        let (errors, passed) = AsyncStream<VersaillesError>.makeStream()
        let forwarding = Task { [source = base.errors, weak self] in
            for await error in source {
                // Only who hears after a request says this of a microphone the person asked for: the request was heard and goes on, and
                // that microphone just closes.
                let isAfterTheRequest = error == OnlyTheRequestLeaves.nobodyHears && self?.lock.withLock { self?.isAsked } == true
                self?.failed()
                if !isAfterTheRequest { passed.yield(error) }
            }
            passed.finish()
        }
        passed.onTermination = { _ in forwarding.cancel() }
        return errors
    }

    /// The microphone or the recognizer died: it does not open again by itself.
    private func failed() { lock.withLock { (open, talking, conversing, untilTold) = (false, false, false, false) } }

    func startListening(locale: String, format: AudioFormat) async throws {
        let press = Self.press, origin = press?.take(), held = origin != nil && press?.held == true
        let isAsked = lock.withLock {
            next = origin == nil ? opening : .request
            reason = origin != nil ? .request(held: held) : opening == .anybody ? .conversation : .answer
            // Opened by nobody else: the session itself, for the answer to what it just asked.
            opening = .answer
            called = origin ?? called
            (open, closedItself) = (true, false)
            // After the name, whose words they are is only known at the end.
            isAsked = origin == .shortcut
            return isAsked
        }
        let presence = recognizer?.presence ?? { 0 }
        guard let present = presence() else {
            failed()
            throw CancellationError()
        }
        let (mine, closing) = lock.withLock {
            openings += 1
            return (openings, closing)
        }
        await closing?.value
        do {
            await base.setManualEndpointing(held)
            try await OnlyTheRequestLeaves.$isAsked.withValue(isAsked) { try await base.startListening(locale: locale, format: format) }
            // The person stopped it or the screen locked while it opened, with nothing open yet to close.
            if presence() != present || lock.withLock({ openings == mine && !open }) {
                if lock.withLock({ openings == mine }) { await base.stopListening() }
                throw CancellationError()
            }
            lock.withLock { if openings == mine { closedItself = false } }
        } catch {
            if lock.withLock({ openings == mine }) { failed() }
            throw error
        }
    }

    func stopListening() async {
        lock.withLock { (open, talking, next) = (false, false, .anybody) }
        await base.stopListening()
    }

    /// The listening that is open, for ``stopListening(_:)``.
    var listening: Int? { lock.withLock { open ? openings : nil } }

    /// Only that one: another may have opened since. The next waits for this to end, and is not closed by it.
    func stopListening(_ listening: Int) async {
        let closing = lock.withLock { () -> Task<Void, Never>? in
            guard open, openings == listening else { return nil }
            (open, talking, next) = (false, false, .anybody)
            closing = Task { [base] in await base.stopListening() }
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
