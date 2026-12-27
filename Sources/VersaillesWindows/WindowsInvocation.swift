import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// How the person calls the assistant with their hands: the shortcut held to talk and tapped to type, the bar, and the answer to a
/// question said with the shortcut held. What the Mac's `AppComposition` does between its shortcut, its panel and its session.
///
/// The keys and the bar tell it things on threads of their own, where nothing may wait: what they ask for is in `now`.
public final class WindowsInvocation: @unchecked Sendable {
    private struct Now {
        var state = AgentState.idle
        var field = InvocationField.gone
        /// What was said with the shortcut held is still becoming an answer.
        var answerWaits = false
        /// The shortcut is down for an answer, which waits for the one before it.
        var answerStandsBy = false
        /// What was said could not be taken, and why: said once nothing is going on.
        var toldAtRest: String?
        /// Something said before a question, or over a request, was not heard. Whatever comes meanwhile, it is told at rest too.
        var missedWords = false
    }

    private let host: WindowsUIHost
    private let assembly: WindowsSessionAssembly
    private let now = OSAllocatedUnfairLock(initialState: Now())
    private let hold = OSAllocatedUnfairLock<WindowsHoldToTalk?>(initialState: nil)
    private let unused = OSAllocatedUnfairLock<UnusedInvocation?>(initialState: nil)
    /// The open microphone passes to who holds the shortcut: what ends the hold comes after it, however quick.
    private let joining = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    /// What the keys ask of the answers, one after the other: a release must not run ahead of its press.
    private let turns: AsyncStream<@MainActor @Sendable (WindowsInvocation) -> Void>.Continuation
    private var watching: [Task<Void, Never>] = []
    @MainActor private var answering: HeldAnswer?
    @MainActor private var answersBegun = 0

    /// `isTaken`: the voice test of the setup has the shortcut. `hints`: where it is kept that the person learned to hold it.
    /// `clock`, `sleep`: what tells that nobody used the bar.
    public convenience init(_ host: WindowsUIHost, _ assembly: WindowsSessionAssembly, isTaken: @escaping @Sendable () -> Bool = { false }) {
        self.init(host, assembly, isTaken: isTaken, hints: .standard)
    }

    init(_ host: WindowsUIHost, _ assembly: WindowsSessionAssembly, isTaken: @escaping @Sendable () -> Bool = { false }, hints: UserDefaults,
         clock: any InvocationClock = ContinuousInvocationClock(),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        let (waiting, turns) = AsyncStream<@MainActor @Sendable (WindowsInvocation) -> Void>.makeStream()
        (self.host, self.assembly, self.turns) = (host, assembly, turns)
        let unused = UnusedInvocation(clock: clock, sleep: sleep) { [weak self] in self?.nobodyUsedIt($0) }
        self.unused.withLock { $0 = unused }
        assembly.hearsForTheBar { [unused] in unused.hears($0) }
        assembly.whenClickedElsewhere { [weak self] in self?.clickedElsewhere() }
        assembly.settlesTheAnswer { [weak self] in await self?.settleAnswer() }
        assembly.whenWordsAreMissed { [weak self] in self?.missedWords() }
        host.onInvocationField = { [weak self] in self?.fieldChanged($0) }
        let followed = host.followShortcut(for: assembly, situation: { [weak self] in
            guard let there = self?.situation(isTaken: isTaken()) else { return .init(canHold: false) }
            if there.isTaken, assembly.testsTheName { assembly.shortcutInTheNameTest() }
            // The press may come before the question is told of.
            if there.canAnswer { self?.stopsWaiting() }
            return there
        }, act: { [weak self] in self?.act($0) }, defaults: hints)
        hold.withLock { $0 = followed }
        watching = [Task { [weak self, bus = assembly.eventBus] in
            let events = await bus.subscribe()
            // The shortcut is followed already, and what it began before this was told to nobody.
            if let state = await self?.assembly.currentSession()?.state, state != .idle { self?.changed(to: state) }
            for await event in events {
                if case let .stateChanged(state) = event { self?.changed(to: state) }
            }
        }, Task { @MainActor [weak self] in
            for await turn in waiting { if let self { turn(self) } }
        }]
    }

    deinit { for task in watching { task.cancel() } }

