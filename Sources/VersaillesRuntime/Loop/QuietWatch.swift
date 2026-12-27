import Foundation
import VersaillesPlatform

/// Listens for sound of this computer, and for somebody on a call, while a question waits: what there was during an answer is known
/// from before its first word to its last (`during`).
///
/// With a `silencer`, it also makes silence: over sound nobody could prove to be in the room. The first sound found is taken away, and
/// given back at `end()`. So is one that comes out of another output after that, and the music that is left when a call is over; a volume
/// the person raises again meanwhile is theirs (`SoundSilencing`).
actor QuietWatch {
    static let interval: Duration = .milliseconds(150)
    /// Not looking for longer than this, a whole "sim" may have been played and be over.
    static let longestPause: Duration = .milliseconds(500)
    /// The loudspeaker's last word is still in the room this long after it.
    static let echoTail: Duration = .milliseconds(500)

    private let playback: any MediaPlaybackProbing
    private let silencer: (any SoundSilencing)?
    private let question: UUID
    private let interval: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private var sounds: SignHistory
    private var calls: SignHistory
    private var watching: Task<Void, Never>?
    /// The last look, behind which the next one waits: what they see is told in the order it was seen.
    private var looking: Task<Void, Never>?
    /// The question is being read out loud, which the silence would take away too.
    private var isReading: Bool
    private var hasSilenced = false
    /// What came of the last try to silence; nil when there is something new to try it on.
    private var silence: SoundSilence?
    private var isOver = false

    init(_ playback: any MediaPlaybackProbing, silencer: (any SoundSilencing)? = nil, for question: UUID = UUID(), isReading: Bool = false,
         every interval: Duration = QuietWatch.interval, longestPause: Duration = QuietWatch.longestPause,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.playback = playback
        self.silencer = silencer
        self.question = question
        self.isReading = isReading
        self.interval = interval
        self.now = now
        sounds = SignHistory(longestPause: longestPause)
        calls = SignHistory(longestPause: longestPause)
    }

    /// Whoever asked is gone without saying so: the sound comes back all the same.
    deinit {
        watching?.cancel()
        guard let silencer, hasSilenced, !isOver else { return }
        Task { [question] in await silencer.giveBack(after: question) }
    }

    /// `lifetime`: nobody looks after that. Without it, until `end()`.
    func start(for lifetime: Duration? = nil) {
        guard watching == nil, !isOver else { return }
        let last = lifetime.map { now() + $0 }
        watching = Task { [weak self, interval, now] in
            while !Task.isCancelled, last.map({ now() < $0 }) ?? true, await self?.look() != nil { try? await Task.sleep(for: interval) }
        }
    }

    /// The question was read to its end, or is not read any more.
    func wasRead() { isReading = false }

    /// The question is over: the sound comes back.
    func end() async {
        isOver = true
        watching?.cancel()
        guard hasSilenced else { return }
        await silencer?.giveBack(after: question)
    }

    /// Whether sound is about to be taken away, and what is said before that has to be said again.
    var isAboutToSilence: Bool { silencer != nil && isReading && !hasSilenced }

    /// What there was during words said just now, or some time ago, as far as somebody looked.
    func during(_ span: SpeechSpan) async -> (sound: AnswerGate.Sign, call: AnswerGate.Sign) {
        await look()
        return (sounds.during(span), calls.during(span))
    }

    /// What keeps an answer said now from counting; nil when nothing does.
    func obstacle() async -> AnswerSetAside? {
        await look()
        if calls.last == .yes { return .mayBeTheCall }
        if sounds.last == .yes { return .mayBeTheComputer }
        if calls.last == .unknown { return .onlyWithTheShortcut }
        return sounds.last == .no && calls.last == .no ? nil : .cannotTell
    }

    /// Looks once more, after any look still under way, and takes the sound away if it is to be.
    func look() async {
        let before = looking
        let look = Task {
            await before?.value
            await lookNow()
        }
        looking = look
        await look.value
    }

    private func lookNow() async {
        // First, and with no sound too: a call may be silent just now, or come out where nobody hears it here.
        var asked = now()
        var call = AnswerGate.Sign(await playback.isInACall())
        // The call kept the sound as it was. With nobody on it any more, what is left may be taken away.
        if call == .no, silence == .inACall || silence == .impossible && calls.last != .no { silence = nil }
        let calledAt = (asked, now())
        defer { calls.note(call, asked: calledAt.0, answered: calledAt.1) }
        asked = now()
        let sound = AnswerGate.Sign(await playback.isAnySoundPlaying())
        sounds.note(sound, asked: asked, answered: now())
        guard sound != .no else { return }
        // Something is heard again: this is no silence. It may come out of an output that was not in use then.
        if silence == .silent { silence = nil }
        guard let silencer, !isReading, !isOver, silence == nil else { return }
        // The sound of a call, or of what may be one, is left as it is.
        let came: SoundSilence
        switch call {
        case .yes: came = .inACall
        case .unknown, .unseen: came = .impossible
        case .no:
            hasSilenced = true
            came = await silencer.silence(for: question)
        }
        silence = came
        // It went on until now, however long that took.
        sounds.note(sound, asked: asked, answered: now())
        if came == .inACall { call = .yes }
        // It ended meanwhile, and gave back what was not taken yet.
        if isOver { return await silencer.giveBack(after: question) }
        guard came == .silent else { return }
        // One output is silent now. Another may play on.
        asked = now()
        sounds.note(AnswerGate.Sign(await playback.isAnySoundPlaying()), asked: asked, answered: now())
    }
}

