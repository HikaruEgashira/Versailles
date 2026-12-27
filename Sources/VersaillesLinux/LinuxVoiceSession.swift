import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What the voice keeps between sessions.
final class LinuxVoiceSession: Sendable {
    let hold = LinuxHoldToTalk()
    let invocation = LinuxInvocation()
    let openWindow = LinuxOpenWindow()

    private struct State {
        var isAway = false
        var locks = 0
        /// So far, and the ones whose microphone is on its way.
        var presses = 0, opening = 0
        /// How many times the person closed what listens, or was about to.
        var closings = 0
        /// ``closings`` as the shortcut went down, until its request begins.
        var keysDown: Int?
        /// The shortcut went down with somebody here, and did not come up yet.
        var isFollowed = false
        var lastOpening: Task<Bool, Never>?
        /// Closes what was open as the screen locked.
        var leaving: Task<Void, Never>?
        var limit = Duration.seconds(10)
        var test: (any AudioInput & AnyObject)?
        weak var settings: WindowsSettings?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Takes the shortcut for the setup's test, and shows what the test in Settings hears.
    var settings: WindowsSettings? { state.withLock { $0.settings } }
    func joins(_ settings: WindowsSettings) { state.withLock { $0.settings = settings } }

    /// The screen is locked: no microphone opens, whoever asks.
    var isAway: Bool { presence == nil }
    /// How many times it was: what was asked before one of them is not done after it.
    var locks: Int { state.withLock { $0.locks } }
    /// ``locks``, or nil while it is.
    var presence: Int? { state.withLock { $0.isAway ? nil : $0.locks } }
    /// ``locks`` when the request under way was said, if that was before it began. Only around the request: a task that outlives it
    /// would be refused after the next lock.
    @TaskLocal static var asked: Int?
    /// Somebody is here, and nobody locked the screen since `asked`. The session asks it as it begins and before what it does
    /// (`SessionCoordinator.Dependencies.confirmPresent`).
    func isPresent(since asked: Int? = LinuxVoiceSession.asked) -> Bool {
        presence.map { asked == nil || asked == $0 } ?? false
    }

    /// Returns the microphone of the test in Settings, for whoever locks to close.
    func leave() -> (any AudioInput)? {
        // What is held is over, and its release may never come.
        defer {
            hold.isHeard()
            invocation.state.withLock { $0.hands }?.heard(.invocationCancelled)
        }
        return state.withLock {
            ($0.isAway, $0.locks, $0.closings) = (true, $0.locks + 1, $0.closings + 1)
            defer { $0.test = nil }
            return $0.test
        }
    }

    /// `close` ends what the lock found open. The next press waits for it: late, it would close the microphone of that press.
    func leaves(_ close: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            state.leaving = Task { [before = state.leaving] in
                await before?.value
                await close()
            }
        }
    }

    func comeBack() { state.withLock { $0.isAway = false } }

    /// The person asks with the key, and until ``pressIsOver()`` their microphone is on its way. What was heard before it is no part of
    /// the request.
    /// `tail`: nil when who followed the keys told it already. Returns ``closings`` as the person asked.
    @discardableResult
    func pressBegins(_ tail: MicrophoneTail?) -> Int {
        defer { hold.isHeard() }
        return state.withLock {
            ($0.presses, $0.opening) = ($0.presses + 1, $0.opening + 1)
            tail?.beginAtThePress()
            guard tail == nil, let keysDown = $0.keysDown else { return $0.closings }
            $0.keysDown = nil
            return keysDown
        }
    }
    func pressIsOver() { state.withLock { $0.opening -= 1 } }
    /// Its microphone did not open, for a request is in the way, and it is still to: another ``opens(_:gaveUp:)`` comes, or ``pressIsOver()``.
    func pressGoesOn() { state.withLock { $0.opening += 1 } }
    /// How long a microphone may be on its way: the key of a service or the speakers may never answer.
    func opensWithin(_ limit: Duration) { state.withLock { $0.limit = limit } }
    var isOpening: Bool { state.withLock { $0.opening > 0 } }
    var presses: Int { state.withLock { $0.presses } }

    /// The person closed the bar, typed or asked it to stop: what is still opening is not to listen.
    func closes() { state.withLock { $0.closings += 1 } }
    /// Nobody closed it since the person asked, when there were `closings`.
    func isStillAsked(_ closings: Int) -> Bool { state.withLock { $0.closings == closings } }
    /// Another press has its microphone on its way, or open and waiting.
    var isPressedAgain: Bool { hold.isPressed || state.withLock { $0.opening > 1 } }

