import Foundation
import Testing
import VersaillesPlatform
@testable import VersaillesCore
@testable import VersaillesRuntime

/// A computer with a page in front, where everything a request does is seen: the sound, the tabs, the page, what plays, what is open.
private final class World: Observer, SoundLevelKeeping, MediaPlaybackProbing, ApplicationController, @unchecked Sendable {
    struct State: Hashable {
        /// In quarters of one per cent: a press of the key is 25 of them, and a number said is exact.
        var volume = 200, isMuted = false, window = 1, tab = 2, y = 1_000.0, isPlaying = true
        var open: Set<String> = ["com.apple.Safari", "com.apple.finder"], front = "com.apple.Safari"
        /// Whatever else was done, as it was asked.
        var other: [String] = []
    }

    /// Only what is not as in the other.
    static func difference(_ one: State, _ other: State) -> String {
        zip(told(one), told(other)).filter { $0 != $1 }.map { "\($0) and not \($1)" }.joined(separator: "; ")
    }

    private static func told(_ state: State) -> [String] {
        ["volume \(state.volume)", "muted \(state.isMuted)", "window \(state.window)", "tab \(state.tab)", "y \(state.y)", "playing \(state.isPlaying)", "open \(state.open.sorted())", "front \(state.front)",
         "other \(state.other)"]
    }

    static let apps = InstalledAppsCatalog(initialApps: [
        ("Ajustes do Sistema", "com.apple.systempreferences", ["System Settings"]), ("Finder", "com.apple.finder", []), ("Safari", "com.apple.Safari", []),
        ("Mail", "com.apple.mail", []), ("Notas", "com.apple.Notes", ["Notes"]), ("Calculadora", "com.apple.calculator", ["Calculator"]),
        ("Calendário", "com.apple.iCal", ["Calendar"]), ("Spotify", "com.spotify.client", []),
    ].map { InstalledApp(displayName: $0.0, bundleID: $0.1, path: "/Applications/\($0.0).app", alternateNames: $0.2) })

    let state: Box<State>
    /// Whether the player has a button on the page. Without it, the key of the keyboard is pressed.
    private let hasPlayer: Bool
    private let generation = Box(0)
    /// Which steps of the way back find nothing to press.
    let isStuck = Box(false)
    /// Whether nothing it is told to open does.
    let opensNothing = Box(false)
    /// The applications the person closed and opened again: another process of the same one.
    let openedAgain = Box<Set<String>>([])
    /// The tabs called the same.
    let twins = Box<Set<Int>>([])
    /// Whether its windows say which one they are, and its tabs are shown.
    let tellsWindows = Box(true), showsTabs = Box(true)
    /// What the volume was at each time a number was asked for.
    let levels = Box<[Int]>([])

    init(_ state: State, hasPlayer: Bool) { (self.state, self.hasPlayer) = (Box(state), hasPlayer) }

    static func ref(_ bundle: String) -> AppRef {
        let known = apps.snapshot().firstIndex { $0.bundleID == bundle }
        return AppRef(bundleID: bundle, name: known.map { apps.snapshot()[$0].displayName } ?? bundle, pid: Int32(100 + (known ?? 99)))
    }

    var fastPath: FastPathEngine {
        var config = FastPathConfig.default
        config.systemFolders = FastPathConfig.macSystemFolders(home: URL(fileURLWithPath: "/Users/ana", isDirectory: true))
        return FastPathEngine(config: config, appResolver: DefaultBrowserApplicationResolver(base: Self.apps, defaultBrowser: { nil }, frontBundleID: { [state] in state.value.front }),
                              system: .mac)
    }

    // MARK: What is done to it

