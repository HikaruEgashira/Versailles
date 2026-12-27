import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private struct Installed: FastPathApplicationResolving {
    func knownSite(named name: String) -> URL? {
        TextNormalizer.normalize(name) == "contas" ? URL(string: "https://contas.example.org") : nil
    }

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        ["Contas", "Mapas"].first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
    }
}

private actor Asked {
    private(set) var texts: [String] = []
    func add(_ text: String) { texts.append(text) }
}

/// "Abre o Contas…" ran while the person still spoke, and they changed their mind.
@Suite("The app opened too soon goes again", .timeLimit(.minutes(5)))
struct OpeningTakenBackLoopTests {
    private static let opened = AppRef(bundleID: "com.example.Contas", name: "Contas", pid: 7)

    private struct Outcome {
        var asked: [String], quit: [AppRef], activated: [AppRef], shown: [String], isIdle: Bool
    }

    /// `placing`: what ran between the two. `rest`: what follows. `inPieces`: said with the shortcut held, in one session; else each part comes from a call, with its own.
    private func said(_ rest: String, after placing: String? = nil, then later: String? = nil, wasRunning: Bool?, inPieces: Bool, isTold: Bool = true, staysOpen: Bool = false) async -> Outcome {
        let applications = FakeApplicationController(runningApplications: [LoopTestFixtures.sampleApp, Self.opened]), asked = Asked(), overlay = LoopFakeOverlay()
        if staysOpen { applications.refuseCommands() }
        func session() -> SessionCoordinator {
            SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
                router: FakeTurnRouter { transcript, _ in
                    await asked.add(transcript.text)
                    let steps = transcript.text == "abre o Contas" ? [LoopTestFixtures.step(.openApplication(name: "Contas"), origin: .fastPath)] : []
                    return .local(steps: steps, spokenReply: nil)
                },
                gate: FakeStepGate { _, _ in .allow },
                executor: FakeStepExecutor { step in
                    var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                    (result.openedApplication, result.openedApplicationWasRunning) = (Self.opened, wasRunning)
                    return result
                },
                observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                applications: applications), applicationResolver: Installed())
        }
        let first = session(), second = inPieces ? first : session()
        var beginning = LoopTestFixtures.transcript("abre o Contas")
        if inPieces { beginning.providerID = LiveSpeechCoordinator.clauseProviderID } else { beginning.providerID = "first-call" }
        await first.runTurn(transcript: beginning)
        var last = first
        if let placing {
            var between = LoopTestFixtures.transcript(placing)
            between.providerID = beginning.providerID
            // Said a second after it, whatever this machine took to do it: a long silence would make it another sentence.
            between.startedAt = beginning.updatedAt.addingTimeInterval(1)
            between.updatedAt = between.startedAt
            if !inPieces { last = session() }
            if !inPieces { await last.goesOn(with: first.lastTurnDid) }
            await last.runTurn(transcript: between)
        }
        if !inPieces, isTold { await second.goesOn(with: last.lastTurnDid) }
        var end = LoopTestFixtures.transcript(rest)
        end.providerID = "final-call"
        // It began to be said with the first words.
        end.startedAt = beginning.startedAt.addingTimeInterval(-1)
        await second.runTurn(transcript: end)
        if let later { await second.runTurn(transcript: LoopTestFixtures.transcript(later)) }
        let isIdle = await second.state == .idle
        for session in [first, last, second] { await session.stop() }
        return Outcome(asked: await asked.texts, quit: applications.recordedQuitApplications(),
                       activated: applications.recordedActivatedApplications(),
                       shown: await overlay.states.compactMap(\.1), isIdle: isIdle)
    }

    @Test("another app takes its place, and only an app this request launched is closed",
          arguments: [false, true, nil] as [Bool?], [true, false])
    func replaced(wasRunning: Bool?, inPieces: Bool) async {
        let outcome = await said("não, o Mapas", wasRunning: wasRunning, inPieces: inPieces)
        #expect(outcome.asked == ["abre o Contas", "abre o Mapas"])
        #expect(outcome.quit == (wasRunning == false ? [Self.opened] : []))
        #expect(outcome.activated.isEmpty)
    }

    @Test("only the app launched by this request goes when the same name means the website",
          arguments: [false, true, nil] as [Bool?], [true, false])
    func website(wasRunning: Bool?, inPieces: Bool) async {
        let outcome = await said("não o app, o site", wasRunning: wasRunning, inPieces: inPieces)
        #expect(outcome.asked == ["abre o Contas", "abre o site do Contas"])
        #expect(outcome.quit == (wasRunning == false ? [Self.opened] : []))
        #expect(outcome.activated.isEmpty)
    }

    @Test("an app opened before its side was said is still the one that goes",
          arguments: [false, true, nil] as [Bool?], [true, false])
    func placedMeanwhile(wasRunning: Bool?, inPieces: Bool) async {
        for (rest, next) in [("não, o Mapas", ["abre o Mapas"]), ("não, deixa pra lá", [])] {
            for placing in ["põe Contas na direita", "put Contas on the left"] {
                let outcome = await said(rest, after: placing, wasRunning: wasRunning, inPieces: inPieces)
                #expect(outcome.asked == ["abre o Contas", placing] + next)
                #expect(outcome.quit == (wasRunning == false ? [Self.opened] : []))
                #expect(outcome.activated == (next.isEmpty ? [LoopTestFixtures.sampleApp] : []))
            }
        }
    }

    @Test("anything else done after it leaves it there", arguments: ["rola pra baixo", "põe o texto na direita", "põe Contas na direita e o Mapas na esquerda"])
    func somethingElseMeanwhile(between: String) async {
        let outcome = await said("não, deixa pra lá", after: between, wasRunning: false, inPieces: true)
        #expect(outcome.quit.isEmpty && outcome.activated.isEmpty)
    }

    @Test("with nothing in its place the person is back where they were",
          arguments: [false, true], [("não, deixa pra lá", true), ("não, deixa pra lá", false), ("deixa pra lá", true), ("cancela", true), ("cancela", false)])
    func dropped(wasRunning: Bool, rest: (words: String, inPieces: Bool)) async {
        let inPieces = rest.inPieces, outcome = await said(rest.words, wasRunning: wasRunning, inPieces: inPieces)
        #expect(outcome.asked == ["abre o Contas"] && outcome.isIdle)
        #expect(outcome.quit == (wasRunning ? [] : [Self.opened]))
        #expect(outcome.activated == [LoopTestFixtures.sampleApp])
    }

    /// As a call by name tells it: from the opening on.
    @Test("told from the opening on, the app is not opened again")
    func toldWhole() async {
        let other = await said("abre o Contas, não, o Mapas", wasRunning: false, inPieces: false)
        #expect(other.asked == ["abre o Contas", "abre o Mapas"] && other.quit == [Self.opened])
        let nothing = await said("abre o Contas e deixa pra lá", wasRunning: false, inPieces: false)
        #expect(nothing.asked == ["abre o Contas"] && nothing.quit == [Self.opened] && nothing.activated == [LoopTestFixtures.sampleApp])
        // Alone, "pode parar" stops what runs. Here nothing does.
        let stopped = await said("abre o Contas, não, pode parar", wasRunning: false, inPieces: false)
        #expect(stopped.asked == ["abre o Contas"] && stopped.quit == [Self.opened])
    }

    @Test("what is asked later takes nothing back, even when the rest of the sentence was no request", arguments: ["para", "para de falar"])
    func later(rest: String) async {
        let outcome = await said(rest, then: "deixa pra lá", wasRunning: false, inPieces: false)
        #expect(outcome.quit.isEmpty && outcome.activated.isEmpty)
    }

    @Test("an app that could not be closed is told")
    func couldNotClose() async {
        let outcome = await said("não, deixa pra lá", wasRunning: false, inPieces: false, staysOpen: true)
        #expect(outcome.quit.isEmpty && outcome.activated == [LoopTestFixtures.sampleApp])
        #expect(outcome.shown.contains(appText("Voltei atrás, mas o app Contas continua aberto.", "I went back, but Contas is still open.")))
    }

    @Test("an app that could not be closed is told also when another one opens")
    func couldNotCloseButGoesOn() async {
        let outcome = await said("não, o Mapas", wasRunning: false, inPieces: false, staysOpen: true)
        #expect(outcome.asked == ["abre o Contas", "abre o Mapas"] && outcome.quit.isEmpty)
        #expect(outcome.shown.contains(appText("O app Contas continua aberto.", "Contas is still open.")))
    }

    /// The other order waited for the end of the sentence with the "não".
    @Test("what was asked after it was left is done where the person was", arguments: [true, false])
    func goesOn(inPieces: Bool) async {
        let outcome = await said("não, deixa pra lá e escreve bom dia", wasRunning: true, inPieces: inPieces)
        #expect(outcome.asked == ["abre o Contas", "escreve bom dia"])
        #expect(outcome.activated == [LoopTestFixtures.sampleApp])
    }

    @Test("what goes on with it, or is another request, takes nothing back", arguments: [true, false])
    func stays(inPieces: Bool) async {
        let more = await said("e escreve bom dia", wasRunning: false, inPieces: inPieces)
        #expect(more.asked == ["abre o Contas", "e escreve bom dia"] && more.quit.isEmpty && more.activated.isEmpty)
        // Not told that it is the same sentence.
        let another = await said("não, o Mapas", wasRunning: false, inPieces: false, isTold: false)
        #expect(another.asked == ["abre o Contas", "não, o Mapas"] && another.quit.isEmpty)
    }
}