    /// Whether the keys are to be followed. Nothing is done of a press behind the locked screen, nor of its release, which may come
    /// after it. Nor of a release after another key joined: the press was already called off.
    func follows(_ phase: ShortcutPhase) -> Bool {
        state.withLock {
            if phase == .pressed { ($0.isFollowed, $0.keysDown) = (!$0.isAway, $0.isAway ? nil : $0.closings) }
            defer { if phase != .pressed { $0.isFollowed = false } }
            return $0.isFollowed
        }
    }

    /// One microphone opens at a time, in the order they were asked for. Whether the last of them listens: with the shortcut pressed
    /// again meanwhile, what the keys do is for that one.
    /// One that takes too long is cancelled, `gaveUp` closes what it opened, and the next one has its turn.
    func opens(_ open: @escaping @Sendable () async -> Bool, gaveUp: @escaping @Sendable () async -> Void) async -> Bool {
        var last = state.withLock { state in
            let opening = Task { [before = state.lastOpening, limit = state.limit, self] in
                _ = await before?.value
                defer { pressIsOver() }
                if let leaving = self.state.withLock({ $0.leaving }) {
                    _ = await isDone(within: limit) { await leaving.value; return true }
                }
                if let listens = await isDone(within: limit, open) { return listens }
                await gaveUp()
                return false
            }
            state.lastOpening = opening
            return opening
        }
        while true {
            let listens = await last.value
            guard let next = state.withLock({ $0.lastOpening }), next != last else { return listens }
            last = next
        }
    }

    /// For a call by the name, whose request may begin before now: `begin` says from when. False: the person pressed the key since
    /// `presses`, and that microphone would give what only this computer may hear.
    func nameGoesFirst(since presses: Int, _ begin: () -> Void) -> Bool {
        state.withLock {
            guard $0.opening == 0, $0.presses == presses, !hold.isPressed else { return false }
            begin()
            return true
        }
    }

    /// False: nobody is there to see that the microphone is open.
    func testBegins(with microphone: any AudioInput & AnyObject) -> Bool {
        state.withLock {
            guard !$0.isAway else { return false }
            $0.test = microphone
            return true
        }
    }

    /// Nobody closed it since: not the lock, nor the person, nor another test in its place.
    func isTest(_ microphone: any AudioInput & AnyObject) -> Bool { state.withLock { $0.test === microphone } }
    func testEnded(_ microphone: any AudioInput & AnyObject) { state.withLock { if $0.test === microphone { $0.test = nil } } }
    /// For the person to close it.
    func takeTest() -> (any AudioInput)? {
        state.withLock {
            defer { $0.test = nil }
            return $0.test
        }
    }
}

/// The microphone of the session. Behind a locked screen it does not open, whoever asks and however late: a recognizer may take a
/// while to get ready, and the screen lock meanwhile.
struct MicrophoneWhileHere: AudioInput {
    let base: any AudioInput
    let isAway: @Sendable () -> Bool

    var level: AsyncStream<Float> { base.level }
    var latency: Duration { base.latency }
    func start(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        guard !isAway() else { throw CancellationError() }
        return try await base.start(configuration)
    }
    func stop() async { await base.stop() }
}

// The voice of the session: what hears and says the answers, and what the person does with them.
extension WindowsSessionAssembly {
    // MARK: - In a session

    func connectVoice(to dependencies: inout SessionCoordinator.Dependencies) {
        dependencies.measureVoice = { [weak self] in await self?.whoSaid($0, at: $1) }
        dependencies.voiceFailureMessage = { LinuxSpeech.whyItFailed($0) }
        dependencies.sound = listeningVolume
        dependencies.soundSilencer = listeningVolume
        dependencies.hostTime = { WindowsAudioInput.hostTimeNanos() }
        // Behind a locked screen no microphone opens and no request begins.
        dependencies.confirmPresent = { [voiceSession] in voiceSession.isPresent() }
    }

    /// What the voice decides of a session besides its ports.
    func connectVoice(to configuration: inout SessionCoordinatorConfiguration) {
        // The microphone of a question opens by itself. With nobody on this computer to hear it, the question stays written.
        configuration.reopenListeningOnAsk = hearsHere
    }