    func run(_ step: ActionStep) -> ActionExecutionResult {
        var result = ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        if case .openURL = step.action, opensNothing.value { return ActionExecutionResult(step: step, outcome: .failed(reason: "nothing opens it"), duration: .zero, effectApplied: false) }
        state.update { state in
            func bring(_ bundle: String) {
                (result.openedApplication, result.openedApplicationWasRunning) = (Self.ref(bundle), state.open.contains(bundle))
                state.open.insert(bundle)
                state.front = bundle
            }
            let isBrowser = state.front == "com.apple.Safari"
            switch step.action {
            case let .press(combo):
                switch combo.key {
                case "volume-up": (state.volume, state.isMuted) = (min(400, state.volume + 25), false)
                case "volume-down": (state.volume, state.isMuted) = (max(0, state.volume - 25), false)
                case "volume-mute": state.isMuted.toggle()
                case "media-play-pause": state.isPlaying.toggle()
                case "tab" where isBrowser: state.tab = (state.tab + (combo.modifiers.contains(.shift) ? 4 : 1)) % 5
                default:
                    // Which folder a window shows is not told: another one is no harm once the person is back where they were.
                    if state.front != "com.apple.finder" { state.other.append((try? step.action.line) ?? "?") }
                }
            case let .scroll(_, _, dy) where isBrowser: state.y = min(3_000, max(0, state.y - dy))
            case let .openApplication(name):
                bring(Self.apps.snapshot().first { $0.bundleID == name || TextNormalizer.normalize($0.displayName) == TextNormalizer.normalize(name) }?.bundleID ?? name)
            case let .openURL(url) where WaysBack.application(of: url) != nil:
                bring(WaysBack.application(of: url) ?? "")
                (result.openedApplication, result.openedApplicationWasRunning) = (nil, nil)
            case .performElementAction(let id, _) where PostScreens.name(id) == "play", .click(.element(let id), _, _) where PostScreens.name(id) == "play":
                state.isPlaying.toggle()
            case .wait: break
            default: state.other.append((try? step.action.line) ?? "?")
            }
        }
        return result
    }

    func level() async -> SoundLevel? {
        isStuck.value ? nil : SoundLevel(output: "speakers", volume: Float(state.value.volume) / 400, isMuted: state.value.isMuted)
    }
    func restore(_ level: SoundLevel, from left: SoundLevel) async -> Bool {
        guard await self.level() == left else { return false }
        state.update { ($0.volume, $0.isMuted) = (Int((level.volume * 400).rounded()), level.isMuted) }
        return true
    }
    /// "Volume em 50": the exact level, as the app sets it.
    var controls: SystemControls {
        SystemControls(setVolume: { [state, levels] percent in
            levels.update { $0.append(state.value.volume) }
            let isSo = state.value.volume == percent * 4 && !(state.value.isMuted && percent > 0)
            state.update { ($0.volume, $0.isMuted) = (percent * 4, percent > 0 ? false : $0.isMuted) }
            return isSo ? .already : .changed
        })
    }
    func isAudioPlaying() async -> Bool? { state.value.isPlaying }
    /// Nothing runs at a pause unless the computer is known to be quiet.
    func isAnySoundPlaying() async -> Bool? { false }

    func open(application: String) async throws -> AppRef { Self.ref(application) }
    func open(url: URL) async throws { state.update { $0.other.append(url.absoluteString) } }
    func activate(_ app: AppRef) async throws { state.update { $0.front = app.bundleID ?? "" } }
    func quit(_ app: AppRef, launchedSince start: Date) async throws {
        guard try await runningApplications().contains(where: { $0.pid == app.pid }) else { throw VersaillesError.invalidInput("not running") }
        state.update { $0.open.remove(app.bundleID ?? "") }
    }
    func runningApplications() async throws -> [AppRef] {
        state.value.open.sorted().map(Self.ref).map { app in
            openedAgain.value.contains(app.bundleID ?? "") ? AppRef(bundleID: app.bundleID, name: app.name, pid: app.pid + 1_000) : app
        }
    }

    // MARK: What is seen of it

