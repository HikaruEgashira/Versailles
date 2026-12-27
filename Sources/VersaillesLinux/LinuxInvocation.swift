import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// How the field of the bar is. Never what is written in it.
enum InvocationField: String, Decodable, Sendable {
    /// Nothing in it, with the keyboard.
    case blank
    /// Typed into, and there is still nothing to read in it.
    case touched
    /// Nothing in it, and the keyboard is in another window.
    case left
    case written
    /// The bar is closed.
    case gone

    var isBlank: Bool { self == .blank || self == .touched || self == .left }
}

/// What the open bar is for, a request or the answer to the question on the screen, and until when: `WindowsInvocation`, and what it
/// asks to be told.
final class LinuxInvocation: Sendable {
    struct State {
        /// It has the assembly, and both last as long as the app.
        var hands: WindowsInvocation?
        /// What was said holding the shortcut is over and not yet text.
        var waitsForWords = false
        var session = AgentState.idle
        /// ``LinuxVoiceSession/locks`` when the last answer began to be heard.
        var answerLocks = 0
        /// Whoever counts how long the microphone waits.
        var hears: (@Sendable (VoiceEvent) -> Void)?
        var clickedElsewhere: (@Sendable () -> Void)?
        /// Tells the person that a request was in the way of what they said.
        var missedWords: (@Sendable () -> Void)?
        /// Ends the answer being said, before the session that asked goes.
        var settlesTheAnswer: (@Sendable () async -> Void)?
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    /// Held while the hands are made, which use `state`.
    let making = NSLock()
}

// What `WindowsInvocation` asks of the session, by the names it has there.
extension WindowsSessionAssembly {
    private var invocation: OSAllocatedUnfairLock<LinuxInvocation.State> { voiceSession.invocation.state }

    /// The shortcut and the bar, from the first session on.
    func followTheHands() {
        guard let uiHost else { return }
        // The first press and the first session may come together.
        voiceSession.invocation.making.withLock {
            guard invocation.withLock({ $0.hands }) == nil else { return }
            let hands = WindowsInvocation(uiHost, self)
            invocation.withLock { $0.hands = hands }
            // Let go before what was said is for anybody, only a tap or another key are waiting: with something said, it still has to be kept.
            voiceSession.hold.takesAPress { [weak hands, listening] in
                guard let hands, hands.isHolding else { return false }
                return !hands.isSpeaking || listening.keepsTheHold
            }
        }
    }

    /// The keys of the shortcut moved.
    func keys(_ phase: ShortcutPhase, at time: UInt64) {
        guard let uiHost, let presence = voiceSession.presence else { return }
        // The setup's test by speaking has the shortcut: no request begins by it.
        if voiceSession.settings?.takeShortcutIfSpokenTest(phase, at: time) == true { return }
        followTheHands()
        voiceSession.hold.keys(phase, at: time, for: uiHost) { [voiceSession] in
            voiceSession.isPresent(since: presence) && voiceSession.follows(phase)
        }
    }

    /// Another key joined while the bar was opening: it closes, and the keys are free.
    func endsCalledOff() -> Bool { invocation.withLock { $0.hands }?.endsCalledOff() ?? false }

    func noteSession(_ state: AgentState) {
        invocation.withLock {
            $0.session = state
            if state != .listening { $0.waitsForWords = false }
        }
    }

    /// The shortcut came up: what was said with it is still to become words, if anything listened.
    func waitForWords() { invocation.withLock { $0.waitsForWords = $0.session == .listening } }
    /// Another press must not take the microphone of the request held before it.
    var isWaitingForWords: Bool { invocation.withLock { $0.waitsForWords } }
    /// The release ends a held request through the same recognizer as the press.
    public func finishHeldUtterance() async {
        waitForWords()
        await voiceOfTheSession?.finishUtterance()
    }

