import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

private struct Quiet: MediaPlaybackProbing {
    func isAudioPlaying() async -> Bool? { false }
    func isAnySoundPlaying() async -> Bool? { false }
    func isInACall() async -> Bool? { false }
}

private struct NoRouter: TurnRouter {
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute { throw CancellationError() }
}

private struct NoVoice: VoiceIO {
    let events = AsyncStream<VoiceEvent> { $0.finish() }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}

@Suite("What takes the sound away under a question")
struct SoundSilencerTests {
    @Test("The session of the app has the one that lowers the sound to listen, and a run of a test touches no volume")
    func wiring() throws {
        let bench = try Bench()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        #expect(connected(assembly).soundSilencer as? ListeningVolume === assembly.listeningVolume)
        #expect(connected(assembly).mediaPlayback is LinuxMedia)
        assembly.test = .init(playback: Quiet())
        #expect(connected(assembly).soundSilencer == nil)
        #expect(connected(assembly).mediaPlayback is Quiet)
    }
}

/// What the screen side of a session gives to the loop.
func connected(_ assembly: WindowsSessionAssembly) -> SessionCoordinator.Dependencies {
    var dependencies = SessionCoordinator.Dependencies(
        router: NoRouter(), gate: SafetyStepGate(), executor: FakeHands(), observer: FakeEyes(), voice: NoVoice(), overlay: FakeOverlay(),
        journal: ActionJournal(), eventBus: EventBus())
    assembly.connectScreen(to: &dependencies)
    return dependencies
}

private struct FakeHands: StepExecutor {
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult { ActionExecutionResult(step: step, outcome: .success, duration: .zero) }
    func resetInterruptState() async {}
    func stopMonitoring() {}
}

private struct FakeEyes: Observer {
    func currentObservation() async throws -> ObservationUpdate { throw CancellationError() }
    func reobserve(after action: Action) async throws -> ObservationUpdate { throw CancellationError() }
}