    private func screen(whole: Bool) -> ObservationUpdate {
        generation.update { $0 += 1 }
        let state = state.value, app = Self.ref(state.front), number = generation.value
        var nodes: [PostScreens.Node] = [], page = PostScreens.page
        if state.front == "com.apple.Safari" {
            page = Rect(x: 0, y: 80 - state.y, width: 1_440, height: 3_820)
            nodes = (0..<12).map { PostScreens.text("heading.\($0)", "Capítulo \($0) da aba \(state.tab)", at: 100, 200 + Double($0) * 300 - state.y) }
            if hasPlayer { nodes.append(PostScreens.button("play", state.isPlaying ? "Pausar" : "Reproduzir", at: 700, 500)) }
        }
        func title(_ tab: Int) -> String { twins.value.contains(tab) ? "Página igual" : "Página \(tab)" }
        var screen = PostScreens.screen(title(state.tab), nodes, generation: number, page: page)
        if state.front == "com.apple.Safari", showsTabs.value, let window = screen.elements.first {
            let strip = ScreenElement(id: ElementID(rawValue: "\(number)/strip"), role: .other, rawRole: "AXTabGroup", frame: Rect(x: 0, y: 0, width: 1_000, height: 30), parent: window.id,
                                      depth: window.depth + 1)
            screen.elements.insert(contentsOf: [strip] + (0..<5).map { tab in
                ScreenElement(id: ElementID(rawValue: "\(number)/tab.\(tab)"), role: .tab, rawRole: "AXRadioButton", title: title(tab),
                              frame: Rect(x: Double(tab) * 200, y: 0, width: 200, height: 30), isSelected: tab == state.tab, parent: strip.id, depth: strip.depth + 1)
            }, at: 1)
        }
        if tellsWindows.value { screen.windowIdentity = UInt64(state.window) }
        if !whole { screen.elements.removeAll { !["AXWindow", "AXWebArea"].contains($0.rawRole) } }
        screen.app = app
        for index in screen.elements.indices {
            screen.elements[index].app = app
            guard screen.elements[index].rawRole == "AXWebArea" else { continue }
            screen.elements[index].isFocused = true
            screen.focusedElement = screen.elements[index].id
        }
        return ObservationUpdate(snapshot: screen, generation: UInt64(number))
    }

    func currentObservation() async throws -> ObservationUpdate { screen(whole: true) }
    func reobserve(after action: Action) async throws -> ObservationUpdate { screen(whole: true) }
    func readNow() async throws -> ObservationUpdate { screen(whole: true) }
    func glance() async -> ObservationUpdate? { screen(whole: false) }
}

/// The application's router, with a model behind it that only writes down what it was asked, and how the computer was.
private struct Asking: TurnRouter, ScreenlessRouting {
    struct Asked: Hashable { var text: String, goesOn: Bool, state: World.State }
    let engine: TurnRouterEngine, world: World, asked: Box<[Asked]>

    func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed { engine.screenNeed(transcript, context: context) }
    func hasLocalPath(_ transcript: Transcript) -> Bool { engine.hasLocalPath(transcript) }
    func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.needsNoModel(transcript, on: snapshot, context: context)
    }
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        switch try await engine.route(transcript: transcript, snapshot: context.snapshot, context: RouterSessionContext(context)) {
        case .unableToDecide:
            asked.update { $0.append(Asked(text: transcript.text, goesOn: transcript.continuesLastAction, state: world.state.value)) }
            return .local(steps: [], spokenReply: nil)
        case let .steps(steps, _, _): return .local(steps: steps)
        case let .planned(stream, _):
            return .planner(stream: AsyncThrowingStream { continuation in
                let reading = Task { [asked, world] in
                    do {
                        for try await step in stream {
                            // The start of it was done here, and with a model the rest would be asked of it.
                            if case .control(.cannot) = step {
                                asked.update { $0.append(Asked(text: "from its start: " + transcript.text, goesOn: transcript.continuesLastAction, state: world.state.value)) }
                            }
                            continuation.yield(step)
                        }
                        continuation.finish()
                    } catch { continuation.finish(throwing: error) }
                }
                continuation.onTermination = { _ in reading.cancel() }
            })
        case .ignored: return .ignore
        case let .continuous(request, _): return .continuous(request)
        }
    }
    /// The first part was done here, and the model is told so with the whole sentence.
    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        asked.update { $0.append(Asked(text: "after its start: " + transcript.text, goesOn: transcript.continuesLastAction, state: world.state.value)) }
        return makePlannedStream([.control(.cannot("nada"))])
    }
}

/// One person's sentence, whole or cut by a pause, each part in a session of its own, as on the Mac.
private struct Person {
    let world: World, locale: String, asked = Box<[Asking.Asked]>([]), notes = Box<[String]>([])
    private let recent = RecentRequest(), journal = ActionJournal(), waits = PassedWaits()
    /// Asked before each step, and the answer it has. Nil: the real gate, which asks nothing about these.
    var answer: LoopFakeOverlay.ConfirmationBehavior?

