import Foundation
import Testing
@testable import VersaillesRuntime
@testable import VersaillesCore

private func installed(_ names: [String]) -> InstalledAppsCatalog {
    InstalledAppsCatalog(initialApps: names.map {
        InstalledApp(displayName: $0, bundleID: "dev.test." + $0.replacingOccurrences(of: " ", with: ""), path: "/Applications/\($0).app")
    })
}

/// "Abre o meu…" with a pause opened Mail: a short, ordinary word is no name of an application that only resembles it.
@Suite("ShortWordsOpenNothing")
struct ShortWordsOpenNothingTests {
    private let shipped = installed([
        "Mail", "Terminal", "Safari", "Finder", "Casa", "Calculadora", "Calendário", "Contatos", "Senhas", "Tempo", "Lupa",
        "Notas", "Notas Adesivas", "Mapas", "Fotos", "Jogos", "Buscar", "Photo Booth", "Mensagens", "Microsoft Store",
    ])

    private func decide(
        _ text: String, origin: RequestOrigin = .shortcut, system: HostSystem = .mac, with apps: InstalledAppsCatalog? = nil
    ) -> FastPathDecision {
        let now = Date()
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: text.hasPrefix("open") ? "en-US" : "pt-BR",
                                    startedAt: now, updatedAt: now, providerID: "apple-speech", origin: origin)
        return FastPathEngine(appResolver: apps ?? shipped, system: system)
            .evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private static let owners = [
        "abre o meu", "Abre o meu.", "abre os meus", "abre a minha", "abre as minhas", "abre o seu", "abre o teu",
        "abre o meu app", "abre o meu aplicativo", "abre o app do meu", "open my", "open your", "open my app",
    ]

    @Test(arguments: owners)
    func whoseItIsWaitsForWhatItIs(_ text: String) {
        for system in [HostSystem.mac, .windows] {
            for origin in [RequestOrigin.shortcut, .openMicrophone] {
                let decision = decide(text, origin: origin, system: system)
                #expect(decision.actions.isEmpty && decision.clarification == nil, "\(text) \(system) \(origin): \(decision)")
                #expect(decision.reason == .incompleteUtterance, "\(text) \(system) \(origin): \(decision)")
            }
        }
    }

    @Test func anAppCalledSoInWholeOpens() {
        #expect(decide("abre o meu", with: installed(["Meu", "Mail"])).actions == [.openApplication(name: "Meu")])
        // A part of a name is not the name.
        #expect(decide("abre o meu", with: installed(["Meu Bloco", "Mail"])).actions.isEmpty)
    }

    /// Held, with a pause after each word: what is on the way is waited for.
    @Test func nothingOpensBeforeWhatItIsIsSaid() {
        let apps = shipped
        let pause = RequestAtAPause(
            fastPath: FastPathEngine(appResolver: apps, system: .mac), applicationNames: { apps.snapshot().map(\.displayName) },
            locale: "pt-BR")
        for sentence in ["Abre o meu", "abre os meus", "abre o meu app"] {
            var live = LiveSpeechCoordinator(
                fastPath: FastPathEngine(appResolver: apps, system: .mac), applicationNames: { apps.snapshot().map(\.displayName) })
            let words = sentence.split(separator: " ")
            for count in 1...words.count {
                let said = words.prefix(count).joined(separator: " "), now = Date()
                let transcript = Transcript(id: UUID(), text: said, isFinal: false, locale: "pt-BR", startedAt: now,
                                            updatedAt: now, providerID: "parakeet-local")
                #expect(live.atThePause(transcript).compactMap(\.application).isEmpty, "\(said)")
                #expect(!pause.mayRun(said), "\(said)")
            }
        }
    }

    @Test(arguments: [
        "abre o se", "abre o ter", "abre o tem", "abre o dia", "abre o mas", "abre o sem", "abre o no", "abre o me",
        "abre o te", "abre a conta", "abre o hoje", "abre o nome", "abre o caso", "abre o dentro",
        "open all", "open if", "open in", "open we", "open but", "open some", "open case", "open there", "open make",
        "open sorry", "open story", "abre o mil",
    ])
    func anOrdinaryWordOpensNothing(_ text: String) {
        let decision = decide(text)
        #expect(!decision.actions.contains { if case .openApplication = $0 { true } else { false } }, "\(text): \(decision.actions)")
        if case .chooseApplication = decision.clarification { Issue.record("\(text): \(decision)") }
    }

    /// The same by the rules alone, with words and applications that are on no list.
    @Test func aShortWordIsAWholeWordOfANameOrNothing() {
        let apps = installed(["Zimbro", "Lume", "T3 Code (Nightly)"])
        #expect(decide("abre o zim", with: apps).actions.isEmpty)
        #expect(decide("abre o zimb", with: apps).actions == [.openApplication(name: "Zimbro")])
        #expect(decide("abre o T3", with: apps).actions == [.openApplication(name: "T3 Code (Nightly)")])
        // A vowel heard another way is the same name; another consonant is another word.
        #expect(decide("abre o lumi", with: apps).actions == [.openApplication(name: "Lume")])
        #expect(decide("abre o rume", with: apps).actions.isEmpty)
        #expect(decide("abre o luve", with: apps).actions.isEmpty)
    }