    /// The voice of one session, and what listens beside it while a request runs.
    func makeVoice(over registry: ProviderRegistry) async -> (voice: CalledVoiceIO, stopListener: StopOnlyListener?) {
        let reserve = await registry.speechToTextProvider(), parakeet = parakeetInUse()
        let local = parakeet.map { WindowsParakeetProvider(hear: $0.read, reserve: reserve, prepare: $0.prepare) }
        let speechToText = test.recognizer ?? local ?? reserve ?? UnavailableSpeechToTextProvider()
        let textToSpeech = await registry.textToSpeechProvider() ?? systemVoice()
        let recognizer = HeardSinceTheLock(base: OnlyTheRequestLeaves(asked: speechToText, waiting: hearsHere ? test.recognizer ?? local?.onlyHere : nil),
                                           presence: { [voiceSession] in voiceSession.presence })
        let voice = CalledVoiceIO(VoicePipeline(dependencies: .init(
            audioInput: listening.requests,
            speechToText: recognizer,
            textToSpeech: test.reading ?? textToSpeech,
            audioOutput: assistantSpeakers,
            hostTime: { WindowsAudioInput.hostTimeNanos() },
            releasedAt: { [tail] in tail.releasedAt },
            voiceHeard: { MicrophoneVoiceMemory().learn($0) },
            onTheirWay: onTheirWay
        )), soundPlaying: { [soundPlaying] in soundPlaying() != false },
            isRequest: { [weak self, accessibility] words, soundPlaying in
                if self?.isForTheConversation(words, soundPlaying: soundPlaying) == true { return true }
                // As the Mac's open window: what that rule refused may be written on something to click in front.
                guard !soundPlaying else { return false }
                // The words said next wait behind it.
                return await isDone(within: .milliseconds(250)) { await NamedInFront.isNamed(words, by: accessibility) } ?? false
            },
            measure: { [weak self] in await self?.whoSaid($0.text, at: $0.wordTimes) },
            isItsTargetHere: { [weak self] in await self?.hasItsTarget($0, measured: $1) == true },
            wordsCount: { [uiHost] in uiHost?.invocationGivesWay() ?? true },
            heard: { [voiceSession] event in voiceSession.invocation.state.withLock { $0.hears }?(event) },
            hears: { [voiceSession] in voiceSession.openWindow.hear($0) }, recognizer: recognizer, onTheirWay: onTheirWay)
        // While a request runs, the same microphone hears only what stops it, and over a question its answer. Only with a
        // recognizer on this computer: nobody asked for that sound to go anywhere.
        let stopListener = parakeet.map { engine in
            StopOnlyListener(
                audioInput: listening.commands, recognizer: ParakeetSentences(hear: engine.read),
                mayOpenMicrophone: { [voiceSession] in !voiceSession.isAway && versailles_win_has_microphone() != 0 },
                names: { WakePhraseDetector(settings: .load()) }, diagnostics: { WindowsTrace.log($0) },
                hostTime: { WindowsAudioInput.hostTimeNanos() }, onCommand: { [tail] in tail.begin() }, onTheirWay: onTheirWay)
        }
        stateLock.withLock {
            let isHeard = !(speechToText is UnavailableSpeechToTextProvider)
            (voiceState.called, canListen, self.stopListener) = (voice, isHeard, stopListener)
            voiceState.speechToText = isHeard ? speechToText : nil
        }
        return (voice, stopListener)
    }

    /// What the voice does as the session goes from one state to another, until it ends.
    func follow(_ coordinator: SessionCoordinator, _ events: AsyncStream<AgentEvent>) async -> Task<Void, Never> {
        let voice = voiceOfTheSession, conversation = voice.map { openConversation(over: $0, coordinator) }
        let tell: @Sendable (AgentState) async -> Void = { [weak self] in
            await conversation?.handle(.stateChanged($0))
            await self?.names?.changed(to: $0)
        }
        voice?.answers(.init(pending: { await coordinator.pendingQuestion }, isAnswer: { await coordinator.isAnswer($0) },
                              heard: { await coordinator.heard($0) }))
        if let voice { await actBeforeTheEnd(of: coordinator, over: voice, tell: tell) }
        let said = voice?.events
        followTheHands()
        return Task {
            async let hearing: Void? = if let voice, let said { hear(said, of: voice, for: coordinator) } else { nil }
            for await event in events {
                guard case let .stateChanged(state) = event else {
                    await conversation?.handle(event)
                    continue
                }
                if state != .listening { voiceSession.openWindow.closed() }
                noteSession(state)
                if state != .idle { prepareAnswer() }
                // Between the parts of a sentence it rests and listens again, and the request goes on. Its end is told apart.
                if [.idle, .listening].contains(state), voice?.isMidRequest == true { continue }
                await tell(state)
            }
            await conversation?.end()
            voice?.live = nil
            await hearing
        }
    }