/// What was seen of one thing, look after look.
struct SignHistory {
    typealias Instant = ContinuousClock.Instant
    /// Looks one after another that saw the same.
    private struct Stretch {
        let sign: AnswerGate.Sign
        let from: Instant
        var to: Instant
    }

    /// With more than this between two looks, nobody knows what came and went.
    let longestPause: Duration
    private var stretches: [Stretch] = []

    init(longestPause: Duration) { self.longestPause = longestPause }

    var last: AnswerGate.Sign { stretches.last?.sign ?? .unseen }

    /// A look takes a moment: silence is sure of when it was asked for, and anything else may be of the whole of it.
    mutating func note(_ sign: AnswerGate.Sign, asked: Instant, answered: Instant) {
        let seen = sign == .no ? asked : answered
        if let last = stretches.last, last.sign == sign, asked - last.to <= longestPause {
            stretches[stretches.count - 1].to = max(last.to, seen)
        } else {
            stretches.append(Stretch(sign: sign, from: asked, to: seen))
        }
    }

    /// What there was during `span`. What began after its end, or was over before it by more than `SpeechSpan.slack`, had nothing to do
    /// with it; when nobody looked at the right moment, nobody knows.
    func during(_ span: SpeechSpan) -> AnswerGate.Sign {
        guard let began = span.began, let from = span.soundFrom, let first = stretches.first, first.from <= began else { return .unseen }
        var found: Set<AnswerGate.Sign> = []
        for (index, stretch) in stretches.enumerated() {
            let before = index > 0 ? stretches[index - 1] : nil, after = index + 1 < stretches.count ? stretches[index + 1] : nil
            // It may have begun as soon as nothing was last seen, and have gone on until nothing was seen again.
            if let before, before.to >= span.end { break }
            if let before, stretch.from - before.to > longestPause, stretch.from > from { found.insert(.unseen) }
            if stretch.to >= from || after.map({ $0.from > began }) ?? true { found.insert(stretch.sign) }
        }
        // Nobody has looked since.
        if let last = stretches.last, last.to < span.end, span.end - last.to > longestPause { found.insert(.unseen) }
        return [.yes, .unseen, .unknown].first(where: found.contains) ?? .no
    }
}