    func hearsForTheBar(_ heard: @escaping @Sendable (VoiceEvent) -> Void) { invocation.withLock { $0.hears = heard } }
    func whenClickedElsewhere(_ clicked: @escaping @Sendable () -> Void) { invocation.withLock { $0.clickedElsewhere = clicked } }
    func whenWordsAreMissed(_ tell: @escaping @Sendable () -> Void) { invocation.withLock { $0.missedWords = tell } }
    func missedWords() { invocation.withLock { $0.missedWords }?() }
    func settlesTheAnswer(_ settle: @escaping @Sendable () async -> Void) { invocation.withLock { $0.settlesTheAnswer = settle } }
    func answerSettles() async { await invocation.withLock { $0.settlesTheAnswer }?() }

    /// A question may be answered by voice with the shortcut held.
    var hearsAnswers: Bool { hearsHere }
    /// A reply is being read aloud, or a question.
    var isSpeaking: Bool { voiceOfTheSession?.isSpeaking ?? false }
    /// What the microphone of the request was last opened for.
    var listensFor: CalledVoiceIO.Reason { voiceOfTheSession?.listensFor ?? .conversation }
    /// It listens until it is told otherwise ("Ativar escuta").
    var isConversing: Bool { voiceOfTheSession?.isUntilTold ?? false }
    /// A part of a sentence ran, and the person may still be saying the rest.
    var isMidRequest: Bool { voiceOfTheSession?.isMidRequest ?? false }
    /// PORT: "Testar se ele me ouve", in Settings.
    var testsTheName: Bool { false }
    func shortcutInTheNameTest() {}
    /// Here the session that is told the name is the one of every request, and has nothing to give back.
    func wakeRequestIsTyped() {}
    func wakeRequestMicrophoneNotNeeded() {}

    /// Starts loading the model while the person presses the shortcut and speaks.
    func prepareVoiceForListening() async { parakeetInUse()?.prepare() }

    /// The person speaks now, or in `delay` if they still hold the shortcut then.
    func lowerTheSound(after delay: Duration) { listeningVolume.listeningBegan(after: delay) }
    func soundMayComeBack() { listeningVolume.listeningEnded() }

    /// The shortcut went down with the microphone open: what it hears is a request made with the shortcut, and only the release ends it.
    func joinTheListening() async {
        await voiceOfTheSession?.joins()
        // The microphone left open after a request counts its time down no more, and says that it listens.
        guard voiceSession.openWindow.closed(), let uiOverlay, await currentSession()?.state == .listening else { return }
        uiOverlay.hideOpenMicrophone()
        await uiOverlay.show(state: .listening, detail: nil)
    }
    /// The keys were for something else.
    func leaveTheListening() async { await voiceOfTheSession?.leaves() }

    /// The bar closed, by hand or by itself: what runs of a sentence still being said stops too, as on the Mac.
    func closeTheRequest(byItself: Bool = false) async {
        await endListening()
        await voiceOfTheSession?.live?.leave(byItself: byItself)
    }

    /// The microphone closes by itself, and the pill says why when there is something to say. Not over what came meanwhile.
    func closeUnused(_ why: String?) async {
        await closeTheRequest(byItself: true)
        guard let why, await currentSession()?.state == .idle else { return }
        await overlay.show(state: .interrupted, detail: why)
    }

    /// The microphone of an answer, beside a session whose own may be closed. A yes never leaves this computer to be understood.
    @MainActor func makeAnswerVoice() async throws -> any InvocationVoiceControlling {
        guard hearsHere, let engine = parakeetInUse() else { throw VersaillesError.unsupported("no recognizer on this computer") }
        guard let present = voiceSession.presence else { throw CancellationError() }
        invocation.withLock { $0.answerLocks = present }
        return await InvocationVoiceAdapter(pipeline: VoicePipeline(dependencies: .init(
            audioInput: listening.requests,
            speechToText: HeardSinceTheLock(base: ParakeetOnlyHere(hear: engine.read), presence: { [voiceSession] in voiceSession.presence }),
            hostTime: { WindowsAudioInput.hostTimeNanos() }, releasedAt: { [tail] in tail.releasedAt }, onTheirWay: onTheirWay)))
    }

    /// Words said to a question with the shortcut held, and that are a request already. Not after the screen locked meanwhile.
    func run(_ said: Transcript) async {
        let locks = invocation.withLock { $0.answerLocks }
        await LinuxVoiceSession.$asked.withValue(locks) { await currentSession()?.runTurn(transcript: said) }
    }
}