    // MARK: - What the person does

    /// What the person did with the voice, the bar and the keys. The rest of `WindowsUIAction` is not of the voice.
    public func heard(_ action: WindowsUIAction) {
        voiceSession.invocation.state.withLock { $0.hands }?.heard(action)
        switch action {
        case .hotkeyPressed:
            let press = hearsSpeech ? openAtThePress() : nil
            uiHost?.showInvocation(focusVoice: press != nil)
            if let press { Task { await listen(press) } }
        case let .shortcut(phase, at): keys(phase, at: at)
        case .invocationOpened: personCalled()
        case .invocationListeningStopped, .invocationCancelled:
            // Before the task has its turn: the person may press again.
            voiceSession.closes()
            let isTyping = action == .invocationListeningStopped
            voiceSession.hold.enqueue { [self] in
                await endWhatListens()
                // Who types instead lets the part that runs end. Who closed the bar stops it too (`closeTheRequest`).
                if !isTyping { await voiceOfTheSession?.live?.leave() }
            }
        case let .invocationTextSubmitted(text, apps):
            voiceSession.closes()
            Task { await submitText(text, mentioning: apps) }
        case .invocationVoiceToggle:
            let closings = voiceSession.pressBegins(tail)
            Task { await toggleListening(closings) }
        case .stopRequested:
            voiceSession.closes()
            Task { await interrupt() }
        case .personLeft:
            // Before the task has its turn: nothing opens meanwhile.
            let test = voiceSession.leave()
            voiceSession.leaves { [self] in await close(test) }
        case .personReturned:
            voiceSession.comeBack()
            Task { await tellTheName() }
        default: break
        }
    }

    /// Starts a voice listening turn. Whoever asks for it says when the request begins (`LinuxVoiceSession.pressBegins`). False: another
    /// request goes on, and nothing opened.
    private func startListening(held: Bool = false, untilTold: Bool = false, cutsARequest: Bool = false) async -> Bool {
        await ensureSession()
        // Nobody waits for the person to read it.
        guard hearsSpeech else {
            Task { await sayThereIsNoVoice() }
            return true
        }
        // The microphone is one: the setup's test gives it up, before this opens it.
        await cancelSpokenTestListening(forRequest: true)
        // What the keys kept is for this microphone, and for no other that opened before it.
        let isLate = held && listening.theHoldIsLate(at: WindowsAudioInput.hostTimeNanos())
        return await voiceOfTheSession?.asks(held: held, untilTold: untilTold, isLate: isLate) {
            if held { listening.theHoldIsNext() }
            let isOver = await currentSession()?.beginListening(locale: nil, cutsARequest: cutsARequest, isLate: isLate) ?? true
            if held, !isOver { listening.theHoldIsNext(false) }
            return isOver
        } ?? true
    }

    var voiceOfTheSession: CalledVoiceIO? { stateLock.withLock { voiceState.called } }

    /// "Ativar escuta": listens, and goes on listening after each request until it is told otherwise.
    public func listenOn() async {
        await listen(openAtThePress(), untilTold: true)
    }

    /// Before the microphone: with nothing to understand it, opening it would only end in "couldn't start listening".
    func sayThereIsNoVoice() async {
        await say(appText("Baixe uma voz em Configurações › Voz", "Download a voice in Settings › Voice"))
    }

    private func say(_ whyItDoesNotListen: String) async {
        uiHost?.overlayShow(stateCode: WindowsOverlay.stateCode(for: .error), detail: whyItDoesNotListen)
        try? await Task.sleep(for: .seconds(6))
        if await currentSession()?.state == .idle { uiHost?.overlayHide() }
    }

    /// There is a recognizer for what the person says.
    public var hearsSpeech: Bool { stateLock.withLock { canListen } }