    private var keys: WindowsHoldToTalk? { hold.withLock { $0 } }
    private var limits: UnusedInvocation? { unused.withLock { $0 } }
    var isHolding: Bool { keys?.isHolding ?? false }
    var isSpeaking: Bool { keys?.isSpeaking ?? false }
    /// Another key joined while the bar was opening, or it was only a tap that stopped a request: the bar goes, and nothing listens.
    func endsCalledOff() -> Bool {
        guard keys?.endsCalledOff() == true else { return false }
        limits?.ends()
        host.hideInvocation()
        return true
    }

    // MARK: - The shortcut

    /// On the thread of the keys.
    func situation(isTaken: Bool = false) -> WindowsHoldToTalk.Situation {
        let now = now.withLock { $0 }, hears = assembly.hearsSpeech, isAsked = isAsked(now)
        let overTyping = now.field.isBlank && now.state != .listening
        // The voice test has what is pressed at rest, and so has the test of the name. A question, or a request that goes on, keeps its
        // shortcut.
        let isFree = isFree(now), isListening = now.state == .listening
        return .init(canHold: hears && isFree && (now.field == .gone || overTyping), tapCloses: overTyping,
                     canAnswer: isAsked && assembly.hearsAnswers, answerWaits: now.answerWaits,
                     isTaken: (isTaken || now.field == .gone && assembly.testsTheName) && now.state.isResting,
                     requestGoesOn: hears && !isFree && !isListening && now.state != .awaitingConfirmation && (now.field == .gone || overTyping),
                     isListening: hears && isListening)
    }

    /// Nothing goes on, or only the reading of a reply, which gives way to who speaks: the session still thinks until it was read.
    private func isFree(_ now: Now) -> Bool {
        now.state.isResting || assembly.hearsSpeech && now.state != .awaitingConfirmation && now.state != .listening && assembly.isSpeaking
    }

    private func isAsked(_ now: Now) -> Bool { now.state == .awaitingConfirmation && assembly.uiOverlay?.isAsking != false }

    /// `closing`: what is still opening is told at once, and does not listen first.
    private func onShortcut(closing: Bool = false, _ work: @escaping @Sendable () async -> Void) {
        #if os(Linux)
        if closing { assembly.voiceSession.closes() }
        assembly.voiceSession.hold.enqueue { [self] in
            await work()
            // The event bus can still say "listening" after the tap has closed the microphone.
            if await assembly.currentSession()?.state == .idle {
                now.withLock { if $0.state == .listening { $0.state = .idle } }
            }
        }
        #else
        Task { await work() }
        #endif
    }

    /// On the thread of the keys.
    private func act(_ action: ShortcutHold.Action) {
        switch action {
        case .open, .openInstead:
            limits?.pressed()
            host.showInvocation(focusVoice: true)
            onShortcut { [self] in
                guard let keys else { return }
                if action == .openInstead {
                    await assembly.interrupt(source: .heldShortcut)
                    // Only a tap: it is stopped, and that is all.
                    if endsCalledOff() { return }
                }
                let inTurn = { @Sendable [self, assembly] (turn: @escaping @Sendable () async -> Void) async -> Bool in
                    // One that was stopped before this began, and is still ending, says nothing of what is said now.
                    let before = await assembly.currentSession()?.wasStopped == true
                    if await keys.waits(for: turn) {
                        let isStopped = await assembly.currentSession()?.wasStopped == true
                        return keys.isStillWanted(wasStopped: isStopped && !before)
                    }
                    // Still said, and there is no waiting for its turn: the request asks something, or it was too long.
                    if keys.isSpeaking { missedWords() }
                    return false
                }
                // Pressed again as the microphone was handed over: it listens once more, for that press.
                repeat {
                    guard await assembly.listenForTheBar(held: true, inTurn: inTurn) else { return keys.closed() }
                } while !keys.opened()
            }
        case .join:
            limits?.listens(held: true)
            assembly.lowerTheSound(after: ShortcutHold.tapLimit)
            joining.withLock { $0 = Task { await assembly.joinTheListening() } }
        case .leave:
            assembly.soundMayComeBack()
            Task { [joined = joining.withLock { $0 }] in
                await joined?.value
                await assembly.leaveTheListening()
                limits?.listens(held: false, goesOn: assembly.isConversing)
            }
        case .end(.talk):
            // Before the next press, which may come at once.
            assembly.waitForWords()
            assembly.soundMayComeBack()
            limits?.released()
            onShortcut { [assembly, joined = joining.withLock { $0 }] in
                await joined?.value
                await assembly.finishHeldUtterance()
            }
        case .end(.tap):
            // The field stays, to type in.
            type()
        case .cancel:
            close()
        case .answer:
            let waits = now.withLock { now in
                now.answerStandsBy = now.answerWaits
                now.toldAtRest = nil
                return now.answerWaits
            }
            // Otherwise the answer before still listens to its own words.
            if !waits { assembly.tail.beginAtThePress(at: keys?.moment) }
            assembly.lowerTheSound(after: ShortcutHold.tapLimit)
            turns.yield { $0.beginAnswer() }
        case .endAnswer:
            let standsBy = now.withLock { now in
                defer { if !now.answerStandsBy { now.answerWaits = true } }
                return now.answerStandsBy
            }
            answerCameUp(standsBy: standsBy)
            turns.yield { $0.answering?.release() }
        case .dropAnswer:
            answerCameUp(standsBy: now.withLock { $0.answerStandsBy })
            turns.yield { $0.answering?.drop() }
        case .passThrough:
            assembly.soundMayComeBack()
            turns.yield { $0.answering?.drop() }
            toggle()
        case .none, .reopen, .follow:
            break
        }
    }

