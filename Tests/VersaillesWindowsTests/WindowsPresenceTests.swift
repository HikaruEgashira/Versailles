import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

/// V19 & T52: nobody at the computer — closes the microphone, forgets the conversation, blocks screen actions
/// while locked, and resumes cleanly when the person comes back.
@Suite("Presence and session lock safety", .timeLimit(.minutes(2)))
struct WindowsPresenceTests {
    private static let sampleApp = AppRef(bundleID: "com.example.notepad", name: "Bloco de Notas", pid: 4242)

    private final class PresenceHarness: @unchecked Sendable {
        @MainActor var facts = SessionPresence.Facts(locked: false, onScreen: true)
        /// The session and the listening for the name each observe with their own.
        @MainActor private var sinks: [@MainActor @Sendable (SessionPresence.Signal) -> Void] = []

        @MainActor func makePresence() -> SessionPresence {
            var mine = -1
            return SessionPresence(
                observe: { [unowned self] deliver in
                    mine = sinks.count
                    sinks.append(deliver)
                    return { [weak self] in self?.sinks[mine] = { _ in } }
                },
                read: { [unowned self] in facts },
                settle: .milliseconds(10)
            )
        }

        @MainActor func lock() {
            facts.locked = true
            send(.screenLocked)
        }

        @MainActor func send(_ signal: SessionPresence.Signal) {
            for sink in sinks { sink(signal) }
        }

        @MainActor func unlock() {
            facts.locked = false
            for sink in sinks { sink(.screenUnlocked) }
        }
    }