    /// There is a model on this computer for the language of the person: only it may hear what nobody asked to be heard.
    var hearsHere: Bool { test.recognizer != nil || voiceModels.inUse != nil && WindowsParakeetProvider.knows(Self.speechLocale()) }

    /// The bar opened to speak or type: listens at once, unless a request is under way. A reply read aloud gives way.
    /// False: nothing is listening, and why was told. `held`: the shortcut is down, and the keys opened the microphone
    /// (`WindowsHoldToTalk`). `inTurn` is asked for when a request is in the way: it waits for its end, or tells the person, and is false
    /// when nobody waits.
    @discardableResult
    public func listenForTheBar(held: Bool = false, inTurn: ((@escaping @Sendable () async -> Void) async -> Bool)? = nil) async -> Bool {
        let press = held ? Press(locks: voiceSession.locks, closings: voiceSession.pressBegins(nil), opening: nil) : openAtThePress()
        var isInLine = false
        // Each try has the time an opening may take. The wait between them has none: it is of the request before.
        let listens = await ListeningStart.inTurn(of: { currentSession() }, open: {
            isInLine = false
            let start = await listen(press, held: held)
            if case .inTheWay = start {
                isInLine = true
                voiceSession.pressGoesOn()
            }
            return start
        }, inTurn: { end in await voiceSession.hold.inLine { await inTurn?(end) ?? false } }, missed: { if held { missedWords() } })
        if isInLine { voiceSession.pressIsOver() }
        return listens
    }

    /// The person asked to be heard.
    private struct Press: Sendable {
        /// How many times the screen had locked: what opens for this press after one more is nobody's.
        let locks: Int
        /// ``LinuxVoiceSession/closes()``, until then.
        let closings: Int
        /// Of the microphone. Nil: the keys opened it.
        let opening: Task<Void, Never>?
    }

    @discardableResult
    private func listen(_ press: Press, held: Bool = false, untilTold: Bool = false) async -> ListeningStart {
        let isInTheWay = OSAllocatedUnfairLock(initialState: false)
        let listens = await voiceSession.opens({ [self] in
            let start = await open(press, held: held, untilTold: untilTold)
            if case .inTheWay = start, !Task.isCancelled { isInTheWay.withLock { $0 = true } }
            if case .listens = start { return true }
            return false
        }, gaveUp: { [self] in await didNotOpen(press.closings) })
        return listens ? .listens : isInTheWay.withLock { $0 } ? .inTheWay : .failed
    }

    private func open(_ press: Press, held: Bool, untilTold: Bool) async -> ListeningStart {
        await ensureSession()
        guard !Task.isCancelled else { return .failed }
        // Still open from the last request: this is a new one. What is under way keeps its conversation.
        if let state = await currentSession()?.state, [.listening, .idle, .interrupted].contains(state) { await endWhatListens() }
        // Another key joined: nothing said since is for the app.
        if held, endsCalledOff() { return .failed }
        var isInTheWay = false
        if let session = currentSession(), !voiceSession.isAway, voiceSession.isStillAsked(press.closings) {
            let state = await session.state, isReadingAloud = await session.isReadingAloud
            isInTheWay = ![.idle, .interrupted, .error].contains(state) && !isReadingAloud
            // "Ativar escuta" is told to the voice all the same: it listens after what goes on.
            if !isInTheWay || untilTold {
                isInTheWay = await !LinuxVoiceSession.$asked.withValue(press.locks) { await startListening(held: held, untilTold: untilTold) }
                if !isInTheWay, voiceSession.isStillAsked(press.closings), await session.state == .listening { return .listens }
            }
            if voiceSession.isStillAsked(press.closings) {
                // What is said with the shortcut held is kept meanwhile. Nobody spoke yet to any other.
                if isInTheWay, held, hearsSpeech { return .inTheWay }
            } else {
                // Whoever closed it meanwhile may have found nothing open to close.
                await endWhatListens()
            }
        }
        await press.opening?.value
        if !voiceSession.isPressedAgain { await listening.closeIfUnused() }
        return isInTheWay && hearsSpeech ? .inTheWay : .failed
    }