    @Test(arguments: [
        ("abre o meil", "Mail"), ("abre o termimal", "Terminal"), ("abre o terminau", "Terminal"), ("abre o safri", "Safari"),
        ("abre a cauculadora", "Calculadora"), ("abre o calc", "Calculadora"), ("abre o fainder", "Finder"),
        ("abre a foto", "Fotos"), ("abre o mapa", "Mapas"), ("abre o jogo", "Jogos"),
    ])
    func aNameHeardAlmostRightStillOpens(_ text: String, _ app: String) {
        #expect(decide(text).actions == [.openApplication(name: app)], "\(text): \(decide(text))")
    }

    /// While the sentence is still said, only a name opens: what only resembles one waits for the whole of it.
    @Test func whileItIsSaidOnlyANameOpens() {
        let apps = installed(["Mail", "Safari", "Lousa", "Adobe Photoshop 2025", "Bloco Azul (Nightly)"])
        func opened(_ said: String) -> [String] {
            var live = LiveSpeechCoordinator(
                fastPath: FastPathEngine(appResolver: apps, system: .mac), applicationNames: { apps.snapshot().map(\.displayName) })
            let now = Date()
            return live.atThePause(Transcript(id: UUID(), text: said, isFinal: false, locale: "pt-BR", startedAt: now,
                                              updatedAt: now, providerID: "parakeet-local")).compactMap(\.application).map(\.displayName)
        }
        // A name, a listed mishearing, whole words of a name, its letters heard with other spaces.
        for (said, app) in [("abre a Lousa", "Lousa"), ("abre o saafari", "Safari"), ("abre o Photoshop", "Adobe Photoshop 2025"),
                            ("abre o sa fari", "Safari")] {
            #expect(opened(said) == [app], "\(said)")
        }
        // By a letter, by the start of a name, by ear: said whole, each opens.
        for (said, app) in [("abre o meil", "Mail"), ("abre o louza", "Lousa"), ("abre o adobe photo", "Adobe Photoshop 2025"),
                            ("abre o safarri", "Safari")] {
            #expect(opened(said) == [], "\(said)")
            #expect(decide(said, with: apps).actions == [.openApplication(name: app)], "\(said)")
        }
    }

    private static let factory = [
        "Mail", "Finder", "Safari", "Terminal", "Notas", "Mapas", "Calendário", "Calculadora", "Casa", "Fotos", "Jogos",
        "Outlook", "Bloco de Notas", "Explorador de Arquivos", "Maps",
    ]

    private static func opened(midSpeech said: String, with apps: InstalledAppsCatalog, system: HostSystem) -> [String] {
        var live = LiveSpeechCoordinator(
            fastPath: FastPathEngine(appResolver: apps, system: system), applicationNames: { apps.snapshot().map(\.displayName) })
        let now = Date()
        return live.atThePause(Transcript(id: UUID(), text: said, isFinal: false, locale: "pt-BR", startedAt: now,
                                          updatedAt: now, providerID: "parakeet-local")).compactMap(\.application).map(\.displayName)
    }

    /// Names cut off while being said, each of which opened Mail or Finder (recordings read by the local recognizer).
    @Test(arguments: [
        "abre o calo", "abre o canal", "abre o sapo", "abre o gui", "abre o man", "open man", "go full", "open full",
        "vai para o fingo",
    ])
    func aCutNameOpensNeitherMailNorFinder(_ said: String) {
        let apps = installed(Self.factory), wrong: Set<String> = ["Mail", "Finder", "Outlook", "Explorador de Arquivos"]
        for system in [HostSystem.mac, .windows] {
            #expect(wrong.isDisjoint(with: Self.opened(midSpeech: said, with: apps, system: system)), "\(said) \(system)")
            let decision = decide(said, system: system, with: apps)
            for action in decision.actions {
                if case let .openApplication(name) = action { #expect(!wrong.contains(name), "\(said) \(system): \(name)") }
            }
            if case .chooseApplication = decision.clarification { Issue.record("\(said) \(system): \(decision)") }
        }
    }

    /// "Open map" may be Maps once it is the whole sentence; before that it may be the start of "open mail".
    @Test(arguments: ["open map", "abre as llotas"])
    func aNameByResemblanceWaitsForTheFinal(_ said: String) {
        let apps = installed(Self.factory)
        for system in [HostSystem.mac, .windows] {
            #expect(Self.opened(midSpeech: said, with: apps, system: system) == [], "\(said) \(system)")
        }
    }

    /// The start of "Open my terminal", as the recognizer has written it.
    @Test(arguments: ["Open the same.", "open same", "open my", "abre o meu", "abre os meus"])
    func theStartOfASentenceIsNoMail(_ said: String) {
        #expect(decide(said).actions.isEmpty, "\(said): \(decide(said).actions)")
    }
}