    private struct StaticClickRouter: TurnRouter {
        let step: ActionStep
        func warmUp() async {}
        func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
        func cancelSpeculation() async {}
        func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
            .local(steps: [step])
        }
        func route(transcript: Transcript, context: RoutingContext, preparedRoute: PreparedRoute?) async throws -> TurnRoute {
            .local(steps: [step])
        }
    }

    /// The request it is given goes on until it is let go, or stopped.
    private actor HeldRouter: TurnRouter {
        private(set) var asked: [String] = []
        private(set) var stopped: [String] = []
        private var isHeld = true
        func letGo() { isHeld = false }
        func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
            asked.append(transcript.text)
            do {
                while isHeld { try await Task.sleep(for: .milliseconds(3)) }
            } catch {
                stopped.append(transcript.text)
                throw error
            }
            return .local(steps: [])
        }
    }

    private final class IdleVoice: VoiceIO, @unchecked Sendable {
        let events = AsyncStream<VoiceEvent> { _ in }
        let level = AsyncStream<Float> { _ in }
        let errors = AsyncStream<VersaillesError> { _ in }
        func startListening(locale: String, format: AudioFormat) async throws {}
        func stopListening() async {}
        func speak(_ text: String, voice: String?, locale: String) async throws {}
        func stopSpeaking() async {}
    }

    @Test func noActionFiresWhileSessionIsLockedAndResumesAfterUnlock() async throws {
        let harness = PresenceHarness()
        let presence = await MainActor.run {
            let p = harness.makePresence()
            p.start { _ in }
            return p
        }
        defer { Task { @MainActor in presence.stop() } }

        let input = FakeInputDriver()
        let apps = FakeApplicationController(runningApplications: [Self.sampleApp])
        let button = ScreenElement(
            id: ElementID(rawValue: "btn-ok"),
            role: .button,
            rawRole: "AXButton",
            title: "OK",
            frame: Rect(x: 100, y: 100, width: 80, height: 30),
            actions: ["AXPress"]
        )
        let accessibility = FakeAccessibilityReader(snapshots: [
            AccessibilitySnapshot(app: Self.sampleApp, elements: [button], capturedAt: Date())
        ], frontmost: Self.sampleApp)
        let screen = FakeScreenSource()
        let observer = ScreenObserver(accessibilityReader: accessibility, screenSource: screen)
        let eventBus = EventBus()
        let executor = ActionExecutor(
            input: input,
            applications: apps,
            accessibility: accessibility,
            eventBus: eventBus,
            configuration: ActionExecutorConfiguration(interruptOnMouseMove: false),
            textInserter: FakeTextInserter(),
            pointerGuide: FakePointerGuide(),
            logSink: FakeLogSink()
        )
        let step = ActionStep(
            id: Foundation.UUID(),
            action: .click(target: .point(Point(x: 140, y: 115)), button: .left, count: 1),
            origin: .fastPath
        )
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: StaticClickRouter(step: step),
                gate: SafetyStepGate(),
                executor: executor,
                observer: observer,
                voice: IdleVoice(),
                overlay: FakeOverlay(),
                journal: ActionJournal(),
                eventBus: eventBus,
                confirmPresent: { await MainActor.run { presence.confirmPresent() } }
            )
        )
        await coordinator.start(monitorVoice: false)
        defer { Task { await coordinator.stop() } }

        // Lock the session: no input primitive may reach the screen.
        await MainActor.run { harness.lock() }
        let now = Date()
        let blockedTurn = Transcript(
            id: Foundation.UUID(),
            text: "clica",
            isFinal: true,
            locale: "pt-BR",
            startedAt: now,
            updatedAt: now,
            providerID: FastPathEngine.typedProviderID
        )
        await coordinator.runTurn(transcript: blockedTurn)
        #expect(input.recordedPrimitives().isEmpty, "no action may execute while the session is locked")

        // Unlock: the person is back, and the next request executes normally.
        await MainActor.run { harness.unlock() }
        let allowedTurn = Transcript(
            id: Foundation.UUID(),
            text: "clica",
            isFinal: true,
            locale: "pt-BR",
            startedAt: now,
            updatedAt: now,
            providerID: FastPathEngine.typedProviderID
        )
        await coordinator.runTurn(transcript: allowedTurn)
        #expect(!input.recordedPrimitives().isEmpty, "actions resume once the session is unlocked")
    }

    @Test func lockingClosesOpenMicrophoneAndForgetsConversation() async throws {
        let harness = PresenceHarness()
        let device = FakeWindowsMicrophone()
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            microphone: WindowsAudioInput(device: device.opened),
            voicesFolder: folderWithNoVoices(), presence: { harness.makePresence() }
        )
        await assembly.start()
        defer { Task { await assembly.stop() } }

        // Open the microphone ahead and record a recent conversation turn.
        await assembly.listening.openAhead(WindowsHoldToTalk.inputOfARequest)
        await device.isListenedTo()
        assembly.recentRequest.conversation.note(
            .init(said: "quanto é 20 vezes 30", outcome: .answered("20 × 30 = 600"), thread: .sum(.init(value: 600))),
            at: .now
        )
        #expect(!assembly.recentRequest.conversation.exchanges().isEmpty)

        // Lock the session: presence triggers handlePersonLeft().
        await MainActor.run { harness.lock() }
        await device.isClosed()
        #expect(device.references == 0, "the microphone must close when the person leaves")
        #expect(assembly.recentRequest.conversation.exchanges().isEmpty, "conversation must be forgotten on lock")
        #expect(await assembly.confirmSessionPresent() == false)

        // Unlock: presence returns to normal.
        await MainActor.run { harness.unlock() }
        #expect(await assembly.confirmSessionPresent() == true)
    }

    /// The person may be right there, waiting for it: only a lock, sleep or another user stop what was asked, and empty the line.
    @Test(arguments: [SessionPresence.Signal.screenLocked, .willSleep, .sessionResigned], [false, true])
    func onlyThePersonLeavingStopsWhatWasAsked(gone: SessionPresence.Signal, withTheDisplayOff: Bool) async throws {
        let harness = PresenceHarness(), router = HeldRouter()
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString)),
            microphone: WindowsAudioInput(device: FakeWindowsMicrophone().opened), voicesFolder: folderWithNoVoices(), presence: { harness.makePresence() })
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer, hooks.executor) = (router, NotepadInFront(), HandsThatOnlyCount())
        assembly.use(hooks)
        await assembly.start()
        await assembly.ensureSession()
        let live = try #require(assembly.voiceState.called?.live)
        assembly.recentRequest.conversation.note(.init(said: "quanto é 20 vezes 30", outcome: .answered("600"), thread: .sum(.init(value: 600))), at: .now)
        let now = Date()
        let requests = ["abre a pintura", "abre as fotos"].map {
            LiveSpeechRequest(kind: .finalTurn(Transcript(id: Foundation.UUID(), text: $0, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                                          providerID: "teste")), detail: $0, clause: .other)
        }
        await MainActor.run { live.live.enqueue(requests) }
        await pollWhile { await router.asked.isEmpty }

        if withTheDisplayOff {
            await MainActor.run { harness.send(.displayOff) }
            try await Task.sleep(for: .milliseconds(100))
            #expect(!assembly.recentRequest.conversation.exchanges().isEmpty)
            #expect(await assembly.confirmSessionPresent())
            #expect(await router.stopped.isEmpty)
            #expect(await live.live.hasOneWaiting)
        }
        await MainActor.run { harness.send(gone) }
        #expect(await assembly.confirmSessionPresent() == false)
        await pollWhile { await router.stopped.isEmpty }
        await pollWhile { await live.live.queueTask != nil }
        #expect(await router.asked == ["abre a pintura"], "what waited for it never begins")
        #expect(assembly.recentRequest.conversation.exchanges().isEmpty)
        await assembly.stop()
    }

    /// Turned on or off, the listening for the name takes nothing from the session, and hears of the lock itself.
    @Test(arguments: [true, false]) @MainActor func theListeningForTheNameHasItsOwnPresence(_ isOn: Bool) async throws {
        let harness = PresenceHarness()
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            microphone: WindowsAudioInput(device: FakeWindowsMicrophone().opened), voicesFolder: folderWithNoVoices(),
            presence: { harness.makePresence() }
        )
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: isOn, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await assembly.start()
        for _ in 0..<500 where assembly.presenceForWake.isObserving != isOn { try await Task.sleep(for: .milliseconds(10)) }
        #expect(assembly.presenceForWake.isObserving == isOn)
        assembly.recentRequest.conversation.note(
            .init(said: "quanto é 20 vezes 30", outcome: .answered("20 × 30 = 600"), thread: .sum(.init(value: 600))), at: .now)

        harness.lock()
        #expect(assembly.recentRequest.conversation.exchanges().isEmpty)
        #expect(!assembly.presenceForWake.isPresent)
        #expect(await assembly.confirmSessionPresent() == false)
        await assembly.stop()
    }

    /// Off, and only then: another name, or the same settings again, take nothing from the conversation.
    @Test @MainActor func turningTheNameOffForgetsWhatWasSaid() async {
        let harness = PresenceHarness()
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            microphone: WindowsAudioInput(device: FakeWindowsMicrophone().opened), voicesFolder: folderWithNoVoices(),
            presence: { harness.makePresence() }
        )
        func apply(_ isOn: Bool, _ name: String) { assembly.applyWakeNow(WakeSettings(isEnabled: isOn, phrases: [name], preferredLanguages: ["pt-BR"])) }
        apply(true, "Versailles")
        assembly.recentRequest.conversation.note(
            .init(said: "quanto é 20 vezes 30", outcome: .answered("20 × 30 = 600"), thread: .sum(.init(value: 600))), at: .now)
        apply(true, "Computador")
        #expect(!assembly.recentRequest.conversation.exchanges().isEmpty)
        apply(false, "Computador")
        #expect(assembly.recentRequest.conversation.exchanges().isEmpty)
        assembly.stopWake()
    }

    /// A display that went off or a session disconnected is not said to be a locked screen.
    @Test func onlyALockIsCalledALock() {
        func said(_ absences: Set<SessionPresence.Absence>, _ screen: ScreenOutOfReach?) -> ScreenOutOfReach? {
            WindowsSessionAssembly.reasonForLeaving(absences: absences, screen: screen)
        }
        #expect(said([.locked], nil) == .locked && said([], .locked) == .locked && said([.displayOff, .locked], nil) == .locked)
        for gone in [SessionPresence.Absence.displayOff, .asleep, .otherUser] {
            #expect(said([gone], nil) == nil && said([gone], .systemWindow) == nil && said([gone], .unknownScreen) == nil, "\(gone)")
        }
    }
}