    init(_ state: World.State = .init(), hasPlayer: Bool = true, locale: String = "pt-BR") { (world, self.locale) = (World(state, hasPlayer: hasPlayer), locale) }

    var rules: RequestAtAPause { RequestAtAPause(fastPath: world.fastPath, applicationNames: { World.apps.snapshot().map(\.displayName) }, locale: locale) }

    private var gate: any StepGate {
        guard answer != nil else { return SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()) }
        return FakeStepGate { step, _ in
            .confirm(request: ConfirmationRequest(id: UUID(), summary: "Confirma?", risk: .medium, step: step, expiresAt: Date().addingTimeInterval(60)))
        }
    }

    func ask(_ text: String, continues: Bool = false, after last: SessionCoordinator.TurnDone? = nil) async -> SessionCoordinator.TurnDone {
        let fastPath = world.fastPath
        let session = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: Asking(engine: TurnRouterEngine(fastPath: fastPath, settings: [.volume]), world: world, asked: asked), controls: world.controls,
                gate: gate, executor: FakeStepExecutor(customHandler: { [world] in world.run($0) }),
                observer: world, voice: FakeVoiceIO(), overlay: LoopFakeOverlay(confirmationBehavior: answer ?? .approve()), journal: journal, eventBus: EventBus(),
                diagnostics: { [notes] line in notes.update { $0.append(line) } }, mediaPlayback: world, sound: world, recentRequest: recent, applications: world),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            applicationResolver: fastPath.appResolver, system: .mac, timeSource: waits.source)
        if let last { await session.goesOn(with: last) }
        var transcript = LoopTestFixtures.transcript(text)
        (transcript.origin, transcript.locale, transcript.continuesLastAction) = (.wakePhrase, locale, continues)
        await session.runTurn(transcript: transcript)
        let done = await session.lastTurnDid
        await session.stop()
        return done
    }

    func say(_ sentence: String) async { _ = await ask(sentence) }

    /// As `WakeController` does it.
    func say(_ beginning: String, thenAllOf sentence: String) async {
        let done = await ask(beginning)
        if let words = rules.wordsLeft(after: beginning, in: sentence), done.isAnswered(by: words) { return }
        switch rules.rest(of: beginning, in: sentence, opened: done.hasOpened) {
        case .nothing: break
        case let .request(rest, continues): _ = await ask(rest, continues: continues, after: done)
        case let .instead(whole):
            let isBack = await done.takeBack()
            _ = await ask(whole, continues: !isBack, after: isBack ? nil : done)
        }
    }
}

/// People pause inside a sentence. Whatever ran at the pause, all must end as if there had been none.
@Suite("A sentence cut by a pause ends as the same one whole", .timeLimit(.minutes(5)))
struct SentenceInTwoTests {
    /// How a computer may be before the sentence. At the ends, as many steps the other way would not go back to where it was.
    private static let beginnings: [(state: World.State, hasPlayer: Bool)] = [
        (World.State(), true),
        (World.State(volume: 400, isMuted: true, tab: 4, y: 2_900, isPlaying: false, open: ["com.apple.Safari", "com.apple.finder", "com.apple.calculator", "com.apple.systempreferences"]), true),
        (World.State(volume: 0, isMuted: false, tab: 0, y: 100, isPlaying: true, open: ["com.apple.Safari", "com.apple.finder", "com.apple.mail"]), false),
    ]

    private static let anything = [
        "não", "não, cancela", "cancela", "deixa pra lá", "por favor", "agora", "só se já estiver salvo", "quando terminar de baixar", "depois de salvar o formulário",
        "se der", "daqui a dez minutos", "amanhã", "e abre o Mail", "e a outra", "não, abre o Mail", "abre o Mail", "do trabalho", "igual ontem", "que eu te falei",
    ]
    private static func with(_ start: String, _ rests: [String]) -> [String] { ([""] + rests + anything).map { $0.isEmpty ? start : start + " " + $0 } }

