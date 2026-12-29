import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A listening that gives up after a newer one has begun must not clear the marks of that newer one.
@Suite("Session: a listening that gives up late keeps the marks of the one after it", .timeLimit(.minutes(1)))
struct StaleListeningMarksTests {
    @Test func aStaleFailureKeepsTheLateMarkOfTheNewerListening() async throws {
        let session = LoopTestHarness(router: FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 10))]) })
        await session.overlay.setConfirmationBehavior(.deny())
        let parked = LoopLatch()
        await session.voice.stallTheNextStart(on: parked, failing: true)
        // The first listening's microphone takes its time to start.
        let older = Task { await session.coordinator.beginListening(cutsARequest: false, isLate: false) }
        #expect(await parked.waitUntilEntered())
        // A newer listening begins meanwhile, for what was said long ago.
        #expect(await session.coordinator.beginListening(cutsARequest: false, isLate: true))
        // The older one now fails. Its failure is not the newer listening's: what that one heard is still asked about first.
        await parked.open()
        _ = await older.value
        var heard = LoopTestFixtures.transcript("abre o editor de exemplo")
        heard.origin = .shortcut
        await session.coordinator.handleTranscript(heard)
        #expect(await waitUntil { await session.overlay.confirmationRequests.count == 1 }, "the late words are asked about")
        #expect(await waitUntil { await !session.coordinator.hasRequest })
        #expect(await session.executor.executedSteps.isEmpty, "nothing runs without the answer")
        await session.coordinator.stop()
    }
}
