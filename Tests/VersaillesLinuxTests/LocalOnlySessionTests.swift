import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// The same screen on every computer.
struct EditorInFront: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(app: AppRef(bundleID: "org.example.Editor", name: "Editor", pid: 7), elements: [], capturedAt: Date()))
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
}

/// Keeps what it is asked to do, and does nothing.
actor HandsThatOnlyCount: StepExecutor {
    private(set) var actions: [Action] = []
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        actions.append(step.action)
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

/// The app's own session, with a service for each thing one can do, a key for each, and every way out of this computer watched.
@Suite struct LocalOnlySessionTests {
    enum Welcome: CaseIterable { case choseLocalOnly, cannotBeRead, choseServices }

    @Test(arguments: Welcome.allCases) func nothingLeavesThisComputerWhenThePersonChoseSo(_ welcome: Welcome) async throws {
        let services = ProvidersConfiguration.presets(on: .linux).map { service in
            var service = service
            service.enabled = true
            return service
        }
        let bench = try Bench(saved: services), transport = MockHTTPTransport(), overlay = FakeOverlay(), hands = HandsThatOnlyCount()
        defer { bench.end() }
        for key in services.compactMap(\.secretRef) { try await bench.secrets.setSecret(Secret("chave-inventada"), for: key) }
        let file = bench.store.fileURL.deletingLastPathComponent().appendingPathComponent("onboarding.json")
        switch welcome {
        case .choseLocalOnly: try LocalOnlyChoice.set(true, in: OnboardingStateStore(fileURL: file))
        case .cannotBeRead: try Data("{".utf8).write(to: file)
        case .choseServices: try LocalOnlyChoice.set(false, in: OnboardingStateStore(fileURL: file))
        }
        let isLocal = welcome != .choseServices

        let assembly = WindowsSessionAssembly(overlay: overlay, secrets: bench.secrets, transport: transport, configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        assembly.test = .init(observer: EditorInFront(), executor: hands)
        await assembly.setSilentMode(true)
        let registry = await assembly.buildRegistry().registry
        #expect(await registry.speechToTextProvider() == nil || !isLocal, "what is said stays here")
        #expect(await registry.textToSpeechProvider() == nil || !isLocal, "and what is answered")
        await assembly.start()
        #expect(assembly.hearsSpeech != isLocal, "with no voice on this computer there is nobody to hear")
        await assembly.hasOnly([InstalledApp(displayName: "Calculadora", bundleID: "org.example.Calculator", path: "/usr/bin/true")])

        await assembly.submitText("abra a calculadora")
        #expect(await hands.actions.count == 1, "what this computer can do alone is done")
        await assembly.submitText("escreva um poema sobre o mar e a saudade")
        await assembly.stop()

        #expect(await hands.actions.count == 1)
        #expect(transport.recordedRequests().isEmpty == isLocal)
        let says = overlay.recordedStates().compactMap(\.detail).contains { $0.contains(SpokenMessages.localModeOnly()) }
        #expect(says == isLocal, "it says why it does no more, and where to change it")
    }

    /// Two programs of one name: only the tag says which.
    @Test func theProgramTaggedInTheBarIsTheOneThatOpens() async throws {
        let bench = try Bench(saved: []), hands = HandsThatOnlyCount()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        assembly.test = .init(observer: EditorInFront(), executor: hands)
        await assembly.setSilentMode(true)
        await assembly.start()
        await assembly.hasOnly(["org.example.Notas", "org.example.OutrasNotas"].map { InstalledApp(displayName: "Notas", bundleID: $0, path: "/usr/bin/true") })

        await assembly.submitText("abre @Notas", mentioning: [MentionedApplication(bundleID: "org.example.OutrasNotas", displayName: "Notas")])
        await assembly.stop()

        #expect(await hands.actions == [.openApplication(name: "org.example.OutrasNotas")])
    }
}

extension WindowsSessionAssembly {
    /// The programs of the test, for as long as it lasts: a name that is not found reads those of this computer again, 5 s after the
    /// last time, and they would take the place of these.
    func hasOnly(_ apps: [InstalledApp]) async {
        catalog.setMissHandler(nil)
        await stateLock.withLock { readingApplications }?.value
        catalog.replaceApps(apps)
    }
}