    /// The ones that run at the pause, with what they may go on to.
    static let fromThePause = with("aumenta o volume", ["em 5", "em 1", "em 5 por cento", "para 80", "para 80 por cento", "para o máximo", "pra metade", "e deixa em 50", "volume em 50", "da televisão", "do Spotify", "da música", "um pouco", "bastante", "mais", "e pausa o vídeo", "aumenta o volume"])
        + with("abaixa o volume", ["em 2 por cento", "para 20", "pra 0", "da sala", "no máximo", "e muta o som"]) + with("abaixa o som", ["do vídeo", "de fundo"])
        + with("muta o som", ["do Safari", "das notificações", "por dez minutos", "e abaixa o volume"])
        + with("próxima aba", ["próxima aba", "do Gmail", "à direita", "e fecha essa aba", "e rola pra baixo", "de vendas todo dezembro"])
        + with("aba anterior", ["aba anterior", "a essa", "e volta a página"])
        + with("abre a pasta downloads", ["antigos", "do servidor", "e apaga tudo", "e abre a pasta documentos", "na direita"])
        + with("abre os ajustes de som", ["do Spotify", "e áudio", "do Safari", "e aumenta o volume"]) + with("abre os ajustes de bluetooth", ["do carro"])
        + with("abre os ajustes do sistema", ["de som", "do trabalho", "operacional", "e fecha o Mail"])

    /// The ones that wait for the silence: nothing of them may run.
    static let fromTheSilence = with("fecha essa aba", ["do YouTube", "e abre o Mail", "e a outra"]) + with("volta a página", ["12 do PDF", "e rola pra baixo"])
        + with("avança uma página", ["do livro"]) + with("próxima música", ["do álbum", "que ele lançar eu compro"]) + with("música anterior", ["a essa"])
        + with("abre os ajustes", ["do Spotify", "do Safari", "do navegador", "da conta do Google", "de som", "do sistema"])
        + with("abre as configurações", ["do Safari", "de vídeo"]) + with("fecha a janela", ["do Safari"]) + with("fecha o Mail", []) + with("nova aba", ["anônima"])
        + with("volume em 50", ["da televisão"]) + with("volume para 80", []) + with("coloca o volume em 30", ["por cento"]) + with("vai pra aba 4", ["do outro monitor"]) + with("vai pra última aba", ["que eu abri"]) + with("continua o vídeo", ["de ontem"])

    static let inEnglishToo = ["never mind", "no", "cancel", "please", "by 5 percent", "to 80", "on the TV", "in ten minutes", "only if it is saved", "after it finishes", "and open Mail", "and the other one", "of the week"]
        .flatMap { rest in ["turn the volume up", "turn the volume down", "next tab", "previous tab", "open the Downloads folder",
                            "open Sound settings", "open System Settings", "close this tab", "go back a page", "next song", "open the settings"].map { $0 + " " + rest } }

    /// Every place where the sentence may be cut and its beginning would run.
    private func cuts(_ sentence: String, _ rules: RequestAtAPause) -> [String] {
        let words = sentence.split(separator: " ")
        return (1..<max(2, words.count)).map { words[..<$0].joined(separator: " ") }.filter { rules.mayRun($0, isCalled: true) }
    }

    /// What is another request after any of the beginnings: the first one stays, and this is asked by itself.
    private static let requests: Set<String> = [
        "e abre o Mail", "abre o Mail", "e pausa o vídeo", "aumenta o volume", "e muta o som", "e abaixa o volume", "próxima aba", "e fecha essa aba", "e rola pra baixo", "aba anterior",
        "e volta a página", "e abre o Spotify", "e aumenta o volume", "rola pra baixo", "e apaga tudo", "e abre a pasta documentos", "e fecha o Mail",
        "em tela cheia", "and open Mail",
    ]
    /// The person gave it up. After an application, nobody needs to be asked what that means.
    private static let givingUp: Set<String> = ["não", "não, cancela", "cancela", "deixa pra lá", "no", "never mind", "cancel"]

    /// Whole, the grammar only scrolls. Said in two, both are done.
    private static let losesItsStart = "próxima aba e rola pra baixo"