    /// What the Mac's menu does, and a tap: closes what is open, stops what is going on, or opens.
    private func toggle() {
        let now = now.withLock { $0 }
        if now.field != .gone || now.state == .listening { return close() }
        if isFree(now) { open() } else { Task { await assembly.interrupt() } }
    }

    /// Listening when there is who hears; to type otherwise.
    public func open() {
        let listens = assembly.hearsSpeech
        host.showInvocation(focusVoice: listens)
        // Over a request it is there to type in: nobody spoke yet.
        if listens { Task { await assembly.listenForTheBar(inTurn: { _ in false }) } }
    }

    private func type() {
        Task { @MainActor in assembly.wakeRequestIsTyped() }
        onShortcut(closing: true) { [assembly] in await assembly.endListening() }
        host.showInvocation(focusVoice: false)
    }

    private func close() {
        keys?.closed()
        limits?.ends()
        host.hideInvocation()
        onShortcut(closing: true) { [assembly] in await assembly.closeTheRequest() }
    }

    /// As on the Mac: what waits for a request goes at once, with what was typed. "Ativar escuta" stays, and so does a request under way.
    private func clickedElsewhere() {
        let now = now.withLock { $0 }
        let hearsARequest = if case .request = assembly.listensFor { now.state == .listening } else { false }
        guard now.field != .gone || hearsARequest, !assembly.isConversing else { return }
        close()
    }

    private func nobodyUsedIt(_ ending: UnusedInvocation.Ending) {
        WindowsTrace.log("bar: closed by itself, \(ending)")
        // A question on the pill is not written over, and "Ativar escuta" ends quietly.
        let wasForARequest = if case .request = assembly.listensFor { !assembly.isConversing } else { false }
        let why: String? = switch ending {
        case .untyped: nil
        case .unheard: wasForARequest ? SpokenMessages.heardNoRequest() : nil
        case .notUnderstood: SpokenMessages.requestNotUnderstood()
        case .neverEnded: SpokenMessages.transcriptionSilent()
        }
        keys?.closed()
        limits?.ends()
        host.hideInvocation()
        Task { await assembly.closeUnused(why) }
    }

    // MARK: - What goes on

    /// What the bar tells of, before the app does its part.
    public func heard(_ action: WindowsUIAction) {
        switch action {
        case .invocationListeningStopped, .invocationTextSubmitted, .stopRequested, .invocationCancelled: keys?.closed()
        default: break
        }
    }

    private func fieldChanged(_ field: InvocationField) {
        let state = now.withLock { now in
            now.field = field
            return now.state
        }
        limits?.field(field)
        guard state != .listening else { return }
        if field == .gone { limits?.ends() } else { limits?.types() }
    }

