import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// What was said with the shortcut held only got its turn long after it was let go.
@Suite("Session: a request that waited too long is asked about first", .timeLimit(.minutes(5)))
struct LateRequestTests {
    private let session: LoopTestHarness
    private let said = "abre o editor de exemplo"

    init() {
        session = LoopTestHarness(router: FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 10))]) })
    }

    private func hears(isLate: Bool) async {
        #expect(await session.coordinator.beginListening(cutsARequest: false, isLate: isLate))
        var heard = LoopTestFixtures.transcript(said)
        heard.origin = .shortcut
        await session.coordinator.handleTranscript(heard)
    }

    private func isAsked() async -> Bool { await waitUntil { [coordinator = session.coordinator] in await coordinator.hasPendingConfirmation } }
    private func isAtRest() async -> Bool {
        await waitUntil { [coordinator = session.coordinator] in
            let isBusy = await coordinator.hasRequest, state = await coordinator.state
            return !isBusy && state == .idle
        }
    }

    @Test("it is asked about also with the confirmations of the gate off")
    func askedWithConfirmationsOff() async {
        var configuration = SessionCoordinatorConfiguration()
        configuration.asksForConfirmation = false
        let session = LoopTestHarness(router: FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 10))]) },
                                      overlay: LoopFakeOverlay(confirmationBehavior: .deny()), configuration: configuration)
        #expect(await session.coordinator.beginListening(cutsARequest: false, isLate: true))
        var heard = LoopTestFixtures.transcript(said)
        heard.origin = .shortcut
        await session.coordinator.handleTranscript(heard)
        #expect(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        #expect(await waitUntil { await session.coordinator.state == .idle })
        #expect(await session.executor.executedSteps.isEmpty)
        await session.coordinator.stop()
    }

    private var routed: [String] { get async { await session.router.routedTranscripts.map(\.text) } }

    @Test("it shows what was heard, and a tap decides", arguments: [true, false])
    func aTapDecides(isWanted: Bool) async throws {
        await session.overlay.setConfirmationBehavior(isWanted ? .approve() : .deny())
        await hears(isLate: true)
        #expect(await isAtRest())
        let questions = await session.overlay.confirmationRequests
        #expect(questions.count == 1)
        #expect(try #require(questions.first).onScreen.contains(said))
        #expect(await routed == (isWanted ? [said] : []))
        #expect(await session.executor.executedSteps.count == (isWanted ? 1 : 0))
        await session.coordinator.stop()
    }

    @Test("so does a yes or a no", arguments: ["sim", "não"])
    func aWordDecides(answer: String) async {
        await hears(isLate: true)
        #expect(await isAsked())
        #expect(await routed.isEmpty, "nothing is done, nor sent to a model, before the answer")
        // As the shortcut held: said a moment after the question can be read.
        session.time.advance(by: .seconds(1))
        var word = LoopTestFixtures.transcript(answer)
        (word.origin, word.heardSince) = (.shortcut, session.time.host)
        await session.coordinator.handleTranscript(word)
        #expect(await isAtRest())
        #expect(await routed == (answer == "sim" ? [said] : []))
        await session.coordinator.stop()
    }

    @Test("with no answer it is not done, and the person is told")
    func nobodyAnswers() async {
        await hears(isLate: true)
        #expect(await isAsked())
        // Only the question's own limit: the turn's would end it another way.
        let limit = SessionCoordinatorConfiguration().confirmationTimeout
        let isOver = await session.time.advanceUntil(within: limit) { [coordinator = session.coordinator] in
            await !coordinator.hasPendingConfirmation
        }
        #expect(isOver)
        #expect(await isAtRest())
        #expect(await routed.isEmpty)
        #expect(await session.overlay.states.contains { $0.1 == LateRequest.notDone() })
        await session.coordinator.stop()
    }

    @Test("one that did not wait long is just done, and so is the next one after a late one")
    func notLate() async {
        await session.overlay.setConfirmationBehavior(.approve())
        await hears(isLate: true)
        #expect(await isAtRest())
        await hears(isLate: false)
        #expect(await isAtRest())
        #expect(await session.overlay.confirmationRequests.count == 1)
        #expect(await routed == [said, said])
        await session.coordinator.stop()
    }

    @Test("only the pill has the words of the person", arguments: ["pt-BR", "en-US"])
    func onlyDrawn(language: String) throws {
        let question = LateRequest.question(said, expiresAt: Date(), preferredLanguages: [language])
        #expect(question.onScreen.contains(said))
        #expect(!question.summary.contains(said))
        #expect(try !String(decoding: JSONEncoder().encode(question), as: UTF8.self).contains(said))
    }

    @Test("ending listening clears lateness so the next request runs without asking", arguments: ["endListening", "interrupt", "micFailure"])
    func latenessDoesNotSurviveCancelledListening(how: String) async {
        if how == "micFailure" { await session.voice.setStartListeningError(VersaillesError.providerUnavailable("no mic")) }
        #expect(await session.coordinator.beginListening(cutsARequest: false, isLate: true))
        switch how {
        case "endListening": await session.coordinator.endListening()
        case "interrupt": await session.coordinator.interrupt(source: .ui)
        default: await session.voice.setStartListeningError(nil)
        }
        var heard = LoopTestFixtures.transcript(said)
        heard.origin = .shortcut
        await session.coordinator.handleTranscript(heard)
        #expect(await isAtRest())
        #expect(await session.overlay.confirmationRequests.isEmpty)
        #expect(await routed == [said])
        await session.coordinator.stop()
    }
}