    /// It took too long, and what it began ends here, unless that takes too long as well. The person is told, if they still wait for it.
    private func didNotOpen(_ closings: Int) async {
        WindowsTrace.log("voice: the microphone took too long to open")
        let isAsked = voiceSession.isStillAsked(closings)
        _ = await isDone(within: .seconds(2)) { [self] in
            await endWhatListens()
            // Also from a reply that never ends: at rest, the next press listens.
            if isAsked { await interrupt() }
            return true
        }
        if isAsked { Task { await say(appText("Não consegui iniciar a escuta.", "I couldn't start listening.")) } }
    }

    /// Now, and not when the bar and the session are ready: the person speaks with the key. ``listen(_:held:untilTold:)`` ends what
    /// begins here.
    private func openAtThePress() -> Press {
        Press(locks: voiceSession.locks, closings: voiceSession.pressBegins(tail), opening: Task {
            guard hearsSpeech, !voiceSession.isAway else { return }
            parakeetInUse()?.prepare()
            // As `VoicePipeline` opens it: with something else, it would close and open again.
            await listening.openAhead(VoiceInputSettings.load().inputConfiguration(
                format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)))
            // The screen locked meanwhile, and whoever locks found nothing open to close.
            if voiceSession.isAway { await listening.closeIfUnused() }
        })
    }

    /// The person types instead, or closed the bar: the microphone closes, and nothing is told to be interrupted.
    public func endListening() async {
        voiceSession.closes()
        await endWhatListens()
    }

    private func endWhatListens() async {
        // Left behind for taking too long, here and below: what listens by now is not its to close.
        guard !Task.isCancelled else { return }
        // Before the session is asked: with a part of a sentence running it does not listen, and would once the part is done.
        let voice = voiceOfTheSession
        voice?.endConversation()
        guard let session = currentSession() else { return }
        let state = await session.state
        guard !Task.isCancelled else { return }
        switch state {
        case .listening: await session.endListening()
        // It opens before the session says so.
        case .idle, .interrupted: if let voice, voice.isOpen { await voice.stopListening() }
        default: break
        }
    }

    /// The screen locked. Nothing is heard behind it, where nothing shows that the microphone is open, and nothing is read
    /// aloud. The request under way ends: it does not go on when somebody comes back, nor leaves them its question.
    public func personLeft() async { await close(voiceSession.leave()) }

    private func close(_ test: (any AudioInput)?) async {
        await test?.stop()
        await cancelSpokenTestListening(forRequest: true)
        recentRequest.conversation.personLeft()
        recentRequest.forget()
        voiceOfTheSession?.endConversation()
        await tellTheName()
        await stateLock.withLock { stopListener }?.close()
        let voice = voiceOfTheSession
        await voice?.stopSpeaking()
        // After a request it stays open for the next one, when no request is there to be interrupted.
        await voice?.stopListening()
        // The rest of a sentence that ran in part.
        await voice?.live?.giveUp()
        // Between two requests of the line the session is at rest, and its stop would not reach the next one.
        await voice?.live?.live.dropWhatWaits()
        await listening.closeIfUnused()
        // The extension turned off gets here too, and is not called a lock.
        await currentSession()?.interrupt(for: nil)
        // With its question gone, what is said to it is nobody's.
        await answerSettles()
    }

    /// The person is back, and what is shown is seen.
    public func personReturned() async {
        voiceSession.comeBack()
        await tellTheName()
    }

    /// As it is now: the screen may have been unlocked before this had its turn.
    private func tellTheName() async {
        if voiceSession.isAway { await names?.personLeft() } else { await names?.personReturned() }
    }

    /// Stops voice listening (and any active turn) back to idle.
    public func stopListening() async {
        await currentSession()?.interrupt(source: .ui)
    }

    /// Listening when idle/thinking, stopped when listening.
    public func toggleListening() async { await toggleListening(voiceSession.pressBegins(tail)) }

    private func toggleListening(_ closings: Int) async {
        _ = await voiceSession.opens({ [self] in
            await ensureSession()
            guard !Task.isCancelled else { return false }
            if await currentSession()?.state == .listening {
                await stopListening()
                return false
            }
            guard !voiceSession.isAway, voiceSession.isStillAsked(closings) else { return false }
            if await !startListening(cutsARequest: true) { missedWords() }
            if voiceSession.isStillAsked(closings) { return await currentSession()?.state == .listening }
            await endWhatListens()
            return false
        }, gaveUp: { [self] in await didNotOpen(closings) })
    }

    // MARK: - Who said it, and to whom

    func openConversation(over voice: CalledVoiceIO, _ coordinator: SessionCoordinator) -> OpenConversation {
        OpenConversation(
            voice: voice,
            session: .init(listen: { [uiOverlay, openWindow = voiceSession.openWindow] in
                // Up before the session listens, so no pill of listening comes first.
                openWindow.opened(for: WakeSettings.load().followUpSeconds, on: uiOverlay)
                if await coordinator.listenAgain() { return true }
                openWindow.closed()
                uiOverlay?.hideOpenMicrophone()
                return false
            }, close: { await coordinator.endListening() }, rest: {
                // Told late, it may find the microphone of the next press: that one is not its to close.
                guard let listening = voice.listening, await coordinator.state != .listening else { return }
                await voice.stopListening(listening)
            }),
            window: { [weak self] in
                let settings = SavedSettings.conversation()
                return voice.isUntilTold && self?.hearsHere == true ? settings.listeningDuration : self?.openWindow(settings)
            },
            volume: { [listeningVolume] in
                // The person still talks.
                guard !voice.isMidRequest else { return }
                guard $0 else { return listeningVolume.listeningEnded() }
                // By then the shortcut is held, and is no tap.
                listeningVolume.listeningBegan(after: voice.listensFor == .request(held: true) ? ShortcutHold.tapLimit : .zero)
            })
    }

    /// How long the microphone stays open after a request. Nil: it closes, by choice or with nobody on this computer to hear it.
    func openWindow(_ settings: WakeSettings) -> Duration? { settings.followUpEnabled && hearsHere ? settings.listeningDuration : nil }

    /// Whether words heard after the request, in the microphone still open, are for the assistant: the Mac's own rule,
    /// given what was just said, answered and asked back.
    func isForTheConversation(_ words: String, soundPlaying: Bool) -> Bool {
        guard let fastPath = stateLock.withLock({ fastPath }) else { return false }
        return recentRequest.accepts { [recentRequest] line in
            HeardVoice.isForTheConversation(words, fastPath: fastPath, locale: Self.speechLocale(), soundPlaying: soundPlaying,
                                            names: WakePhraseDetector(settings: .load()), lastActionLine: line,
                                            conversation: recentRequest.conversation, question: recentRequest.question())
        }
    }

    /// The Mac's own rule for an order heard over sound that nobody can tell who gave.
    func hasItsTarget(_ words: String, measured: MeasuredVoice) async -> Bool {
        guard let fastPath = stateLock.withLock({ fastPath }) else { return false }
        return await HeardVoice.hasItsTarget(words, measured: measured, on: TargetHere(applications: resolver, reader: accessibility),
                                             fastPath: fastPath, locale: Self.speechLocale())
    }

    /// What played is read by the reader of the microphone: a video in another language becomes the same wrong words only when the
    /// same one hears both.
    func whoSaid(_ words: String, at times: [UInt64]?) async -> MeasuredVoice? {
        await NativeMicrophone.whoSaid(words, at: times, read: parakeetInUse().map {
            ParakeetReader(hear: $0.read, reserve: nil, locale: Self.speechLocale()).readWhatPlayed
        })
    }

    // MARK: - What hears and what speaks

    /// The model chosen for this computer. With none in use, it leaves the memory.
    func parakeetInUse() -> WindowsParakeet? {
        let models = voiceModels, model = models.inUse, folder = model.flatMap(models.folder(of:))
        return stateLock.withLock {
            if voiceState.parakeet?.folder != folder {
                // Settings then offers to download it again.
                voiceState.parakeet = folder.map { WindowsParakeet(folder: $0, onLoadFailed: { Task { if let model { await models.markDamaged(model.id) } } }) }
            }
            return voiceState.parakeet
        }
    }

    /// Says the answers when no provider does.
    func systemVoice() -> any TextToSpeechProvider {
        let folder = answerVoices.flatMap { voices in voices.inUse.flatMap(voices.folder(of:)) }
        let natural = stateLock.withLock {
            if answerVoice?.folder != folder { answerVoice = folder.map { LinuxAnswerVoice(folder: $0) } }
            return answerVoice
        }
        if let natural { return natural }
        return WindowsSapiTextToSpeechProvider()
    }

    /// A request began, and its answer may be spoken.
    func prepareAnswer() {
        stateLock.withLock { silentMode ? nil : answerVoice }?.prepare(Self.speechLocale())
    }
}