    private func check(_ sentence: String, locale: String) async {
        // The words are what changes from one language to the other, and not how the computer was.
        for (state, hasPlayer) in locale == "en-US" ? [Self.beginnings[sentence.count % 3]] : Self.beginnings {
            let whole = Person(state, hasPlayer: hasPlayer, locale: locale), cuts = cuts(sentence, whole.rules).filter { $0 != sentence }
            if cuts.isEmpty { continue }
            await whole.say(sentence)
            for beginning in cuts {
                let cut = Person(state, hasPlayer: hasPlayer, locale: locale), what = "\(beginning) | \(sentence)"
                await cut.say(beginning, thenAllOf: sentence)
                let rest = sentence.dropFirst(beginning.count).trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
                if Self.givingUp.contains(rest.lowercased()), cut.asked.value.isEmpty, cut.world.state.value == state { continue }
                if rest == "agora" || Self.requests.contains(rest) {
                    let apart = Person(state, hasPlayer: hasPlayer, locale: locale)
                    await apart.say(beginning)
                    if rest != "agora" { await apart.say(rest) }
                    expectTheSame(cut, apart, what + " (apart)")
                    // Whole, the grammar does the same, or it is for the model to read.
                    if whole.asked.value.isEmpty, sentence != Self.losesItsStart { expectTheSame(cut, whole, what) }
                } else {
                    expectTheSame(cut, whole, what)
                }
            }
        }
    }

    private func expectTheSame(_ cut: Person, _ other: Person, _ what: String) {
        let difference = World.difference(cut.world.state.value, other.world.state.value)
        if !difference.isEmpty { Issue.record("\(what): \(difference); \(cut.notes.value.filter { $0.contains("taken back") })") }
        guard cut.asked.value != other.asked.value else { return }
        let changes = zip(cut.asked.value, other.asked.value).map { World.difference($0.state, $1.state) }
        Issue.record("\(what): asked \(cut.asked.value.map(\.text)) and not \(other.asked.value.map(\.text)), \(cut.asked.value.map(\.goesOn)), \(changes)")
    }

    @Test("what runs at the pause", arguments: fromThePause) func early(sentence: String) async { await check(sentence, locale: "pt-BR") }
    @Test("in English", arguments: inEnglishToo) func inEnglish(sentence: String) async { await check(sentence, locale: "en-US") }

