import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What Settings and the setup ask of the session, and what it tells them.
extension WindowsSessionAssembly {
    func isBusyForVoiceTest() async -> Bool {
        if await requests.isRunning || isConversing || isWaitingForWords { return true }
        guard let session = currentSession() else { return false }
        return !(await session.state.isResting)
    }

    func beginMicrophoneTest(
        limit: Duration = .seconds(60),
        onLevel: @escaping @Sendable (Int) -> Void,
        onEnded: @escaping @Sendable (Bool) -> Void
    ) async -> MicrophoneTestStartResult {
        // A stop that comes from here on, while anything below is still waited for, keeps the microphone closed.
        let entry = stateLock.withLock { voiceState.microphoneTestGeneration }
        if await isBusyForVoiceTest() { return .busy }
        let claimed = stateLock.withLock { () -> (earlier: MicrophoneTestCapture?, generation: UInt64)? in
            guard voiceState.microphoneTestGeneration == entry else { return nil }
            voiceState.microphoneTestGeneration &+= 1
            return (voiceState.microphoneTestCapture, voiceState.microphoneTestGeneration)
        }
        guard let (earlier, generation) = claimed else { return .failed }
        if let earlier {
            await close(earlier)
            await voiceTestListens(false)
        }
        if await isBusyForVoiceTest() { return .busy }
        let capture = MicrophoneTestCapture(input: listening.requests, limit: limit)
        let registered = stateLock.withLock { () -> Bool in
            guard voiceState.microphoneTestGeneration == generation else { return false }
            voiceState.microphoneTestCapture = capture
            return true
        }
        guard registered else { return .failed }
        await voiceTestListens(true)
        let stillBeforeStart = stateLock.withLock {
            voiceState.microphoneTestGeneration == generation && voiceState.microphoneTestCapture === capture
        }
        guard stillBeforeStart else {
            await voiceTestListens(false)
            return await requests.isRunning ? .busy : .failed
        }
        do {
            try await capture.start(onLevel: onLevel) { [weak self] failed in
                guard let self else { return }
                let cleared = self.stateLock.withLock { () -> Bool in
                    guard self.voiceState.microphoneTestCapture === capture else { return false }
                    self.voiceState.microphoneTestCapture = nil
                    return true
                }
                if cleared {
                    await self.voiceTestListens(false)
                }
                onEnded(failed)
            }
            let stillCurrent = stateLock.withLock {
                voiceState.microphoneTestGeneration == generation && voiceState.microphoneTestCapture === capture
            }
            guard stillCurrent else {
                await capture.stop()
                await voiceTestListens(false)
                onLevel(0)
                return await requests.isRunning ? .busy : .failed
            }
            return .started
        } catch {
            let stillOurs = stateLock.withLock { () -> Bool in
                guard voiceState.microphoneTestCapture === capture else { return false }
                voiceState.microphoneTestCapture = nil
                return true
            }
            if stillOurs {
                await voiceTestListens(false)
            }
            return .failed
        }
    }

    /// It keeps its place until it is closed: a request that begins meanwhile waits for the microphone too.
    private func close(_ capture: MicrophoneTestCapture, notifyEnded: Bool = false) async {
        await capture.stop(notifyEnded: notifyEnded)
        stateLock.withLock {
            if voiceState.microphoneTestCapture === capture { voiceState.microphoneTestCapture = nil }
        }
    }

    func stopMicrophoneTest(forRequest: Bool = false) async {
        let (capture, onStopped) = stateLock.withLock { () -> (MicrophoneTestCapture?, (@Sendable () -> Void)?) in
            voiceState.microphoneTestGeneration &+= 1
            return (voiceState.microphoneTestCapture, test.microphoneTestStopped)
        }
        onStopped?()
        guard let capture else { return }
        // One that is closing already is only waited for by a request.
        if !forRequest, await capture.stopped { return }
        await close(capture, notifyEnded: forRequest)
        if !forRequest {
            await voiceTestListens(false)
        }
    }

    func whySpokenTestDidNotListen(_ error: any Error) -> String { VoiceProblem.describing(error).message() }

    /// Before the microphone: with nothing to understand it, or nothing to open, it would only end in "listening was interrupted".
    func whyItCannotHear() async -> VoiceTrouble? {
        let hasVoice = hearsSpeech
        // What only matters without a voice is not read at every press of the shortcut.
        let online = hasVoice ? nil : (try? configurationStore.load()).flatMap(WindowsProviderForm.speech)
        var hasItsKey = false
        if let ref = online?.secretRef { hasItsKey = (try? await secrets.secret(for: ref)) != nil }
        // A recording in its place is always there, and needs no permission.
        var microphone = PermissionStatus.granted
        if let device = self.microphone as? WindowsAudioInput {
            microphone = await WindowsPermissionsProvider(hasMicrophone: { device.isThere }).status(.microphone)
        }
        return VoiceTrouble.known(hasVoice: hasVoice, online: online, hasItsKey: hasItsKey, microphone: microphone)
    }

    /// On the pill for as long as it takes to read, and kept for Settings.
    func say(_ trouble: VoiceTrouble) {
        let number = lastVoiceTrouble.keep(trouble)
        guard let uiHost else { return }
        uiHost.overlayShow(stateCode: WindowsOverlay.stateCode(for: .error), detail: trouble.why)
        Task {
            try? await Task.sleep(for: .seconds(6))
            // What came since on the pill is not this.
            guard lastVoiceTrouble.isStill(number), await currentSession()?.state == .idle else { return }
            uiHost.overlayHide()
        }
    }
}
