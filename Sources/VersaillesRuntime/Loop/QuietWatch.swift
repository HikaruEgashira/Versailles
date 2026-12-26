import Foundation
import VersaillesPlatform

/// Listens for sound of this computer while a question waits, so an answer is known to have been said in silence from its first
/// word. Whatever cannot be read counts as sound.
///
/// With a `silencer`, it also makes that silence: the question is one that only somebody in the room may answer, and over sound
/// nobody could prove to be there. The first sound found is taken away, once, and given back at `end()`. A volume the person
/// raises again meanwhile is theirs.
actor QuietWatch {
    static let interval: Duration = .milliseconds(150)
    /// Longer than "Versailles, pode mandar" takes to say and to be recognized.
    static let answerLength: Duration = .seconds(5)
    /// The loudspeaker's last word is still in the room this long after it.
    static let echoTail: Duration = .milliseconds(500)

    private let playback: any MediaPlaybackProbing
    private let silencer: (any SoundSilencing)?
    private let question: UUID
    private let now: @Sendable () -> ContinuousClock.Instant
    private var lastSound: ContinuousClock.Instant?
    private var watching: Task<Void, Never>?
    /// The question is being read out loud, which the silence would take away too.
    private var isReading: Bool
    private var silencing: Task<SoundSilence, Never>?
    /// Somebody is on a call, whether anything of it is heard here or not.
    private var isInACall = false
    /// The system did not say whether sound plays.
    private var cannotTell = false
    /// The last time somebody was on a call, or nobody could tell that it was not one.
    private var lastCall: ContinuousClock.Instant?
    /// Since when nothing comes out of this computer, by the hand of `silencer`.
    private var silencedAt: ContinuousClock.Instant?
    private var isOver = false

    init(_ playback: any MediaPlaybackProbing, silencer: (any SoundSilencing)? = nil, for question: UUID = UUID(), isReading: Bool = false,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.playback = playback
        self.silencer = silencer
        self.question = question
        self.isReading = isReading
        self.now = now
    }

    /// Whoever asked is gone without saying so: the sound comes back all the same.
    deinit {
        watching?.cancel()
        guard let silencer, silencing != nil, !isOver else { return }
        Task { [question] in await silencer.giveBack(after: question) }
    }

    func start() {
        guard watching == nil, !isOver else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled, await self?.isPlaying() != nil { try? await Task.sleep(for: Self.interval) }
        }
    }

    /// The question was read to its end, or is not read any more.
    func wasRead() { isReading = false }

    /// The question is over: the sound comes back.
    func end() async {
        isOver = true
        watching?.cancel()
        guard silencing != nil else { return }
        await silencer?.giveBack(after: question)
    }

    /// Whether sound is about to be taken away, and what is said before that has to be said again.
    var isAboutToSilence: Bool { silencer != nil && isReading && silencing == nil }

    /// What to tell somebody whose answer the sound that is left does not let count.
    var soundLeft: AnswerSetAside { isInACall ? .mayBeTheCall : cannotTell ? .cannotTell : .mayBeTheComputer }

    /// What there was during an answer that ends now. `began`: the earliest its first word may have been said; without it, the answer is
    /// taken to be as long as one can be. `nothing`: no output played, at any moment from a little before it to now. `mayBeFromACall`:
    /// somebody was on one at any of those moments, which silence alone does not deny.
    func heard(since began: ContinuousClock.Instant? = nil) async -> (nothing: Bool, mayBeFromACall: Bool) {
        // Still playing as it ends: no beginning makes that silence, not even one read wrong.
        let isPlaying = await isPlaying()
        // Whoever mutes a call and says it again is heard at once.
        func reaches(_ last: ContinuousClock.Instant?) -> Bool {
            guard let last else { return false }
            return began.map { $0 < last + Self.echoTail } ?? (now() - last <= Self.answerLength)
        }
        return (!isPlaying && !reaches(lastSound), reaches(lastCall))
    }

    /// Whether nothing played during an answer that ends now. `began`: as in `heard`.
    func wasQuiet(since began: ContinuousClock.Instant? = nil) async -> Bool { await heard(since: began).nothing }

    /// Whether an answer that ends now may have come from the other end of a call. `began`: as in `heard`.
    func mayBeFromACall(since began: ContinuousClock.Instant?) async -> Bool { await heard(since: began).mayBeFromACall }

    /// Whether words that began at `began` were said with the computer silenced for this question.
    func wasSilenced(before began: ContinuousClock.Instant?) async -> Bool {
        await isPlaying()
        guard let began, let silencedAt else { return false }
        return began >= silencedAt + Self.echoTail
    }

    /// Whether sound may be coming out now, once it was taken away if it is to be.
    @discardableResult func isPlaying() async -> Bool {
        let asked = now()
        // First, and with no sound too: a call may be silent just now, or come out where nobody hears it here.
        let call = await playback.isInACall()
        isInACall = call == true
        if call != false { lastCall = now() }
        let sound = await playback.isAnySoundPlaying()
        guard sound != false else { return false }
        lastSound = now()
        cannotTell = sound == nil
        // Something is still heard: this is no silence.
        if let silencedAt, asked > silencedAt { self.silencedAt = nil }
        guard let silencer, !isReading, !isOver else { return true }
        let isFirst = silencing == nil
        let task = silencing ?? Task { [question] in await silencer.silence(for: question) }
        silencing = task
        let silence = await task.value
        if silence == .inACall { isInACall = true }
        guard silence == .silent else { return true }
        // It ended meanwhile, and gave back what was not taken yet.
        if isFirst, isOver { await silencer.giveBack(after: question) }
        // One output is silent now. Another may play on.
        let isLeft = await playback.isAnySoundPlaying() != false
        if isLeft { lastSound = now() } else if isFirst { silencedAt = now() }
        return isLeft
    }
}