    @Test("what has no sure way back waits for the silence", arguments: fromTheSilence)
    func late(sentence: String) async {
        #expect(cuts(sentence, Person().rules).allSatisfy { !["fecha", "volta", "avança", "próxima", "música", "nova", "vai", "continua", "volume", "coloca"].contains($0.split(separator: " ")[0]) && $0 != "abre os ajustes" },
                "\(cuts(sentence, Person().rules))")
        await check(sentence, locale: "pt-BR")
    }

    /// The table would say nothing if none of its sentences ran early.
    @Test func theTableIsNotEmpty() {
        let rules = Person().rules
        for start in ["aumenta o volume", "abaixa o volume", "abaixa o som", "muta o som", "próxima aba", "aba anterior",
                      "abre a pasta downloads", "abre os ajustes de som", "abre os ajustes de bluetooth", "abre os ajustes do sistema"] { #expect(rules.mayRun(start, isCalled: true), "\(start)") }
        #expect(Self.fromThePause.count + Self.fromTheSilence.count + Self.inEnglishToo.count > 123)
    }

    /// The recognizer writes a comma, or a full stop, where the person paused.
    @Test("a comma tells nothing", arguments: ["aumenta o volume, para 80", "aumenta o volume, em 5", "próxima aba, de vendas todo dezembro", "abre os ajustes de som, do Spotify", "abre a pasta downloads, antigos",
                                               "abre a pasta downloads, de trabalho", "muta o som, de notas", "aumenta o volume. Não.", "abre os ajustes do sistema, cancela"])
    func comma(sentence: String) async { await check(sentence, locale: "pt-BR") }

    /// Said in the open window, with no name: a talk that begins as a request does.
    static let talks = [
        "próxima música que ele lançar eu compro", "fecha essa aba foi o que ela falou", "aumenta o volume que eu gosto dessa parte ela disse", "próxima aba da vida dele é casar", "volta a página que ele rasgou",
        "aba anterior era melhor né", "muta o som foi o que eu pedi pra ele", "abre a pasta downloads ela me falou ontem", "abre os ajustes de som era o que ele dizia", "pausa o vídeo que o bebê acordou",
        "rola pra baixo a bola e corre", "abre a calculadora do seu pai ele deixou", "abaixa o som que a vovó dormiu", "abre o Mail foi o que o chefe mandou", "tira o som dessa televisão menino",
        "música anterior era do Caetano", "abre os ajustes do sistema foi o que o técnico disse", "rola pra cima dele e ganha a luta", "avança uma página do livro e lê pra mim", "abaixa o volume que ela está falando",
        "próximo vídeo do canal sai amanhã", "fecha esta aba era a senha do cofre", "abre o Finder ela falou mas eu não achei", "vai pra aba 4 ele disse", "despausa a vida e vem", "volta para a página anterior da nossa história",
    ]

    @Test("a talk in the open window begins nothing that this adds", arguments: talks)
    func talk(sentence: String) {
        let rules = Person().rules, words = sentence.split(separator: " ")
        for beginning in (1..<words.count).map({ words[..<$0].joined(separator: " ") }) where rules.mayRun(beginning, isCalled: false) {
            #expect(rules.mayRun(beginning) && ["pausa", "rola", "abre"].contains(words[0]) && !beginning.contains("pasta") && !beginning.contains("ajustes"), "\(beginning)")
        }
    }

    /// The key moved it one step, and the number is set from where it was.
    @Test("a number said after the pause is the level it ends at", arguments: [("aumenta o volume", "para 80", 320), ("aumenta o volume.", "para 80 por cento", 320),
                                                                              ("abaixa o volume", "para 20", 80), ("aumenta o som", "pra metade", 200)], [200, 400, 0])
    func toANumber(said: (beginning: String, rest: String, level: Int), before: Int) async {
        let person = Person(.init(volume: before))
        let beginning = said.beginning.replacing(".", with: "")
        #expect(person.rules.mayRun(said.beginning, isCalled: true))
        await person.say(said.beginning, thenAllOf: beginning + " " + said.rest)
        #expect(person.world.levels.value == [before] && person.world.state.value.volume == said.level)
        #expect(person.asked.value.isEmpty && person.notes.value.contains("taken back at a pause=true"))
    }

    @Test("a number, whole or half said, waits for the silence", arguments: ["volume em", "volume para", "volume em 5", "volume em 50", "volume para 80", "volume 50", "aumenta o volume para", "aumenta o volume para 8",
                                                                              "aumenta o volume para 80", "coloca o volume em", "coloca o volume em 30", "volume no máximo"])
    func numbersWait(request: String) { #expect(!Person().rules.mayRun(request, isCalled: true)) }

    /// What ran at the pause asked something: a "sim" or a "não" right after is for the question, and not half of the sentence.
    @Test("an answer is not the rest of the sentence", arguments: ["aumenta o volume", "próxima aba", "abre a pasta downloads", "abre a calculadora"], ["sim", "não", "pode", "Sim."])
    func anAnswer(beginning: String, words: String) async {
        let isYes = words != "não"
        var cut = Person(), alone = Person()
        (cut.answer, alone.answer) = (isYes ? .approve() : .deny(), isYes ? .approve() : .deny())
        await cut.say(beginning, thenAllOf: beginning + " " + words)
        await alone.say(beginning)
        #expect(World.difference(cut.world.state.value, alone.world.state.value) == "" && (cut.world.state.value == World.State()) == !isYes)
        #expect(cut.asked.value.isEmpty && !cut.notes.value.contains { $0.contains("taken back") })
    }

    /// The same words with nothing asked, and other words after a question, are still of the sentence.
    @Test func onlyAnAnswerIsLeftOut() async {
        let unasked = Person()
        await unasked.say("aumenta o volume", thenAllOf: "aumenta o volume não")
        #expect(unasked.notes.value.contains("taken back at a pause=true") && unasked.world.state.value == World.State())
        var asked = Person()
        asked.answer = .approve()
        await asked.say("aumenta o volume", thenAllOf: "aumenta o volume da televisão")
        #expect(asked.asked.value.map(\.text) == ["aumenta o volume da televisão"] && asked.world.state.value == World.State())
    }

    /// A question that comes while the person may still be speaking would hear the rest of the sentence as its answer.
    @Test("what runs at the pause asks nothing", arguments: [
        "aumenta o volume", "abaixa o som", "muta o som", "próxima aba", "aba anterior", "abre a pasta downloads", "abre a pasta documentos", "abre a pasta aplicativos", "abre a pasta mesa",
        "abre a pasta imagens", "abre a pasta músicas", "abre a pasta filmes", "abre os ajustes do sistema", "abre os ajustes de som", "abre os ajustes de bluetooth", "abre os ajustes do teclado",
        "abre as configurações de data e hora", "abre as configurações de privacidade e segurança",
    ])
    func asksNothing(request: String) async {
        let person = Person(), done = await person.ask(request)
        #expect(person.rules.mayRun(request, isCalled: true) && !done.isAnswered(by: "sim"))
    }

    @Test func whatCouldNotBeTakenBackIsTold() async {
        let person = Person()
        person.world.isStuck.value = true
        await person.say("aumenta o volume", thenAllOf: "aumenta o volume da televisão")
        #expect(person.asked.value.map(\.text) == ["aumenta o volume da televisão"] && person.asked.value.allSatisfy(\.goesOn))
        #expect(person.notes.value.contains("taken back at a pause=false"))
    }

    // MARK: What is the person's by then

    /// Everything stays as they left it, and whoever reads the whole sentence is told that its start was done.
    private func expectNothingIsUndone(_ beginning: String, _ rest: String, prepare: (World) -> Void = { _ in }, meanwhile: (World) -> Void) async {
        let person = Person()
        prepare(person.world)
        let done = await person.ask(beginning)
        // Until it is seen how the request left things, whatever is there would be taken for its doing.
        await done.settled()
        meanwhile(person.world)
        let before = person.world.state.value
        #expect(!(await done.takeBack()), "\(beginning) | \(rest)")
        #expect(World.difference(person.world.state.value, before) == "", "\(beginning) | \(rest)")
    }

    @Test("a volume or a mute the person changed since stays", arguments: [
        ("aumenta o volume", 310, false), ("aumenta o volume", 225, true), ("aumenta o volume", 200, false), ("abaixa o som", 40, false), ("muta o som", 200, false), ("muta o som", 100, true),
    ]) func theirSound(request: String, volume: Int, isMuted: Bool) async {
        await expectNothingIsUndone(request, "") { $0.state.update { ($0.volume, $0.isMuted) = (volume, isMuted) } }
    }

    @Test("another tab, or another window of the same application", arguments: ["próxima aba", "aba anterior"]) func theirTab(request: String) async {
        await expectNothingIsUndone(request, "another tab") { $0.state.update { $0.tab = 4 } }
        await expectNothingIsUndone(request, "the one it was in") { $0.state.update { $0.tab = 2 } }
        await expectNothingIsUndone(request, "another window") { $0.state.update { $0.window = 2 } }
        // One of the two with that name, and nothing tells which.
        await expectNothingIsUndone(request, "a twin", prepare: { $0.twins.update { $0 = [1, 3, 4] } }) { $0.state.update { $0.tab = 4 } }
        await expectNothingIsUndone(request, "windows that do not tell", prepare: { $0.tellsWindows.value = false }) { _ in }
        await expectNothingIsUndone(request, "tabs not shown", prepare: { $0.showsTabs.value = false }) { _ in }
    }

    /// It did not open here: the one that is there was opened by the person.
    @Test func whatDidNotOpenIsNotClosed() async {
        let person = Person()
        person.world.opensNothing.value = true
        let done = await person.ask("abre os ajustes de som")
        person.world.state.update { ($0.front, _) = ("com.apple.systempreferences", $0.open.insert("com.apple.systempreferences")) }
        let before = person.world.state.value
        _ = await done.takeBack()
        #expect(World.difference(person.world.state.value, before) == "")
    }

    /// They closed what this opened, and opened it themselves.
    @Test("one opened again by the person stays", arguments: ["abre os ajustes de som", "abre os ajustes do sistema"]) func openedAgain(request: String) async {
        await expectNothingIsUndone(request, "") { $0.openedAgain.update { $0 = ["com.apple.systempreferences"] } }
    }

    /// They went to another application meanwhile, where the same keys would do something else.
    @Test func nothingIsPressedSomewhereElse() async {
        let person = Person()
        let done = await person.ask("próxima aba")
        person.world.state.update { $0.front = "com.apple.mail" }
        let before = person.world.state.value
        #expect(before.tab == 3)
        #expect(!(await done.takeBack()))
        #expect(person.world.state.value == before)
    }
}
