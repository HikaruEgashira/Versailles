import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// Hands that stay in the first step until they are let go, or until the request stops.
private actor HeldHands: StepExecutor {
    private(set) var actions: [Action] = []
    private let (began, begin) = AsyncStream<Void>.makeStream(), (ended, end) = AsyncStream<Void>.makeStream()
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        actions.append(step.action)
        begin.yield()
        for await _ in ended { break }
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
    nonisolated func isWorking() async { for await _ in began { break } }
    nonisolated func letGo() { end.finish() }
}

@Suite struct MovementStopsTests {
    @Test(.timeLimit(.minutes(1))) func whatTheExtensionTellsOfTheMouseIsAMovement() async {
        let gnome = FakeShell(), input = LinuxInputDriver(shell: GnomeShell(bus: gnome.way))
        var events = input.userActivityWithPoint.makeAsyncIterator()
        gnome.tell("move", #"{"x":10,"y":20}"#)
        let heard = await events.next()
        #expect(heard?.0 == .mouseMoved && heard?.1 == Point(x: 10, y: 20))
    }

    @Test(.timeLimit(.minutes(1))) func whatTheExtensionTellsOfTheWheelIsAScroll() async {
        let gnome = FakeShell(), input = LinuxInputDriver(shell: GnomeShell(bus: gnome.way))
        var events = input.userActivityWithPoint.makeAsyncIterator()
        gnome.tell("scroll", #"{"x":10,"y":20}"#)
        let heard = await events.next()
        #expect(heard?.0 == .scrollWheel && heard?.1 == Point(x: 10, y: 20))
    }

    @Test(.timeLimit(.minutes(1))) func movingTheMouseStopsARequestAsOnTheMac() async throws {
        let bench = try Bench(), hands = HeldHands()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        assembly.test = .init(observer: EditorInFront(), executor: hands)
        // The one that acts listens too, on its own, while a step runs.
        #expect(assembly.makeExecutor().configuration.interruptOnMouseMove)
        await assembly.setSilentMode(true)
        await assembly.start()
        await assembly.hasOnly(["Calculadora", "Relógio"].map { InstalledApp(displayName: $0, bundleID: "org.example.\($0)", path: "/usr/bin/true") })
        let events = await assembly.eventBus.subscribe()
        let request = Task { await assembly.submitText("abra a calculadora e abra o relógio") }
        await hands.isWorking()
        let session = try #require(assembly.currentSession())
        let moved = Task { await session.handleUserInputEvent(.mouseMoved) }
        // It did not stop: let it end, and say so.
        let giveUp = Task {
            try await Task.sleep(for: .seconds(5))
            hands.letGo()
        }
        for await event in events {
            if case let .interrupted(source) = event { #expect(source == .userMouse); break }
            if case .stateChanged(.idle) = event { Issue.record("the movement did not stop it"); break }
        }
        giveUp.cancel()
        hands.letGo()
        await moved.value
        await request.value
        #expect(await hands.actions.count == 1, "the second program is not opened")
        await assembly.stop()
    }
}
