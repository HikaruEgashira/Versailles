import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport

private let catalog = InstalledAppsCatalog(initialApps: [
    InstalledApp(displayName: "Bloco Azul (Nightly)", bundleID: "dev.test.blocoazul", path: "/Applications/Bloco Azul (Nightly).app"),
    InstalledApp(displayName: "Pomar Verde", bundleID: "dev.test.pomarverde", path: "/Applications/Pomar Verde.app"),
    InstalledApp(displayName: "Pomar Roxo", bundleID: "dev.test.pomarroxo", path: "/Applications/Pomar Roxo.app"),
    InstalledApp(displayName: "Lousa", bundleID: "dev.test.lousa", path: "/Applications/Lousa.app"),
    InstalledApp(displayName: "Terminal", bundleID: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app"),
])

private func open(_ name: String) -> PlannedStep {
    .action(ActionStep(id: UUID(), action: .openApplication(name: name), origin: .planner))
}

/// The name a model sends to be opened is for the installed app that "abre X" would open, settled before the question.
@Suite("OpenedByName")
struct OpenedByNameLoopTests {
    /// Plans `name`, and plans it again after a failure, as the model did.
    private struct Turn {
        let applications = FakeApplicationController()
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve(delay: .zero))
        let journal = ActionJournal()
        let router: FakeTurnRouter
        let coordinator: SessionCoordinator

        init(_ name: String) {
            router = FakeTurnRouter(
                routeHandler: { _, _ in .planner(stream: makePlannedStream([open(name), .control(.done)])) },
                continueHandler: { _, _ in makePlannedStream([open(name), .control(.done)]) })
            let executor = ActionExecutor(
                input: FakeInputDriver(), applications: applications, accessibility: FakeAccessibilityReader(),
                applicationResolver: catalog, clock: RecordingClock())
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: executor, observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay,
                    journal: journal, eventBus: EventBus()),
                applicationResolver: catalog, system: .mac, timeSource: ManualTimeSource().source)
        }

        func run(_ request: String = "abre aquele programa de notas") async {
            await coordinator.runTurn(transcript: LoopTestFixtures.transcript(request))
        }

        var asked: [String] { get async { await overlay.confirmationRequests.map(\.summary) } }
        var said: [String] { get async { await overlay.states.compactMap(\.1) } }
        var opened: [String] { applications.recordedOpenedApplications() }
    }

    @Test func aNameTheRequestDoesNotSayIsAskedAboutByTheWholeNameAndThatAppOpens() async {
        let turn = Turn("Bloco Azul")
        await turn.run()
        let asked = await turn.asked
        #expect(asked.count == 1, "\(asked)")
        #expect(asked.first?.contains("Bloco Azul (Nightly)") == true, "\(asked)")
        #expect(turn.opened == ["dev.test.blocoazul"])
        #expect(await turn.journal.entries().first?.redactedLine?.contains("Bloco Azul (Nightly)") == true)
    }

    @Test func aNameTheRequestSaysOpensByTheWholeNameWithNoQuestion() async {
        let turn = Turn("Bloco Azul")
        await turn.run("abre o Bloco Azul e cria uma nota")
        #expect(await turn.asked.isEmpty)
        #expect(turn.opened.first == "dev.test.blocoazul")
        #expect(await turn.journal.entries().first?.redactedLine?.contains("Bloco Azul (Nightly)") == true)
    }

    @Test func theWordThatSaysItIsAnAppIsNoPartOfTheName() async {
        let turn = Turn("aplicativo Bloco Azul")
        await turn.run()
        #expect(turn.opened == ["dev.test.blocoazul"])
    }

    @Test func theExactNameOfAnOrdinaryAppOpensWithNoQuestionAsBefore() async {
        let turn = Turn("Lousa")
        await turn.run()
        #expect(await turn.asked.isEmpty)
        #expect(turn.opened == ["dev.test.lousa"])
    }

    @Test(arguments: ["abre aquele programa de comandos", "abre o Term e roda um comando"])
    func aTerminalNamedInPartIsStillAskedAbout(_ request: String) async {
        let turn = Turn("Term")
        await turn.run(request)
        let asked = await turn.asked
        #expect(asked.first?.contains("Terminal") == true, "\(asked)")
        #expect(turn.opened.first == "com.apple.Terminal")
    }

    @Test func severalAppsAreAskedForByNameAndNothingOpens() async {
        let turn = Turn("Pomar")
        await turn.run()
        #expect(await turn.asked.isEmpty)
        #expect(turn.opened.isEmpty)
        let said = await turn.said
        #expect(said.contains { $0.contains("Pomar Roxo") && $0.contains("Pomar Verde") }, "\(said)")
        #expect(await turn.router.continuationContexts.isEmpty)
    }

    @Test func aNameNoAppAnswersToAsksNothingAndTellsTheModelTheOnesThatSoundLikeIt() async {
        let turn = Turn("Lousinha")
        await turn.run()
        #expect(await turn.asked.isEmpty)
        #expect(turn.opened.isEmpty)
        let contexts = await turn.router.continuationContexts
        #expect(contexts.count == 1)
        #expect(contexts.first?.plannerNote?.contains("Lousinha") == true, "\(contexts.first?.plannerNote ?? "-")")
        #expect(contexts.first?.replanReason == ApplicationOpenFailure.notFoundReason("Lousinha"))
        let said = await turn.said
        #expect(said.contains { $0.contains("Lousinha") }, "\(said)")
    }

    @Test func theNamesThatSoundLikeAnUnknownOneGoToTheModel() async {
        let turn = Turn("Lowza")
        await turn.run()
        #expect(await turn.asked.isEmpty)
        let context = await turn.router.continuationContexts.first
        #expect(context?.plannerNote?.contains("Lousa") == true, "\(context?.plannerNote ?? "-")")
        // The reason is written to the log, which takes no name of an installed application.
        #expect(context?.replanReason == ApplicationOpenFailure.notFoundReason("Lowza"))
    }

    @Test func theNameAfterAppOfIsTheOneThatOpens() async {
        let turn = Turn("app da Lousa")
        await turn.run("abre o app da Lousa e cria uma nota")
        #expect(await turn.asked.isEmpty)
        #expect(turn.opened.first == "dev.test.lousa")
    }

    @Test func anUnknownAppOfIsSaidByItsNameAlone() async {
        let turn = Turn("aplicativo do Itaú")
        await turn.run()
        #expect(await turn.asked.isEmpty)
        #expect(await turn.router.continuationContexts.first?.replanReason == ApplicationOpenFailure.notFoundReason("Itaú"))
        let said = await turn.said
        #expect(said.contains { $0.contains("“Itaú”") }, "\(said)")
    }

    /// What the executor opens with no installed application of that name stays as the model wrote it.
    @Test(arguments: ["shell:Downloads", "configurações do wi-fi", "com.example.helper"])
    func whatTheExecutorOpensByItselfIsNotRenamed(_ name: String) {
        guard case .asWritten = NameToOpen(name, in: catalog, system: .windows) else {
            Issue.record("\(name)")
            return
        }
    }

    @Test func aBundleIdentifierNotInTheCatalogIsAskedAboutAsBefore() async {
        let turn = Turn("com.example.helper")
        await turn.run()
        #expect(await turn.asked.count >= 1)
    }
}
