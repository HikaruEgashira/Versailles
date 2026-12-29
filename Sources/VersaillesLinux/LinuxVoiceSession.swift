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

    /// Who says nobody is here: the GNOME extension (screen locked, or turned off) and the system (`LinuxPresence`). Each takes back
    /// only its own word.
    enum Who: Hashable, Sendable { case shell, system }

    private struct State {
        var away: Set<Who> = []
        var isAway: Bool { !away.isEmpty }
        /// The screen went dark without locking.
        var isDark = false
        /// `isMet`: somebody was here since the app opened, with somewhere to show that it listens.
        var isMet = false
        var locks = 0, lockedAt: ContinuousClock.Instant?
        /// So far, and the ones whose microphone is on its way.
        var presses = 0, opening = 0
        /// The ones of `opening` whose request did not begin yet, and whether the one that has its turn is out of it.
        var waiting = 0, isTaken = true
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
        var testsTheName = false
        var requests: RequestUnderWay?
        var conversation: OpenConversation?
        weak var settings: WindowsSettings?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// The listening for the name. Nil until something asks for it.
    @MainActor var wake: WindowsWakeState?
    /// Who follows the lock of the screen for it.
    @MainActor var tellsOfTheLock: ((SessionPresence.Signal) -> Void)?

    nonisolated init() {}

    /// Takes the shortcut for the setup's test, and shows what the test in Settings hears.
    var settings: WindowsSettings? { state.withLock { $0.settings } }
    func joins(_ settings: WindowsSettings) { state.withLock { $0.settings = settings } }

    /// Nobody is here: no microphone opens, whoever asks.
    var isAway: Bool { presence == nil }
    /// The screen is dark and not locked. What runs goes on; nothing waits to hear the name.
    var isDark: Bool { state.withLock { $0.isDark } }
    func goesDark() { state.withLock { $0.isDark = true } }
    /// How many times it was: what was asked before one of them is not done after it.
    var locks: Int { state.withLock { $0.locks } }
    /// ``locks``, or nil while it is.
    var presence: Int? { state.withLock { $0.isAway ? nil : $0.locks } }
    /// The same for words whose voice began at `moment`: nil when the screen locked since then, too.
    func presence(ofAVoiceSince moment: ContinuousClock.Instant?) -> Int? {
        state.withLock {
            guard !$0.isAway else { return nil }
            guard let lockedAt = $0.lockedAt else { return $0.locks }
            return moment.map { $0 > lockedAt } == true ? $0.locks : nil
        }
    }
    /// Somebody is here, and sees when it listens.
    var isMet: Bool { state.withLock { $0.isMet && !$0.isAway } }
    /// ``locks`` when the request under way was said, if that was before it began. Only around the request: a task that outlives it
    /// would be refused after the next lock.
    @TaskLocal static var asked: Int?
    /// Somebody is here, and nobody locked the screen since `asked`. The session asks it as it begins and before what it does
    /// (`SessionCoordinator.Dependencies.confirmPresent`).
    func isPresent(since asked: Int? = LinuxVoiceSession.asked) -> Bool {
        presence.map { asked == nil || asked == $0 } ?? false
    }

    /// Returns the microphone of the test in Settings, for whoever locks to close.
    func leave(_ who: Who = .shell, at moment: ContinuousClock.Instant = .now) -> (any AudioInput)? {
        // What is held is over, and its release may never come.
        defer {
            hold.isHeard()
            invocation.state.withLock { $0.hands }?.heard(.invocationCancelled)
        }
        return state.withLock {
            $0.away.insert(who)
            ($0.locks, $0.lockedAt, $0.closings) = ($0.locks + 1, moment, $0.closings + 1)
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

    func comeBack(_ who: Who = .shell) {
        state.withLock {
            $0.away.remove(who)
            // The extension is on again: the screen is lit, and there is somewhere to show that it listens.
            if who == .shell { ($0.isDark, $0.isMet) = (false, true) }
        }
    }

    /// The request of the person, told to the only one who waits for the next sentence.
    func requests(_ make: () -> RequestUnderWay) -> RequestUnderWay {
        state.withLock {
            let requests = $0.requests ?? make()
            $0.requests = requests
            return requests
        }
    }
    /// The one of "Ativar escuta".
    var conversation: OpenConversation? {
        get { state.withLock { $0.conversation } }
        set { state.withLock { $0.conversation = newValue } }
    }

    /// The person asks with the key, and until ``pressIsOver()`` their microphone is on its way. What was heard before it is no part of
    /// the request.
    /// `tail`: nil when who followed the keys told it already. Returns ``closings`` as the person asked.
    @discardableResult
    func pressBegins(_ tail: MicrophoneTail?) -> Int {
        defer { hold.isHeard() }
        return state.withLock {
            ($0.presses, $0.opening, $0.waiting) = ($0.presses + 1, $0.opening + 1, $0.waiting + 1)
            tail?.beginAtThePress()
            guard tail == nil, let keysDown = $0.keysDown else { return $0.closings }
            $0.keysDown = nil
            return keysDown
        }
    }
    func pressIsOver() {
        pressIsTaken()
        state.withLock { $0.opening -= 1 }
    }
    /// Its microphone did not open, for a request is in the way, and it is still to: another ``opens(_:gaveUp:)`` comes, or ``pressIsOver()``.
    /// It waits in line again, so it is counted again: its turn was taken by the attempt before, and the next one takes it once more.
    func pressGoesOn() {
        state.withLock {
            $0.opening += 1
            if $0.isTaken { ($0.isTaken, $0.waiting) = (false, $0.waiting + 1) }
        }
    }
    /// The request of the press that has its turn began, or will not.
    func pressIsTaken() { state.withLock { if !$0.isTaken { ($0.isTaken, $0.waiting) = (true, $0.waiting - 1) } } }
    /// Somebody already speaks to a press whose request is still to begin: the end of the one before it leaves that sound alone.
    var pressWaits: Bool { hold.pressWaits || state.withLock { $0.waiting > 0 } }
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
                self.state.withLock { $0.isTaken = false }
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

    /// For the microphone a call by the name opens. False: the person pressed the key since `presses`, and has theirs on its way.
    func nameGoesFirst(since presses: Int) -> Bool { state.withLock { $0.opening == 0 && $0.presses == presses } && !hold.isPressed }

    /// The test of the name in Settings: what is pressed or said then is no request.
    var testsTheName: Bool {
        get { state.withLock { $0.testsTheName } }
        set { state.withLock { $0.testsTheName = newValue } }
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
    /// Nobody measures here how low a voice came in.
    func takeWasTooLow() -> Bool { false }

    // MARK: - In a session

    func connectVoice(to dependencies: inout SessionCoordinator.Dependencies) {
        dependencies.measureVoice = { [weak self] in await self?.whoSaid($0, at: $1, since: $2) }
        dependencies.peekVoice = { [weak self] in await self?.whoSaid($0, at: $1, since: $2, forTheShortcut: true) }
        dependencies.voiceFailureMessage = { [weak self] in
            // The words were kept for a model that never came: nobody read them.
            LinuxSpeech.whyItFailed($0) ?? (self?.voiceModelFailed == true ? VoiceProblem.preparationFailed.message(on: .linux) : nil)
        }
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
    struct Voice {
        let io: CalledVoiceIO, stopListener: StopOnlyListener?
        /// What hears the person. Nil with nobody to.
        let speechToText: (any SpeechToTextProvider)?
        var hears: Bool { speechToText != nil }
    }

    func makeVoice(over registry: ProviderRegistry) async -> Voice {
        let reserve = await registry.speechToTextProvider(), parakeet = parakeetInUse()
        let local: (request: any SpeechToTextProvider, waiting: any OnDeviceSpeechRecognizing)? = parakeet.map { engine in
            (WindowsParakeetProvider(inference: engine, reserve: reserve), WindowsOnDeviceParakeetProvider.onlyHere(engine))
        }
        let speechToText = test.recognizer ?? local?.request ?? reserve ?? UnavailableSpeechToTextProvider()
        let textToSpeech = await registry.textToSpeechProvider() ?? systemVoice()
        let recognizer = HeardSinceTheLock(base: OnlyTheRequestLeaves(asked: speechToText, waiting: hearsHere ? test.recognizer ?? local?.waiting : nil),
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
            measure: { [weak self] in await self?.whoSaid($0.text, at: $0.wordTimes, since: $0.earliestStart) },
            isItsTargetHere: { [weak self] in await self?.hasItsTarget($0, measured: $1) == true },
            wordsCount: { [uiHost] in uiHost?.invocationGivesWay() ?? true },
            heard: { [voiceSession] event in voiceSession.invocation.state.withLock { $0.hears }?(event) },
            hears: { [voiceSession] in voiceSession.openWindow.hear($0) }, recognizer: recognizer, onTheirWay: onTheirWay)
        // While a request runs, the same microphone hears only what stops it, and over a question its answer. Only with a
        // recognizer on this computer: nobody asked for that sound to go anywhere.
        let stopListener = parakeet.map { engine in
            StopOnlyListener(
                audioInput: listening.commands, recognizer: ParakeetSentences(inference: engine),
                mayOpenMicrophone: { [voiceSession] in !voiceSession.isAway && versailles_win_has_microphone() != 0 },
                names: { WakePhraseDetector(settings: .load()) }, diagnostics: { WindowsTrace.log($0) },
                hostTime: { WindowsAudioInput.hostTimeNanos() }, onCommand: { [tail] in tail.begin() }, onTheirWay: onTheirWay)
        }
        return Voice(io: voice, stopListener: stopListener, speechToText: speechToText is UnavailableSpeechToTextProvider ? nil : speechToText)
    }

    /// What the voice does as the session goes from one state to another, until it ends.
    func follow(_ coordinator: SessionCoordinator, _ events: AsyncStream<AgentEvent>) async -> Task<Void, Never> {
        let requests = requests, voice = voiceOfTheSession, conversation = voice.map { openConversation(over: $0, coordinator, requests) }
        voiceSession.conversation = conversation
        // In this order: whether the conversation goes on is known by then.
        let tell: @Sendable (AgentEvent) async -> Void = {
            await conversation?.handle($0)
            await requests.handle($0)
        }
        // Weakly: the session holds the voice, and one replaced on a rebuild would never leave memory, with the recognizer it has.
        voice?.answers(.init(pending: { [weak coordinator] in await coordinator?.pendingQuestion },
                             isAnswer: { [weak coordinator] in await coordinator?.isAnswer($0) == true },
                             heard: { [weak coordinator] in await coordinator?.heard($0) }))
        if let voice { await actBeforeTheEnd(of: coordinator, over: voice) { await tell(.stateChanged($0)) } }
        let said = voice?.events
        followTheHands()
        return Task {
            async let hearing: Void? = if let voice, let said { hear(said, of: voice, for: coordinator) } else { nil }
            for await event in events {
                if case let .stateChanged(state) = event {
                    if state != .listening { voiceSession.openWindow.closed() }
                    noteSession(state)
                    if state != .idle { prepareAnswer() }
                    // Between the parts of a sentence it rests and listens again, and the request goes on. Its end is told apart.
                    if [.idle, .listening].contains(state), voice?.isMidRequest == true { continue }
                }
                await tell(event)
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
        case let .invocationTextSubmitted(text, apps, question):
            voiceSession.closes()
            Task { await submitText(text, mentioning: apps, answering: question) }
        case .invocationVoiceToggle:
            let closings = voiceSession.pressBegins(tail)
            Task { await toggleListening(closings) }
        case .stopRequested:
            voiceSession.closes()
            Task { await interrupt() }
        case .personLeft:
            // Before the task has its turn: nothing opens meanwhile.
            let test = leave()
            voiceSession.leaves { [self] in await close(test) }
        case .personReturned:
            voiceSession.comeBack()
            Task {
                await presence.extensionSaysHere()
                await tellTheNameOfTheLock()
            }
        case .screenDarkened:
            // The screen only went off: what runs and what waits for it go on. Nothing waits for the name, and the sound kept goes.
            voiceSession.goesDark()
            Task {
                await tellTheNameOfTheLock()
                forgetSound()
            }
        default: break
        }
    }

    /// Starts a voice listening turn, of a request that began. Whoever asks for it says when (`LinuxVoiceSession.pressBegins`). False: another
    /// request goes on, and nothing opened.
    private func startListening(held: Bool = false, conversation: Bool = false, cutsARequest: Bool = false,
                                answersOpenQuestion: Bool = true) async -> Bool {
        await ensureSession()
        guard hearsSpeech else {
            // Nobody waits for the person to read it.
            Task { await sayThereIsNoVoice() }
            await requests.cameBack(goesOn: false)
            return true
        }
        // The microphone is one: the setup's test gives it up, before this opens it.
        await cancelSpokenTestListening(forRequest: true)
        // What the keys kept is for this microphone, and for no other that opened before it.
        let isLate = held && listening.theHoldIsLate(at: WindowsAudioInput.hostTimeNanos())
        let isOver = await voiceOfTheSession?.asks(held: held, conversation: conversation, isLate: isLate) {
            if held { listening.theHoldIsNext() }
            let isOver = await currentSession()?.beginListening(locale: nil, cutsARequest: cutsARequest, isLate: isLate,
                                                                answersOpenQuestion: answersOpenQuestion) ?? true
            if held, !isOver { listening.theHoldIsNext(false) }
            return isOver
        } ?? true
        await requests.cameBack(goesOn: false)
        return isOver
    }

    var voiceOfTheSession: CalledVoiceIO? { stateLock.withLock { voiceState.called } }

    /// "Ativar escuta": listens, and goes on listening after each request until it is told otherwise.
    public func listenOn() async {
        await listen(openAtThePress(), conversation: true)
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
        var isInLine = false, waited = false
        // Each try has the time an opening may take. The wait between them has none: it is of the request before.
        let listens = await ListeningStart.inTurn(of: { currentSession() }, open: {
            isInLine = false
            let start = await listen(press, held: held, answersOpenQuestion: !waited)
            if case .inTheWay = start {
                isInLine = true
                waited = true
                voiceSession.pressGoesOn()
            }
            return start
        }, inTurn: { end in
            waited = true
            return await voiceSession.hold.inLine { await inTurn?(end) ?? false }
        }, missed: { if held { missedWords() } })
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
    private func listen(_ press: Press, held: Bool = false, conversation: Bool = false, answersOpenQuestion: Bool = true) async -> ListeningStart {
        let isInTheWay = OSAllocatedUnfairLock(initialState: false)
        let listens = await voiceSession.opens({ [self] in
            // Before anything of it is waited for: the microphone of the name gives way. In its turn: a press that waited for this
            // outside of it could be overtaken by the next one, and then close the microphone of that.
            await requests.begins(opensMicrophone: true)
            if !Task.isCancelled { voiceSession.pressIsTaken() }
            let start = await open(press, held: held, conversation: conversation, answersOpenQuestion: answersOpenQuestion)
            if case .inTheWay = start, !Task.isCancelled { isInTheWay.withLock { $0 = true } }
            guard !Task.isCancelled else { return false }
            if case .listens = start, held, isCalledOff { await requests.cameBack(goesOn: false) }
            if case .listens = start { return true }
            // It waits in line for the request before, and what was said with the press still counts: it listens once that one ends.
            if case .inTheWay = start { return false }
            await requests.cameBack(goesOn: false)
            return false
        }, gaveUp: { [self] in
            await didNotOpen(press.closings)
            await requests.cameBack(goesOn: false)
        })
        return listens ? .listens : isInTheWay.withLock { $0 } ? .inTheWay : .failed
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

    private func open(_ press: Press, held: Bool, conversation: Bool, answersOpenQuestion: Bool = true) async -> ListeningStart {
        await ensureSession()
        guard !Task.isCancelled else { return .failed }
        // Still open from the last request: this is a new one. What is under way keeps its conversation.
        if let state = await currentSession()?.state, [.listening, .idle, .interrupted].contains(state) { await endWhatListens() }
        // Another key joined, and the keys close it themselves: nothing said since is for the app.
        // `listens` keeps what the bar does with it: the hold is cancelled and the bar goes.
        if held, isCalledOff { return .listens }
        var isInTheWay = false
        if let session = currentSession(), !voiceSession.isAway, voiceSession.isStillAsked(press.closings) {
            let state = await session.state, isReadingAloud = await session.isReadingAloud
            isInTheWay = ![.idle, .interrupted, .error].contains(state) && !isReadingAloud
            // "Ativar escuta" is told to the voice all the same: it listens after what goes on.
            if !isInTheWay || conversation {
                isInTheWay = await !LinuxVoiceSession.$asked.withValue(press.locks) {
                    await startListening(held: held, conversation: conversation, answersOpenQuestion: answersOpenQuestion)
                }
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

    /// Now, and not when the bar and the session are ready: the person speaks with the key. ``listen(_:held:conversation:)`` ends what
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
    public func personLeft() async { await close(leave()) }

    private func leave(_ who: LinuxVoiceSession.Who = .shell) -> (any AudioInput)? {
        listening.dropTheHold()
        return voiceSession.leave(who, at: (test.clock ?? ContinuousWakeClock()).now)
    }

    private func close(_ test: (any AudioInput)?) async {
        forgetSound()
        await test?.stop()
        await cancelSpokenTestListening(forRequest: true)
        recentRequest.conversation.personLeft()
        recentRequest.forget()
        voiceOfTheSession?.endConversation()
        await tellTheNameOfTheLock()
        await stateLock.withLock { stopListener }?.close()
        let voice = voiceOfTheSession
        await voice?.stopSpeaking()
        // After a request it stays open for the next one, when no request is there to be interrupted.
        await voice?.stopListening()
        // The rest of a sentence that ran in part.
        await voice?.live?.giveUp()
        await listening.closeIfUnused()
        // The extension turned off gets here too, and is not called a lock.
        await currentSession()?.interrupt(for: nil)
        // With its question gone, what is said to it is nobody's.
        await answerSettles()
    }

    /// The open window hears with the microphone of the name, which keeps more while it is open.
    func keepSound(forTheOpenWindow isOpen: Bool) {
        RoomMicrophone.shared.windowChanged(isOpen: isOpen)
        test.windowSound?(isOpen)
    }

    /// The sound kept to judge who said the last words.
    func forgetSound(sparingWhoListens: Bool = false) {
        RoomMicrophone.shared.forgetSound(sparingWhoListens: sparingWhoListens)
        test.soundForgotten?(sparingWhoListens)
    }

    /// The person is back, and what is shown is seen.
    public func personReturned() async {
        voiceSession.comeBack()
        await tellTheNameOfTheLock()
    }

    /// What the system says changed (`LinuxPresence`). It weighs as the extension's word does, and takes back only its own.
    func presenceChanged(_ present: Bool) {
        if present {
            voiceSession.comeBack(.system)
            Task { await tellTheNameOfTheLock() }
        } else {
            // Before the task has its turn: nothing opens meanwhile.
            let test = leave(.system)
            voiceSession.leaves { [self] in await close(test) }
        }
    }

    /// The person closed the open microphone, or left: it goes quietly.
    func leaveConversation() async {
        await endListening()
        await endTheWindow()
    }

    /// Stops voice listening (and any active turn) back to idle.
    public func stopListening() async {
        await currentSession()?.interrupt(source: .ui)
    }

    /// Listening when idle/thinking, stopped when listening.
    public func toggleListening() async { await toggleListening(voiceSession.pressBegins(tail)) }

    private func toggleListening(_ closings: Int) async {
        _ = await voiceSession.opens({ [self] in
            if await currentSession()?.state == .listening {
                await stopListening()
                return false
            }
            await requests.begins(opensMicrophone: true)
            if !Task.isCancelled { voiceSession.pressIsTaken() }
            await ensureSession()
            if !voiceSession.isAway, voiceSession.isStillAsked(closings) {
                if await !startListening(cutsARequest: true) { missedWords() }
                if voiceSession.isStillAsked(closings) { return await currentSession()?.state == .listening }
                await endWhatListens()
            }
            await requests.cameBack(goesOn: false)
            return false
        }, gaveUp: { [self] in await didNotOpen(closings) })
    }

    // MARK: - Who said it, and to whom

    func openConversation(over voice: CalledVoiceIO, _ coordinator: SessionCoordinator, _ requests: RequestUnderWay) -> OpenConversation {
        OpenConversation(
            voice: voice,
            session: .init(listen: { [uiOverlay, openWindow = voiceSession.openWindow] in
                // Up before the session listens, so no pill of listening comes first.
                openWindow.opened(for: WakeSettings.load().followUpSeconds, on: uiOverlay)
                if await coordinator.listenAgain() { return true }
                openWindow.closed()
                uiOverlay?.hideOpenMicrophone()
                return false
            }, close: { await coordinator.endListening() },
            hearsHere: { [weak self] in self?.hearsHere == true },
            tellHow: { [weak self] in await self?.tellHowToSpeakAgain(coordinator) }, over: { await requests.conversationEnded() }, rest: {
                // Told late, it may find the next press: neither its microphone nor its conversation is over.
                guard await coordinator.state != .listening else { return }
                let listening = voice.listening
                voice.endConversation()
                if let listening { await voice.stopListening(listening) }
            }),
            window: { SavedSettings.conversation().listeningDuration },
            volume: { [listeningVolume] in
                // The person still talks.
                guard !voice.isMidRequest else { return }
                guard $0 else { return listeningVolume.listeningEnded() }
                // By then the shortcut is held, and is no tap.
                listeningVolume.listeningBegan(after: voice.listensFor == .request(held: true) ? ShortcutHold.tapLimit : .zero)
            })
    }

    /// "Ativar escuta" waits for the next request, with nothing to stop.
    func isBetweenRequests(_ coordinator: SessionCoordinator) async -> Bool {
        guard isConversing, await voiceSession.conversation?.goesOn == true else { return false }
        return await coordinator.state == .listening
    }

    /// Not over an answer, a question or an error: they say by themselves what to do now.
    func tellHowToSpeakAgain(_ coordinator: SessionCoordinator) async {
        guard await coordinator.state == .idle, uiOverlay?.hasAnAnswer != true else { return }
        let keys = uiHost?.shortcutName ?? appText("o atalho", "the shortcut")
        await overlay.show(state: .interrupted, detail: appText("Para falar de novo, use \(keys).", "To speak again, use \(keys)."))
    }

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
    func hasItsTarget(_ words: String, measured: MeasuredVoice?) async -> Bool {
        guard let fastPath = stateLock.withLock({ fastPath }) else { return false }
        return await HeardVoice.hasItsTarget(words, measured: measured, on: TargetHere(applications: resolver, reader: accessibility),
                                             fastPath: fastPath, locale: Self.speechLocale())
    }

    /// What played is read by the reader of the microphone: a video in another language becomes the same wrong words only when the
    /// same one hears both.
    func whoSaid(_ words: String, at times: [UInt64]?, since began: UInt64? = nil, forTheShortcut: Bool = false) async -> MeasuredVoice? {
        var read: ParakeetHearing?
        if let engine = parakeetInUse() { read = { try await LinuxParakeet.whatPlayed($0, by: engine) } }
        return await NativeMicrophone.whoSaid(words, at: times, since: began, read: read, forTheShortcut: forTheShortcut)
    }

    // MARK: - What hears and what speaks

    private var voiceModelFailed: Bool { stateLock.withLock { voiceState.parakeet?.didFailToLoad == true } }

    /// The model chosen for this computer, and the only one opened: the other one never read again in time what this one did not
    /// understand. With none in use, it leaves the memory. Nil for a model that was removed: a session made before that still asks
    /// for it, and it would be told as damaged.
    func parakeetInUse() -> WindowsParakeet? {
        guard let model = voiceModels.inUse else {
            stateLock.withLock { voiceState.parakeet = nil }
            return nil
        }
        guard voiceModels.isInstalled(model), let folder = voiceModels.folder(of: model) else { return nil }
        return stateLock.withLock {
            if let engine = voiceState.parakeet, engine.folder == folder, !engine.didFailToLoad { return engine }
            let engine = test.parakeet?(folder)
                ?? LinuxParakeet.engine(in: folder, threads: LinuxParakeet.threads(for: model), waits: true,
                                        verify: { WindowsVoiceModels.hasValidFiles(of: model, in: folder) },
                                        onLoadFailed: { [voiceModels] in Task { await voiceModels.dropDamaged(model) } })
            voiceState.parakeet = engine
            return engine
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
