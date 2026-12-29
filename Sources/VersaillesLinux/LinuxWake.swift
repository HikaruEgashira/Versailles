import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

// Called by the name: the Mac's `WakeController`, and as on Windows the one who waits for the next sentence after every request.

/// What the shared controller calls the microphone and the recognizer of the system.
public typealias WakeEngineAudioSource = NameMicrophone
public typealias AppleWakeRecognizer = LinuxWakeRecognizer

/// Reads with the model on this computer, and with nobody else: what it hears was said to nobody.
public struct LinuxWakeRecognizer: WakeRecognizer {
    public let isOnDevice = true
    private let provider: any OnDeviceSpeechRecognizing

    public init() { self.init(WindowsOnDeviceParakeetProvider.onlyHere(ParakeetInUse { nil })) }
    init(_ provider: any OnDeviceSpeechRecognizing) { self.provider = provider }

    public func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws -> any SpeechToTextSession {
        try await provider.makeSession(locale: locale, format: format)
    }

    public static func unavailability(locale: String) async -> WakeUnavailability? { unavailability(locale: locale, models: WindowsVoiceModels()) }

    /// With no microphone it is none of these: the listening finds out by itself, and tries again until there is one.
    static func unavailability(locale: String, models: WindowsVoiceModels) -> WakeUnavailability? {
        guard WindowsParakeetProvider.knows(locale) else { return .languageNotSupported }
        return models.inUse == nil ? .speechModelNotInstalled : nil
    }

    public static func download(locale: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await download(models: WindowsVoiceModels(), progress: progress)
    }