extension WindowsPillTests {
    /// Sends real WTS and power broadcast messages to the hidden `VersaillesKeys` window and verifies
    /// that `WindowsUIHost` delivers every presence signal (lock, unlock, sleep, wake, display off/on).
    @Test(.timeLimit(.minutes(1))) func keysWindowDeliversPresenceSignals() async throws {
        let host = WindowsUIHost()
        defer { host.stop() }
        let (signals, yieldSignal) = AsyncStream<SessionPresence.Signal>.makeStream()
        let token = host.addPresenceListener { yieldSignal.yield($0) }
        defer { host.removePresenceListener(token) }

        let target = try #require(ownWindow("VersaillesKeys"))
        func send(_ msg: Int32, _ w: Int32, _ l: LPARAM = 0) {
            SendMessageW(target, UINT(msg), WPARAM(w), l)
        }
        send(WM_WTSSESSION_CHANGE, WTS_SESSION_LOCK)
        send(WM_WTSSESSION_CHANGE, WTS_SESSION_UNLOCK)
        send(WM_WTSSESSION_CHANGE, WTS_CONSOLE_DISCONNECT)
        send(WM_WTSSESSION_CHANGE, WTS_CONSOLE_CONNECT)
        send(WM_POWERBROADCAST, PBT_APMSUSPEND)
        send(WM_POWERBROADCAST, PBT_APMRESUMEAUTOMATIC)

        // GUID_CONSOLE_DISPLAY_STATE with Data[0] = 0 (off) then 1 (on).
        var setting = POWERBROADCAST_SETTING()
        setting.PowerSetting = GUID(
            Data1: 0x6FE69556,
            Data2: 0x704A,
            Data3: 0x47A0,
            Data4: (0x8F, 0x24, 0xC2, 0x8D, 0x93, 0x6F, 0xDA, 0x47)
        )
        setting.DataLength = DWORD(MemoryLayout<DWORD>.size)
        // POWERBROADCAST_SETTING ends with a 1-byte Data array; allocate enough space for a DWORD payload.
        let totalSize = MemoryLayout<POWERBROADCAST_SETTING>.size + MemoryLayout<DWORD>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: totalSize, alignment: MemoryLayout<POWERBROADCAST_SETTING>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: totalSize)
        raw.storeBytes(of: setting, as: POWERBROADCAST_SETTING.self)
        let dataOffset = MemoryLayout<POWERBROADCAST_SETTING>.offset(of: \.Data)!
        raw.storeBytes(of: DWORD(0), toByteOffset: dataOffset, as: DWORD.self)
        send(WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE, LPARAM(Int(bitPattern: raw)))
        raw.storeBytes(of: DWORD(1), toByteOffset: dataOffset, as: DWORD.self)
        send(WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE, LPARAM(Int(bitPattern: raw)))

        yieldSignal.finish()
        var received: [SessionPresence.Signal] = []
        for await signal in signals { received.append(signal) }
        // Windows tells of the display that is on by itself, a moment after it is asked to.
        #expect(received.last == .displayOn)
        #expect(received.filter { $0 != .displayOn } == [
            .screenLocked, .screenUnlocked, .sessionResigned, .sessionActivated, .willSleep, .didWake, .displayOff,
        ])
    }
}