    private func changed(to state: AgentState) {
        let (before, field, told) = now.withLock { now in
            defer {
                now.state = state
                if state == .idle { (now.toldAtRest, now.missedWords) = (nil, false) }
            }
            // One message at a time: what has to be said again comes first.
            return (now.state, now.field, state != .idle ? nil : now.missedWords ? SpokenMessages.spokeOverARequest() : now.toldAtRest)
        }
        if state == .awaitingConfirmation { stopsWaiting() }
        if state == .listening {
            guard before != .listening else { return }
            switch assembly.listensFor {
            // "Ativar escuta" was asked for by hand, and waits as long for the first request as for the others.
            case let .request(held):
                let goesOn = assembly.isConversing
                // The shortcut may be up already: it opens in a moment, and this is told after it.
                limits?.listens(held: held, isDown: held && keys?.isHolding == true, goesOn: goesOn,
                                limit: goesOn ? WakeSettings.load().listeningDuration : InvocationConfiguration.defaultIdleTimeout)
            case .answer: limits?.listens(held: false, limit: Self.timeToAnswer)
            // The open conversation closes by itself.
            case .conversation: limits?.ends()
            }
            // It listens on to a sentence that ran in part: the person is talking already.
            if assembly.isMidRequest { limits?.hears(.userSpeechStarted) }
        } else if field != .gone {
            limits?.types()
        } else {
            limits?.ends()
        }
        if let told { say(told) }
    }

    /// As long as the microphone that goes on after a request, or what an unused one has.
    private static var timeToAnswer: Duration {
        let settings = WakeSettings.load()
        return settings.followUpEnabled ? settings.listeningDuration : InvocationConfiguration.defaultIdleTimeout
    }

    // MARK: - An answer with the shortcut held

    /// Nothing is cancelled: the question stays until what is said answers it.
    @MainActor private func beginAnswer() {
        guard let session = assembly.currentSession() else { return }
        let previous = answering
        answersBegun += 1
        let number = answersBegun
        let answer = HeldAnswer(session: session, voice: { [assembly] in try await assembly.makeAnswerVoice() }, opensLate: { [now, assembly] in
            now.withLock { $0.answerStandsBy = false }
            assembly.tail.beginAtThePress()
        }, show: { [assembly] in assembly.uiOverlay?.showAnswerWords($0) }, ended: { [weak self] in self?.answerEnded($0, number: number) })
        answering = answer
        answer.begin(after: previous)
    }

    @MainActor private func settleAnswer() async { await answering?.settle() }
    @MainActor var isAnswering: Bool { answering != nil }

    /// `standsBy`: it never got to listen, and the one before it is left as it was.
    private func answerCameUp(standsBy: Bool) {
        assembly.soundMayComeBack()
        if !standsBy { assembly.tail.endAtTheRelease(at: keys?.moment) }
    }

    @MainActor private func answerEnded(_ ending: HeldAnswer.Ending, number: Int) {
        // Another press took its place already: the microphone is that one's.
        if number == answersBegun {
            assembly.soundMayComeBack()
            answering = nil
            now.withLock { ($0.answerWaits, $0.answerStandsBy) = (false, false) }
        }
        switch ending {
        case .taken, .dropped: break
        case let .request(said): Task { await assembly.run(said) }
        case .expired: sayAtRest(SpokenMessages.questionExpired())
        }
    }

    /// The person spoke, or called, over a request that went on.
    private func missedWords() {
        if atRest({ $0.missedWords = true }) { say(SpokenMessages.spokeOverARequest()) }
    }

    /// What waits its turn to be heard is no answer to a question that came up after it.
    private func stopsWaiting() { if keys?.stopsWaiting() == true { missedWords() } }

    private func sayAtRest(_ message: String) {
        if atRest({ $0.toldAtRest = message }) { say(message) }
    }

    /// Whether nothing goes on now. Otherwise `later` keeps what to say.
    private func atRest(_ later: @Sendable (inout Now) -> Void) -> Bool {
        now.withLock { now in
            if !now.state.isResting { later(&now) }
            return now.state.isResting
        }
    }

    private func say(_ message: String) {
        Task { await assembly.overlay.show(state: .interrupted, detail: message) }
    }
}

extension AgentState {
    /// Nothing is going on.
    var isResting: Bool { [.idle, .interrupted, .error].contains(self) }
}