    /// The model the person asked for by turning the listening on. Settings shows the same download, and may stop it.
    static func download(models: WindowsVoiceModels, progress: @Sendable (Double) -> Void) async throws {
        guard models.inUse == nil, let model = models.models.first else { return progress(1) }
        await models.perform(models.isInstalled(model) ? .use(model.id) : .download(model.id))
        while true {
            switch await models.phase {
            case let .downloading(_, percent): progress(Double(percent) / 100)
            case .removing: break
            case .idle where models.inUse != nil: return progress(1)
            case .failed(_, .space): throw CocoaError(.fileWriteOutOfSpace)
            case .idle, .failed: throw VersaillesError.providerUnavailable("No voice model")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}

extension SessionPresence {
    /// Nobody told who is here: nobody.
    public convenience init() { self.init(observe: { _ in {} }, read: { Facts(locked: true, onScreen: false) }) }
}

extension WakeController {
    /// Everything asked so far is done: a listener that was on its way is there, or is not coming.
    func settled() async { await settleForTesting() }
}

extension WindowsSessionAssembly {
    // MARK: - On and off

    /// "Acionar pela voz", its words or the model changed, or the app opened. It shows itself, so it needs somewhere to.
    @MainActor func applyWake(_ settings: WakeSettings = SavedSettings.conversation()) {
        guard uiHost != nil else { return }
        let wake = wakeOnMain
        if wake.controller == nil { connect(wake) }
        // Whoever turns the listening for the name off is done talking: the next request does not go on with the last one.
        let turnsOff = wake.chosen.isActive && !settings.isActive
        if turnsOff { recentRequest.conversation.forget() }
        wake.apply(settings)
        // Its sound goes once its microphone closed: until then somebody still listens. A request that runs is spared.
        if turnsOff {
            Task { @MainActor in
                await wake.controller?.settled()
                forgetSound(sparingWhoListens: true)
            }
        }
    }

    /// Closes everything.
    @MainActor func stopWake() async {
        guard let wake = voiceSession.wake else { return }
        wake.shutdown()
        await wake.controller?.settled()
    }

    /// The screen locked or only went dark, or somebody is here again: behind the lock, and with the screen off, nothing is heard.
    @MainActor func tellTheNameOfTheLock() async {
        guard let wake = voiceSession.wake else { return }
        if voiceSession.isAway || voiceSession.isDark { wake.setTesting(false) }
        // As it is now: the screen may have been unlocked before this had its turn.
        voiceSession.tellsOfTheLock?(voiceSession.isDark ? .displayOff : .displayOn)
        voiceSession.tellsOfTheLock?(voiceSession.isAway ? .screenLocked : .screenUnlocked)
        await wake.controller?.settled()
    }

    // MARK: - "Testar se ele me ouve", in Settings

    /// What the page shows of the test, and of what keeps the listening from running. Asked again and again while the test goes on, which
    /// ends by itself at the limit of the Mac.
    @MainActor func wakeTestSnapshot() -> WindowsWakeTestSnapshot {
        let wake = wakeOnMain, settings = WakeSettings.load()
        wake.tellTheTest(settings, isCommonWord: WindowsWakeTestSnapshot.isCommonWord)
        if let elapsed = wake.testStarted?.duration(to: .now) {
            if elapsed >= WakeVoiceTest.patience { wake.voiceTest.patienceEnded() }
            if elapsed >= WakeVoiceTest.limit { wake.setTesting(false) }
        }
        let status = wake.status
        return .init(isTesting: status.isTesting, canTest: wake.chosen.isActive && status.unavailability == nil && status.downloadProgress == nil,
                     test: wake.voiceTest, unavailability: status.unavailability, downloadProgress: status.downloadProgress,
                     downloadProblem: status.downloadProblem)
    }

    /// Nothing that is said in the test is done. Not behind the locked screen.
    @MainActor func setWakeTesting(_ testing: Bool) {
        guard !testing || !voiceSession.isAway else { return }
        wakeOnMain.setTesting(testing)
    }

    /// The shortcut opens nothing in the test, and the page says it is not needed.
    func shortcutInTheNameTest() { Task { @MainActor in _ = wakeOnMain.status.takesTheShortcut() } }

    /// "Tentar de novo".
    @MainActor func retryWake() { wakeOnMain.status.tryAgain() }

    /// What it understood in the place of the name counts as the name from now on.
    @MainActor func acceptWakeTestForm(_ form: String) {
        var settings = WakeSettings.load()
        settings.setPhrases(settings.phrases + [form])
        settings.save()
        applyWake(settings)
        wakeOnMain.voiceTest.settingsChanged(settings, isCommonWord: WindowsWakeTestSnapshot.isCommonWord)
    }

    /// "Manter a voz sempre pronta" or "Acionar pela voz" changed.
    func voiceSettingsChanged() async {
        if VoiceModelResidency.keepVoiceModelLoaded() || WakeSettings.load().isActive { parakeetInUse()?.prepare() }
        stateLock.withLock { voiceState.parakeet }?.residencyChanged()
        await applyWake()
    }

    /// The person closed what listens after a request.
    @MainActor func endTheWindow() { voiceSession.wake?.endWindow() }

    /// The stop of the pill with nothing running: the call being said opens nothing, and the open microphone closes.
    @MainActor func closeWhatListens() {
        guard let wake = voiceSession.wake else { return }
        if wake.earlyCall.isShown {
            wake.earlyCall.closed()
            uiHost?.overlayHide()
        }
        if wake.windowIsOpen { recentRequest.forget() }
        wake.endWindow()
    }

    /// Nothing asked is being done or heard.
    func isResting() async -> Bool {
        guard let session = currentSession() else { return true }
        let state = await session.state, isReadingAloud = await session.isReadingAloud
        return [.idle, .interrupted, .error].contains(state) || isReadingAloud
    }

    /// Where each request of the person starts and ends, for the only one who waits for the next sentence.
    var requests: RequestUnderWay {
        voiceSession.requests {
            RequestUnderWay(.init(
                started: { [weak self] in await self?.wakeOnMain.requestStarted(opensMicrophone: $0, isStillBeingSaid: $1) },
                ended: { [weak self] in await self?.wakeOnMain.requestEnded(goesOn: $0, wasStopped: $1) },
                isConversing: { [weak self] in self?.isConversing == true },
                isAtRest: { [weak self] in
                    guard let self, let session = currentSession() else { return true }
                    return isMidRequest ? false : await session.state == .idle
                }))
        }
    }

    /// The setup's test by speaking has the microphone for itself.
    @MainActor func voiceTestListens(_ listens: Bool) async {
        // A request that began meanwhile has the microphone, and tells of its own end.
        guard await !requests.isRunning else { return }
        let wake = wakeOnMain
        if listens { wake.requestStarted(opensMicrophone: true) } else { await wake.requestEnded(goesOn: false) }
    }

    @MainActor private var wakeOnMain: WindowsWakeState {
        if let made = voiceSession.wake { return made }
        let made = WindowsWakeState()
        voiceSession.wake = made
        return made
    }

    // MARK: - What it asks and does

    /// Whether the grammar does words after the name at once.
    private func actsAtOnce(_ words: String) -> Bool {
        guard let fastPath = stateLock.withLock({ fastPath }) else { return false }
        return HeardVoice.actsAtOnce(words, calledByName: true, fastPath: fastPath, locale: WakeSettings.recognizerLocale())
    }

    /// "Versailles abriu notas", with an application called so: an order that was only written wrong.
    private func isOrder(_ words: String) -> Bool {
        recentRequest.isAnswered(byName: words) || stateLock.withLock { fastPath }?.isAnOrderHeardWrong(words) == true
    }

    @MainActor private func connect(_ wake: WindowsWakeState) {
        let hooks = test, clock = hooks.clock ?? ContinuousWakeClock()
        let hears: @Sendable () -> Bool = { [weak self] in hooks.recognizer != nil || self?.hearsHere == true }
        let toldOfTheModel = OSAllocatedUnfairLock(initialState: false)
        let modelFailed: @Sendable () -> Void = { [weak self, weak wake] in
            Task { @MainActor in
                guard !toldOfTheModel.withLock({ $0 }), self?.uiOverlay?.showNotice(
                    WakeSettingsText.notListeningTitle(), WakeSettingsText.notListeningDetail(.recognizerFailed)) == true else { return }
                toldOfTheModel.withLock { $0 = true }
                // Not said again after a request.
                wake?.notListening.wasSaid(.recognizerFailed)
            }
        }
        var environment = WakeController.Environment(
            makeAudio: { [weak self, tail, voiceSession] in
                let microphone = MicrophoneWhileHere(base: hooks.nameMicrophone ?? WindowsAudioInput.ofTheName, isAway: { voiceSession.isAway })
                let model: @Sendable () -> WindowsParakeet? = { [weak self] in hooks.recognizer == nil ? self?.parakeetInUse() : nil }
                return hooks.nameMicrophone == nil ? NameMicrophone(microphone, tail: tail, model: model, modelFailed: modelFailed)
                    : NameMicrophone(microphone, tail: tail, mayOpen: { true }, model: model, modelFailed: modelFailed)
            },
            makeRecognizer: { [weak self] in
                if let recognizer = hooks.recognizer { return SpeechProviderWakeRecognizer(provider: recognizer, isOnDevice: true) }
                // Whichever is in use when somebody speaks.
                return LinuxWakeRecognizer(WindowsOnDeviceParakeetProvider.onlyHere(ParakeetInUse { [weak self] in self?.parakeetInUse() }))
            },
            unavailability: { [weak self] in
                guard let self else { return .speechModelNotInstalled }
                return hooks.recognizer == nil ? LinuxWakeRecognizer.unavailability(locale: $0, models: voiceModels) : nil
            },
            requestMicrophoneOpened: { [microphone] in for await _ in microphone.level { return } },
            assistantIsSpeaking: { [speakers] in await speakers.isPlaying },
            soundPlaying: { [soundPlaying] in soundPlaying() },
            isOrder: { [weak self] in self?.isOrder($0) == true },
            actsAtOnce: { [weak self] in self?.actsAtOnce($0) == true },
            nameSound: SoundOfTheName.inTheApp(),
            requestAtAPause: { [weak self] in
                guard let self, let fastPath = stateLock.withLock({ self.fastPath }) else { return nil }
                return RequestAtAPause(fastPath: fastPath, applicationNames: { [catalog] in catalog.snapshot().map(\.displayName) },
                                       locale: WakeSettings.recognizerLocale())
            },
            clock: clock,
            tail: tail,
            download: { [voiceModels] _, progress in try await LinuxWakeRecognizer.download(models: voiceModels, progress: progress) },
            knownVoiceLevel: { MicrophoneVoiceMemory().level })
        environment.pressIsTold = { [voiceSession] in voiceSession.isOpening }
        environment.nextPressIsTold = { [voiceSession] in voiceSession.pressWaits }
        let controller = WakeController(status: wake.status, environment: environment, presence: SessionPresence(observe: { [voiceSession] tell in
                voiceSession.tellsOfTheLock = tell
                return { voiceSession.tellsOfTheLock = nil }
            }, read: { [voiceSession] in .init(locked: !voiceSession.isMet, onScreen: true, displayAsleep: voiceSession.isDark) }))

        controller.open = { [weak self, weak wake] call in
            // Closed while it was being said: the person said no. Or said, in part, before the screen locked.
            guard let self, let wake, !wake.earlyCall.refuses(call),
                  let locks = voiceSession.presence(ofAVoiceSince: call.voiceSince) else { return false }
            let presses = voiceSession.presses
            Task { await self.answer(call, for: wake, locks: locks, presses: presses) }
            return true
        }
        // A browser builds its page only when asked: by the end of the sentence it is there.
        controller.callBegan = { [weak self] in self?.personCalled() }
        controller.callHeard = { [weak self, weak wake] in
            guard wake?.earlyCall.shows() == true else { return }
            self?.showCall(saying: $0)
        }
        controller.callLevel = { [weak self] in self?.uiHost?.setAudioLevel($0) }
        controller.callEnded = { [weak self, weak wake] in
            wake?.earlyCall.ended()
            self?.uiHost?.overlayHide()
        }
        controller.callHeld = { [weak self, weak wake] in if wake?.earlyCall.shows() == true { self?.showCall(saying: nil) } }
        controller.isForTheAssistant = { [weak self] request, playing in
            if StopPhrases.endsTheConversation(request) { return true }
            guard let self, let fastPath = stateLock.withLock({ self.fastPath }) else { return false }
            return recentRequest.accepts { [recentRequest] line in
                HeardVoice.isForTheAssistant(request, fastPath: fastPath, locale: WakeSettings.recognizerLocale(), soundPlaying: playing,
                                             lastActionLine: line, conversation: recentRequest.conversation, question: recentRequest.question())
            }
        }
        controller.measure = { [weak self] in await self?.whoSaid([$0.phrase, $0.request].compactMap { $0 }.joined(separator: " "), at: $0.wordTimes) }
        controller.measureBySound = { NativeMicrophone.voice(at: $0.wordTimes) }
        controller.personLeft = { [weak self] in
            self?.recentRequest.conversation.forget()
            Task { await self?.leaveConversation() }
        }
        controller.passesWhenNobodyCanTell = { [weak self] in
            guard let fastPath = self?.stateLock.withLock({ self?.fastPath }) else { return false }
            return HeardVoice.opensOrClosesByName($0, fastPath: fastPath, locale: WakeSettings.recognizerLocale())
        }
        controller.isNamedInFront = { [accessibility] in await NamedInFront.isNamed($0, by: accessibility) }
        controller.isItsTargetHere = { [weak self] in await self?.hasItsTarget($0, measured: $1) == true }
        controller.hearsCallsAgain = hears

        wake.hearsHere = hears
        wake.lastRequestOpened = { [weak self] in await self?.currentSession()?.lastTurnDid.hasOpened ?? false }
        wake.testChanged = { [voiceSession] in voiceSession.testsTheName = $0 }
        wake.tellHow = { [weak self] in
            if let self, let session = currentSession() { await tellHowToSpeakAgain(session) }
        }
        wake.tellNotListening = { [weak self, weak wake] in
            guard let self, let wake, let controller = wake.controller else { return }
            Task {
                guard await self.isResting(), await !controller.isBusy,
                      let reason = wake.notListening.reason(wake.status.unavailability, isSolvingItself: wake.status.downloadProgress != nil),
                      // Said already as the model did not load, which the status does not show until the listening fails by it.
                      reason == .recognizerFailed && toldOfTheModel.withLock({ $0 })
                        || self.uiOverlay?.showNotice(WakeSettingsText.notListeningTitle(), WakeSettingsText.notListeningDetail(reason)) == true else { return }
                wake.notListening.wasSaid(reason)
            }
        }
        let pill = OpenWindowPill(status: wake.status, name: { WakeSettings.load().phrases.first }, now: { clock.now },
                                  voice: { [weak self] in self?.uiHost?.setAudioLevel(Float($0)) }) { [weak self] shown in
            guard let shown else { self?.uiOverlay?.hideOpenMicrophone(); return }
            self?.uiOverlay?.showOpenMicrophone(remaining: shown.remaining, total: shown.total, face: shown.face)
        }
        wake.connect(controller) { [weak self, weak wake] until in
            self?.keepSound(forTheOpenWindow: until != nil)
            pill.windowChanged(until: until, total: WakeSettings.load().followUpSeconds)
            if until == nil, let ends = wake?.windowEnds, ends <= clock.now { self?.recentRequest.forgetLine() }
            wake?.windowEnds = until
        }
    }

    private func showCall(saying request: String?) {
        let words = request.flatMap { $0.isEmpty ? nil : WindowsOverlay.drawn($0) }
        uiHost?.overlayShow(stateCode: WindowsOverlay.stateCode(for: .listening), detail: words ?? appText("Pode falar", "You can speak"))
    }

    // MARK: - Calls

    /// What the call asks is done, or listened to. Not while something else goes on, nor after the screen locked since `locks`, nor with
    /// the key pressed since `presses`.
    @MainActor private func answer(_ call: WakeActivation, for wake: WindowsWakeState, locks: Int, presses: Int) async {
        await ensureSession()
        let requests = requests, isRunning = await requests.isRunning
        guard let session = currentSession(), let voice = voiceOfTheSession, await isResting(), !isRunning, !wake.isLate(call),
              voiceSession.isPresent(since: locks) else {
            // A request that runs brings the listening back at its own end.
            if !isRunning {
                wake.controller?.requestEnded(madeRequest: false)
                uiHost?.overlayHide()
            }
            return
        }
        guard await isTheBarLeaving() else {
            wake.controller?.callGivenUp()
            uiHost?.overlayHide()
            return
        }
        // Heard just before the setup's test began: the call has the microphone.
        await cancelSpokenTestListening(forRequest: true)
        guard let request = Self.request(of: call) else {
            await requests.begins(opensMicrophone: true)
            if voiceSession.nameGoesFirst(since: presses) { await listen(to: call, in: session, over: voice, locks: locks) }
            return await requests.cameBack(goesOn: false)
        }
        if StopPhrases.endsTheConversation(request) {
            recentRequest.forget()
            await session.dropWhichOne()
            uiHost?.overlayHide()
            return await wake.endWindowAfterRequest()
        }
        await requests.begins(opensMicrophone: true, isStillBeingSaid: call.isStillBeingSaid)
        if call.goesOnWith != nil { await session.goesOn(with: await session.lastTurnDid) }
        await LinuxVoiceSession.$asked.withValue(locks) { await session.runTurn(transcript: Self.transcript(of: call, saying: request)) }
        let stops = StopPhrases.stopsTheAssistant(request)
        if stops {
            // "Para" ends "Which one?" too. With nothing running to stop, the window goes on.
            await session.dropWhichOne()
            wake.nothingToStop()
        }
        await requests.cameBack(goesOn: !stops)
    }

    private func listen(to call: WakeActivation, in session: SessionCoordinator, over voice: CalledVoiceIO, locks: Int) async {
        await voice.expectVoice(like: call.voiceLevel)
        // They went on talking and none of it was written: the microphone of the request hears it again.
        let unfinished = call.isUnfinished ? unwritten(call) : nil
        let listens = await LinuxVoiceSession.$asked.withValue(locks) {
            await voice.asks(by: call.origin, unfinishedCall: unfinished) {
                await session.beginListening(locale: nil, cutsARequest: false)
            }
        }
        // Another request came first, and its own end says that this call was not heard.
        guard listens else {
            missedWords()
            return
        }
        guard call.isNotUnderstood, await session.state == .listening else { return }
        await overlay.show(state: .listening, detail: appText("Não entendi o pedido. Repita só o pedido.",
                                                              "I didn't catch that. Just say the request again."))
    }

    /// The bar with something written keeps the person's keyboard. It is asked of the shell, which may take its time.
    private func isTheBarLeaving() async -> Bool {
        guard let uiHost else { return true }
        return await Task.detached { uiHost.invocationGivesWay() }.value
    }

    private static func request(of call: WakeActivation) -> String? {
        call.request.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func transcript(of call: WakeActivation, saying request: String) -> Transcript {
        let now = Date()
        var transcript = Transcript(id: UUID(), text: request, isFinal: true, locale: speechLocale(), startedAt: now, updatedAt: now,
                                    providerID: "linux-wake", origin: call.origin, soundWhileSaid: call.soundWhileSaid,
                                    isJudgedRequest: call.isJudgedRequest, wordTimes: call.wordTimes)
        (transcript.measured, transcript.goesOn) = (call.measured, call.goesOn)
        (transcript.continuesLastAction, transcript.isStillBeingSaid) = (call.continuesLastAction, call.isStillBeingSaid)
        return transcript
    }

    /// Reads what the microphone of the request hears of the call as the listening for the name does.
    private func unwritten(_ call: WakeActivation) -> UnwrittenCall {
        var withoutTheName: (@Sendable (Transcript) -> String?)?
        if call.isByTheSound {
            withoutTheName = { [weak self, score = call.nameScore, voiceBegan = call.voiceBegan] said in
                NameInTheSound.request(in: said.text, score: score, wordTimes: said.wordTimes, voiceBegan: voiceBegan,
                                       actsAtOnce: { self?.actsAtOnce($0) == true })
            }
        }
        return UnwrittenCall(names: WakePhraseDetector(settings: .load(), isOrder: { [weak self] in self?.isOrder($0) == true }),
                             isInTheSound: { [tail] in tail.gaveTheCall }, requestWithoutTheName: withoutTheName)
    }
}
