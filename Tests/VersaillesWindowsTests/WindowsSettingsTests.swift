import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
#if canImport(VersaillesLinux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

/// What the pages asked of the rest of the app, in order.
final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func note(_ what: String) { lock.withLock { all.append(what) } }
    func take() -> [String] { lock.withLock { defer { all = [] }; return all } }
}

extension UserDefaults {
    /// What the next opening of the app finds.
    static func written(_ suite: String) throws -> [String: Any] {
        let folder = try #require(Here.preferences)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(suite + ".plist")) else { return [:] }
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }
}

/// Settings that save apart from the person's, with a provider that always answers.
struct Bench {
    let suite = "ajustes-\(UUID().uuidString)"
    let asked = Asked()
    let store: ConfigurationStore
    let secrets: any SecretStore
    let transport: MockHTTPTransport
    let voice: WindowsVoiceModels
    let settings: WindowsSettings
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    init(languages: [String] = ["pt-BR"], saved: [ConfiguredProvider]? = nil, secrets: any SecretStore = InMemorySecretStore(),
         transport: MockHTTPTransport = MockHTTPTransport(), web: (any HTTPTransport)? = nil,
         voices: [WindowsVoiceModel] = WindowsVoiceModel.all, _ change: (inout WindowsSettings.Outside) -> Void = { _ in }) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
        self.secrets = secrets
        self.transport = transport
        voice = WindowsVoiceModels(root: folder.appendingPathComponent("voz", isDirectory: true), settings: suite, models: voices)
        if let saved { try store.save(ProvidersConfiguration(providers: saved)) }
        var outside = WindowsSettings.Outside(
            test: { ProviderConnectionReport(providerID: $0.id, isSuccess: true, messagePtBR: "Funciona") },
            testPaid: { ProviderConnectionReport(providerID: $0.id, isSuccess: true, messagePtBR: "Chamada real funciona", mayCostMoney: true, performedPaidCall: true) }
        )
        outside.open = { [asked] description, section in
            let control = description.prefix { $0 != "\n" }.split(separator: "\t").dropFirst(2).map(String.init) // when there is one to go to
            asked.note((["open", section?.rawValue ?? "-"] + control + ["\(description.contains("\nsetup\t"))"]).joined(separator: " "))
        }
        outside.setTheme = { [asked] in asked.note("theme \($0.rawValue)") }
        outside.sessionPartsChanged = { [asked] in
            asked.note("session")
            return Task {}
        }
        outside.setSilent = { [asked] in asked.note("silent \($0)") }
        outside.openURL = { [asked] in asked.note("url \($0.absoluteString)") }
        // The bar of the level is one for the whole program: a page with no window would move the one another test has open.
        outside.showLevel = { _ in }
        change(&outside)
        settings = WindowsSettings(store: store, secrets: secrets, voice: voice, outside: outside, settings: suite, languages: languages, transport: web ?? transport)
    }

    func end() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent())
    }

    func take(_ changes: String...) async { for change in changes { await settings.take(change) } }

    func key(_ name: String) async throws -> String? { try await secrets.secret(for: SecretRef(name: name))?.reveal() }
    /// The recognizer the app would find.
    var speech: ConfiguredProvider? { (try? store.load()).flatMap(WindowsProviderForm.speech) }
    /// The spoken-reply provider the app would find.
    var speechReply: ConfiguredProvider? { (try? store.load()).flatMap(WindowsProviderForm.speechReply) }
}

extension SettingsLine {
    var id: String? {
        switch self {
        case let .toggle(id, _, _, _, _), let .option(id, _, _, _, _, _, _, _), let .list(id, _, _, _), let .text(id, _, _, _, _, _), let .adder(id, _), let .chip(id, _, _, _), let .secret(id, _, _),
             let .button(id, _, _, _), let .icon(id, _, _, _), let .recorder(id, _, _, _, _), let .tabs(id, _, _), let .handle(id, _, _), let .paragraph(id, _, _, _), let .search(id, _, _, _, _, _, _): id
        default: nil
        }
    }

    /// Which of the tabs is on.
    var chosen: String? { if case let .tabs(_, value, _) = self { value } else { nil } }

    /// What the person could change it to.
    var another: String? {
        switch self {
        case let .toggle(_, on, enabled, _, _): enabled ? on ? "0" : "1" : nil
        case let .option(_, value, on, _, _, _, _, _): on ? nil : value
        case let .list(_, value, _, choices), let .tabs(_, value, choices): choices.first { $0.value != value }?.value
        case .text, .paragraph: "Exemplo"
        default: nil
        }
    }
}

@Suite struct WindowsSettingsTests {
    @Test(arguments: ["pt-BR", "en-US"]) func theSectionsAreTheOnesOfTheMacWithTheTextsOfWindows(_ language: String) async throws {
        let bench = try Bench(languages: [language])
        defer { bench.end() }
        let lines = await bench.settings.lines
        #expect(lines.compactMap { if case let .page(section, _, _) = $0 { section } else { nil } } == SettingsSection.allCases)
        let texts = SettingsLine.encode(lines).replacingOccurrences(of: "Português", with: "")
        #expect(Here.foreignWords(in: texts) == [])
        #expect(texts.contains { "ãçéêíóõú".contains($0) } == (language == "pt-BR"), "a text is in one language only")
    }

    /// What the app reads, by the control that changes it. A new control has to come in here.
    private static let read: [String: @Sendable (Bench) -> String] = {
        var read: [String: @Sendable (Bench) -> String] = [
            "speech.enabled": { $0.speech?.enabled == true ? "1" : "0" },
            "speech.model": { $0.speech?.model ?? "" },
            "tts.enabled": { $0.speechReply?.enabled == true ? "1" : "0" },
            "tts.model": { $0.speechReply?.model ?? "" },
            "tts.voice": { $0.speechReply?.options["voice"] ?? "" },
            "speech.language": { SpeechLanguage.current(in: $0.defaults).rawValue },
            "wake.enabled": { WakeSettings.load(from: $0.defaults, preferredLanguages: ["pt-BR"]).isEnabled ? "1" : "0" },
            "wake.phrase:1": { WakeSettings.load(from: $0.defaults, preferredLanguages: ["pt-BR"]).phrases.first ?? "" },
            "wake.phrase:2": { WakeSettings.load(from: $0.defaults, preferredLanguages: ["pt-BR"]).phrases.dropFirst().first ?? "" },
            "wake.sensitivity": { WakeSettings.load(from: $0.defaults, preferredLanguages: ["pt-BR"]).sensitivity.rawValue },
            "followUp.enabled": { WakeSettings.load(from: $0.defaults).followUpEnabled ? "1" : "0" },
            "followUp.seconds": { String(WakeSettings.load(from: $0.defaults).followUpSeconds) },
            "sound.lowers": { ListeningVolume.rule(defaults: $0.defaults)() ? "1" : "0" },
            "sound.reduceNoise": { VoiceInputSettings.load(from: $0.defaults).reduceNoise ? "1" : "0" },
            "words": { PersonalWords.load(from: $0.defaults).words.joined(separator: ", ") },
            "replies.silent": { SilentReplies.isOn(in: $0.defaults) ? "1" : "0" },
            "voice.alwaysReady": { VoiceModelResidency.keepVoiceModelLoaded(in: $0.defaults) ? "1" : "0" },
            "typing": { TypingSettings.load(from: $0.defaults).mode.rawValue },
            "visibility": { ActionVisibilitySettings.load(from: $0.defaults).visibility.rawValue },
            "theme": { PillThemeSettings.load(from: $0.defaults).theme.rawValue },
            "privacy.history": { PrivacySettings.isUsingBrowserHistory(in: $0.defaults) ? "1" : "0" },
            "privacy.log": { $0.defaults.bool(forKey: FailureLogStore.defaultsKey) ? "1" : "0" },
        ]
        for category in ConfirmationCategory.visible {
            if category == .sendOrPublish {
                read["confirm.\(category.rawValue)"] = {
                    UserDefaultsConfirmationPreferencesStore(defaults: $0.defaults).load().asksWhenSaidWithoutShortcut ? "1" : "0"
                }
            } else {
                read["confirm.\(category.rawValue)"] = {
                    UserDefaultsConfirmationPreferencesStore(defaults: $0.defaults).load().asks(before: category) ? "1" : "0"
                }
            }
        }
        return read
    }()

    /// The provider has a button, and tests of its own.
    @Test func eachControlChangesWhatTheAppReadsAndNothingElse() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        // One that was used before: the first time there is a model to save too.
        await bench.take("speech.enabled\t1", "speech.enabled\t0", "tts.enabled\t1", "tts.enabled\t0")
        var changed: Set<String> = []
        func linesOutsideProviders(_ lines: [SettingsLine]) -> [SettingsLine] {
            guard let voice = lines.firstIndex(where: { if case .page(.voice, _, _) = $0 { true } else { false } }) else { return lines }
            return Array(lines[voice...])
        }
        for line in await bench.settings.lines {
            guard let id = line.id, !id.hasPrefix("provider.") else { continue }
            let chosen = switch id {
            case "tts.voice": "exemplo"
            case "wake.phrase:2": "Outro exemplo"
            case "followUp.seconds": "45"
            default: line.another
            }
            guard let value = chosen else { continue }
            changed.insert(id)
            let (before, had) = (await bench.settings.lines, Self.read.mapValues { $0(bench) })
            await bench.settings.take("\(id)\t\(value)")
            let (after, has) = (await bench.settings.lines, Self.read.mapValues { $0(bench) })
            #expect(has == had.merging([id: value]) { $1 }, "\(id)")
            // The voice over the internet is also written on the page of the providers.
            let editsVoiceProvider = ["speech.enabled", "speech.model", "tts.enabled", "tts.model", "tts.voice"].contains(id)
            let lhs = editsVoiceProvider ? linesOutsideProviders(before) : before
            let rhs = editsVoiceProvider ? linesOutsideProviders(after) : after
            // There is something to restore now, "Enviar ou publicar" holds the line below it: `WindowsConfirmationsPageTests`,
            // the time to go on listening is off with its switch,
            // and the test of the name no longer asks for its switch: `WindowsWakeTestTests`.
            if id == "words" {
                var withoutWord = rhs
                if let word = rhs.firstIndex(where: { $0.id == "words.remove:\(value)" }) { withoutWord.removeSubrange(word - 1...word) } // and its row
                let onlyWords = zip(lhs, withoutWord).allSatisfy { $0 == $1 || $0.id == "words" }
                #expect(lhs.count == withoutWord.count && onlyWords, "\(id)")
            } else {
                let removal = id.replacingOccurrences(of: "wake.phrase:", with: "wake.phrase.remove:") // it says which phrase it takes away
                let isAlone = zip(lhs, rhs).allSatisfy { $0 == $1 || [id, "confirm.restore", "privacy.report", "privacy.log.delete", removal].contains($0.id) }
                #expect(lhs.count == rhs.count && (isAlone || ["confirm.sendOrPublish", "wake.enabled", "followUp.enabled", "followUp.seconds"].contains(id)), "\(id)")
            }
            if case let .toggle(_, on, _, _, _) = line { await bench.settings.take("\(id)\t\(on ? "1" : "0")") }
        }
        let offered = Self.read.keys.filter { $0 != "sound.reduceNoise" || !WindowsSettings.missing.contains(.noiseReduction) }
        #expect(changed == Set(offered), "the table has what the window has")
    }

    /// Foundation keeps a change in memory here until it is told to write it: the app opened again as if nothing had been chosen.
    @Test func whatWasChosenIsThereTheNextTimeTheAppOpens() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("theme\tdark", "typing\tpaste")
        #expect(try UserDefaults.written(bench.suite)[PillThemeSettings.themeKey] as? String == "dark")
        #expect(try UserDefaults.written(bench.suite)[TypingSettings.typingModeKey] as? String == "paste")
    }

    /// The volume to give back after a crash is worth nothing in the memory of the app that crashed.
    @Test func theVolumeToGiveBackIsWrittenBeforeItIsLowered() throws {
        let bench = try Bench()
        defer { bench.end() }
        let record = ListeningVolume.Record.kept(in: bench.defaults)
        record.save(["saída": .init(before: 0.8, put: 0.16, moving: true)])
        #expect(try UserDefaults.written(bench.suite)[ListeningVolume.Record.key] != nil)
        record.save([:])
        #expect(try UserDefaults.written(bench.suite)[ListeningVolume.Record.key] == nil)
    }

    @Test func restoringPutsTheQuestionsBack() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let factory = await bench.settings.lines
        await bench.settings.take("confirm.payOrBuy\t0")
        await bench.settings.take("confirm.deletePermanently\t0")
        #expect(await bench.settings.lines != factory)
        await bench.settings.take("confirm.restore\t")
        #expect(await bench.settings.lines == factory)
    }

    @Test func whatTheWindowDoesNotKnowChangesNothing() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let before = await bench.settings.lines
        for change in ["", "typing", "typing\tslow", "theme\tblue", "confirm.everything\t1", "nothing\t1"] { await bench.settings.take(change) }
        #expect(await bench.settings.lines == before)
    }

    #if os(Windows)
    @Test func whatThisComputerSaysIsReadWhenTheWindowComesBack() async throws {
        let microphone = Asked()
        let bench = try Bench {
            $0.microphone = { microphone.take().isEmpty ? .granted : .denied }
            $0.computer = { HardwareInfo(chip: "Chip de exemplo", architecture: "x86_64", physicalMemoryBytes: 34_250_000_000, hasNeuralEngine: false,
                                         osName: "Windows", osVersion: OSVersion(major: 10, minor: 0, patch: 26_100)) }
            $0.version = "9.8.7"
        }
        defer { bench.end() }
        #expect(await bench.settings.lines.contains(.status(.plain, "Sem microfone")))
        await bench.settings.show(welcome: false)
        let lines = await bench.settings.lines
        #expect(lines.filter { $0 == .status(.plain, "Concedida") }.count == 2)
        #expect(lines.contains(.row("", "Chip de exemplo · x86_64 · 32 GB · Windows 11", on: .bare)))
        #expect(lines.contains(.row("Versailles 9.8.7")))
        microphone.note("the person blocked it")
        await bench.settings.take("window.activated\t")
        #expect(await bench.settings.lines.contains(.status(.plain, "Bloqueado")))
    }
    #endif

    @Test func theVersionIsTheOneBesideTheProgram() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versão-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("Versailles.exe")
        #expect(WindowsSettings.installedVersion(beside: program) == nil)
        try Data("9.8.7\r\n".utf8).write(to: folder.appendingPathComponent("version.txt"))
        #expect(WindowsSettings.installedVersion(beside: program) == "9.8.7")
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func generalPageUpdateCopyFollowsWhetherTheAppCanReplaceItself(_ language: String) async throws {
        let bench = try Bench(languages: [language]) { $0.version = "0.1.0" }
        defer { bench.end() }
        let words = UpdateText(preferredLanguages: [language])
        let next = try #require(AppVersionNumber("0.2.0"))
        await bench.settings.show(welcome: false)

        let (notifyOnly, autoReplace) = await MainActor.run {
            let store = UpdateSettings(defaults: bench.defaults)
            return (
                UpdateModel(current: next, canReplace: false, settings: store, work: .unavailable).canReplace,
                UpdateModel(current: next, canReplace: true, settings: store, work: .unavailable).canReplace
            )
        }
        #expect(!notifyOnly && autoReplace)

        await bench.settings.applyUpdates(
            status: words.status(.available(next), restartsWhenFree: false, lastCheck: nil),
            action: words.openPage, actionId: "general.updates.page", automatic: true, canReplace: false
        )
        let notifyLines = await bench.settings.lines
        let notifyEncoded = SettingsLine.encode(notifyLines).replacingOccurrences(of: "Português", with: "")
        #expect(Here.foreignWords(in: notifyEncoded).isEmpty)
        #expect(notifyLines.contains(.toggle("general.updates.automatic", true, side: .left)))
        #expect(!notifyLines.contains(.row(words.automatic, words.automaticDetail)))
        if language == "pt-BR" {
            #expect(notifyLines.contains {
                if case let .row(title, detail, _, _) = $0 {
                    title == "Avisar sobre versão nova" && detail.contains("avisa") && detail.contains("baixa pela página") && !detail.contains("e a baixa")
                } else { false }
            })
        } else {
            #expect(notifyLines.contains {
                if case let .row(title, detail, _, _) = $0 {
                    title == "Notify about new versions" && detail.contains("lets you know") && detail.contains("download it from the page") && !detail.contains("downloads it")
                } else { false }
            })
        }
        await bench.take("general.updates.automatic\t0")
        #expect(await bench.settings.lines.contains(.toggle("general.updates.automatic", false, side: .left)))

        await bench.settings.applyUpdates(
            status: words.status(.upToDate, restartsWhenFree: false, lastCheck: .now),
            action: words.lookNow, actionId: "general.updates.look", automatic: true, canReplace: true
        )
        let autoLines = await bench.settings.lines
        let autoEncoded = SettingsLine.encode(autoLines).replacingOccurrences(of: "Português", with: "")
        #expect(Here.foreignWords(in: autoEncoded).isEmpty)
        #expect(autoLines.contains(.row(words.automatic, words.automaticDetail)))
        #expect(autoLines.contains(.toggle("general.updates.automatic", true, side: .left)))
    }

    @Test func theWelcomeIsThereUntilTheWindowCloses() async throws {
        // An existing user (with a provider) revisiting the welcome guide from General returns to Settings after closing.
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.settings.take("general.welcome\t")
        await bench.settings.show(welcome: false)
        await bench.settings.take("window.closed\t")
        await bench.settings.show(welcome: false)
        #expect(bench.asked.take() == ["open - false", "open - true", "open - true", "open - false"])
    }

    /// A notice takes the person to what it is about, and opening from the menu keeps the page they were on.
    @Test func aNoticeOpensTheRightPlace() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.show(section: .permissions)
        await bench.settings.show(section: .voice, at: "words")
        await bench.settings.show()
        #expect(bench.asked.take() == ["open permissions false", "open voice words false", "open - false"])
        #expect(await bench.settings.lines.first == .window(title: "Configurações do Versailles"), "once: the next change does not take the keyboard there")
    }

    @Test func changesAreHeardInTheOrderOfTheClicks() async throws {
        let (updates, update) = AsyncStream<Void>.makeStream()
        let bench = try Bench { $0.update = { _ in update.yield() } }
        defer { bench.end() }
        let clicks = (0..<30).map { PillTheme.allCases[$0 % PillTheme.allCases.count].rawValue }
        for theme in clicks { bench.settings.heard("theme\t\(theme)") }
        var left = clicks.count
        for await _ in updates { left -= 1; if left == 0 { break } }
        #expect(bench.asked.take() == clicks.map { "theme \($0)" })
    }
}

@Suite struct WindowsVoiceSettingsTests {
    @Test func eachModelSaysHowItIsAndWhatCanBeDone() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        func model(_ name: String, _ phase: WindowsVoiceModels.Phase) async -> [SettingsLine] {
            let lines = await bench.settings.modelLines(phase), first = lines.firstIndex { if case .row(name, _, _, _) = $0 { true } else { false } }!
            return Array(lines[first...].dropFirst().prefix { if case .row = $0 { false } else { true } })
        }
        let get = SettingsLine.button("voice.get:fluid-speech-pro", "Baixar"), used = [SettingsLine.status(.ok, "Em uso"), .button("voice.off", "Não usar")]
        #expect(await model("Parakeet v3", .idle) == [used[0], .button("voice.ask:parakeet-v3", "Remover", enabled: false), used[1]])
        #expect(await model("Fluid Speech Pro", .idle) == [get])
        #expect(await model("Fluid Speech Pro", .downloading("fluid-speech-pro", percent: 42)) == [.progress(42), .button("voice.cancel", "Cancelar")])
        #expect(await model("Parakeet v3", .downloading("fluid-speech-pro", percent: 42)) == used, "one thing at a time")
        #expect(await model("Fluid Speech Pro", .failed("fluid-speech-pro", .space)) == [.status(.bad, "Falta espaço no disco."), get])
        #expect(await model("Parakeet v3", .removing("parakeet-v3")) == [.status(.plain, "Removendo…")])
        await bench.take("voice.off")
        #expect(await model("Parakeet v3", .idle) == [.button("voice.ask:parakeet-v3", "Remover"), .button("voice.use:parakeet-v3", "Usar")])
        #expect(bench.asked.take() == ["session"])
        let lines = await bench.settings.modelLines(.downloading("fluid-speech-pro", percent: 42))
        #expect(lines.contains(.row("Fluid Speech Pro", "Mais preciso, mais lento. Baixando 42% de \(Here.megabytes(.fluidPro)) MB.", mark: .voice)))
        #expect(lines.contains(.row("Parakeet v3", "Rápido. \(Here.megabytes(.parakeet)) MB. O áudio não sai deste computador.", mark: .voice)))
    }

    @Test func aDamagedModelSaysSoAndOffersDownloadAgain() async throws {
        let ptBench = try Bench(languages: ["pt-BR"])
        defer { ptBench.end() }
        try ptBench.voice.pretendToHave(.parakeet)
        await ptBench.voice.markDamaged("parakeet-v3")
        await ptBench.settings.show()
        let ptLines = await ptBench.settings.lines
        let damagedText = WindowsVoiceModels.Failure.damaged.text(preferredLanguages: ["pt-BR"])
        #expect(ptLines.filter { $0 == .status(.bad, damagedText) }.count == 1)
        #expect(ptLines.contains(.button("voice.get:parakeet-v3", "Baixar de novo")))
        #expect(ptLines.contains(.button("voice.ask:parakeet-v3", "Remover")))
        #expect(!ptLines.contains(.status(.ok, "Em uso")))

        let enBench = try Bench(languages: ["en-US"])
        defer { enBench.end() }
        try enBench.voice.pretendToHave(.parakeet)
        let enLines = await enBench.settings.modelLines(.failed("parakeet-v3", .download), damaged: ["parakeet-v3"])
        #expect(enLines.contains(.button("voice.get:parakeet-v3", "Download again")))
        #expect(!enLines.contains(.status(.ok, "In use")))
    }

    @Test func alwaysReadyToggleAndLocalWordsCopyAndHardwareRecommendation() async throws {
        let big = HardwareInfo(chip: "Test CPU", architecture: "x86_64", physicalMemoryBytes: 16 * 1_073_741_824,
                               performanceCores: 8, efficiencyCores: nil, hasNeuralEngine: false, osName: "Windows",
                               osVersion: OSVersion(major: 10, minor: 0, patch: 26100))
        let notified = Asked()
        let bench = try Bench(languages: ["pt-BR"]) {
            $0.computer = { big }
            $0.voiceResidencyChanged = { notified.note("residency") }
        }
        defer { bench.end() }
        await bench.settings.show()
        let lines = await bench.settings.lines
        #expect(lines.contains(.toggle("voice.alwaysReady", false, side: .left)))
        #expect(lines.contains { if case let .note(text, _) = $0 {
            text.contains("Recomendamos a Parakeet v3") && text.contains("menos de meio segundo")
                && text.contains("1,8–3,9") && text.contains("demora mais")
        } else { false } })
        #expect(lines.contains { if case let .row(_, detail, _, _) = $0 { detail.contains(Here.says("Valem na voz deste computador e na pela internet.")) } else { false } })
        await bench.take("voice.alwaysReady\t1")
        #expect(VoiceModelResidency.keepVoiceModelLoaded(in: bench.defaults))
        #expect(notified.take() == ["residency"])

        let small = HardwareInfo(chip: "Small CPU", architecture: "x86_64", physicalMemoryBytes: 4 * 1_073_741_824,
                                 performanceCores: 2, efficiencyCores: nil, hasNeuralEngine: false, osName: "Windows",
                                 osVersion: OSVersion(major: 10, minor: 0, patch: 26100))
        let smallBench = try Bench(languages: ["en-US"]) { $0.computer = { small } }
        defer { smallBench.end() }
        await smallBench.settings.show()
        let smallLines = await smallBench.settings.lines
        #expect(smallLines.contains { if case let .note(text, _) = $0 { text.contains("at least 6 GB") } else { false } })
    }

    /// With a request under way, the model it uses takes long to leave. The window goes on.
    @Test func nothingInTheWindowWaitsForAVoiceThatIsLeaving() async throws {
        let (ends, end) = AsyncStream<Void>.makeStream(), (updates, update) = AsyncStream<String>.makeStream()
        let request = Task { for await _ in ends { break } }
        let bench = try Bench { $0.sessionPartsChanged = { request }; $0.update = { update.yield($0) } }
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        await bench.take("voice.off", "voice.ask:parakeet-v3", "voice.remove:parakeet-v3", "typing\tpaste")
        #expect(await bench.settings.lines.contains(.status(.plain, "Removendo…")))
        #expect(TypingSettings.load(from: bench.defaults).mode == .paste)
        end.yield()
        for await lines in updates where lines.contains("voice.get:parakeet-v3") { break }
        #expect(!bench.voice.isInstalled(.parakeet))
    }

    @Test func aDownloadThatFailsSaysSoByItself() async throws {
        let (updates, update) = AsyncStream<String>.makeStream()
        let bench = try Bench(voices: [.huge]) { $0.update = { update.yield($0) } }
        defer { bench.end() }
        bench.settings.heard("voice.get:enorme\t")
        for await lines in updates where lines.contains("Falta espaço no disco.") { break }
        #expect(await bench.settings.lines.contains(.button("voice.get:enorme", "Baixar")))
        #expect(bench.asked.take().isEmpty)
    }

    @Test func theVoiceOverTheInternetGoesWithTheProvider() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.text("speech.model", value: "", width: 150, hint: "whisper-1")))
        await bench.take("speech.enabled\t1")
        let first = try #require(bench.speech)
        #expect(first.id.rawValue == "primary-stt" && first.enabled && first.priority == 1 && first.model == "whisper-1")
        #expect(first.baseURL?.absoluteString == "https://api.quebragalho.dev/v1" && first.secretRef?.name == "provider.quebragalho.apiKey")
        // Adding a compatible provider and promoting it to primary text moves the borrowed speech endpoint along with it.
        await bench.take("speech.model\toutro-exemplo",
                         "provider.add\t", "provider.addKind:openAI\t",
                         "provider.new.title\tMeu Servidor", "provider.new.address\thttps://meu.exemplo/v1",
                         "provider.new.model\tmodelo-x", "provider.new.key\tchave-inventada-1234",
                         "provider.new.save\t", "provider.back\t", "provider.move:meu-servidor\t-1")
        let second = try #require(bench.speech)
        #expect(second.enabled && second.model == "outro-exemplo")
        #expect(second.baseURL?.absoluteString == "https://meu.exemplo/v1" && second.secretRef?.name == "provider.meu-servidor.apiKey")
        await bench.take("speech.enabled\t0")
        #expect(bench.speech?.enabled == false)
        await bench.take("speech.enabled\t1")
        #expect(bench.speech == second)
    }

    @Test(arguments: [
        (nil, "Salve antes um provedor, na seção Provedores."),
        (ConfiguredProvider.claudeCodeSubscription(), "O Versailles não sabe mandar áudio para o seu provedor."),
    ]) func withNowhereToSendTheSoundTheRowSaysWhy(_ provider: ConfiguredProvider?, _ why: String) async throws {
        let bench = try Bench(saved: provider.map { [$0] })
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.row("Nuvem (sua chave)", why, mark: .cloud, on: .bare)))
        #expect(await !bench.settings.lines.contains { $0.id?.hasPrefix("speech.e") == true || $0.id == "speech.model" })
        await bench.take("speech.enabled\t1")
        #expect(bench.speech == nil)
    }

    /// Written by hand, with an address and a key of its own.
    @Test func turningItOffStopsEveryRecognizerAndKeepsWhatTheyHave() async throws {
        func mine(_ id: String, on: Bool = true) -> ConfiguredProvider {
            ConfiguredProvider(id: ProviderID(rawValue: id), type: .openAISpeech, capabilities: [.speechToText, .audioInput], priority: 5, enabled: on,
                               baseURL: URL(string: "https://voz.exemplo"), model: "voz-exemplo", secretRef: SecretRef(name: "minha-chave"))
        }
        let speaker = ConfiguredProvider(id: ProviderID(rawValue: "fala"), type: .openAISpeech, capabilities: [.textToSpeech], priority: 5, model: "tts-exemplo")
        let bench = try Bench(saved: [.quebraGalho(), mine("uma"), mine("outra"), speaker])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("speech.enabled\t0")
        #expect(try bench.store.load().providers.map(\.enabled) == [true, false, false, true])
        await bench.take("speech.enabled\t1")
        #expect(try bench.store.load().providers == [.quebraGalho(), mine("uma"), mine("outra", on: false), speaker])
    }

    @Test func aModelNameThatIsNotAcceptedStaysInTheFieldToBeCorrected() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("speech.enabled\t1", "speech.model\tcom espaço")
        let why = SettingsLine.status(.bad, "Esse nome de modelo não é aceito. Use letras, números e . _ : / @ + -, sem espaços.")
        #expect(await bench.settings.lines.contains(.text("speech.model", value: "com espaço", width: 150, hint: "whisper-1")))
        #expect(await bench.settings.lines.contains(why))
        #expect(bench.speech?.model == "whisper-1")
        await bench.take("speech.model\t ")
        #expect(await bench.settings.lines.contains(.text("speech.model", value: "whisper-1", width: 150, hint: "whisper-1")))
        #expect(await !bench.settings.lines.contains(why))
    }

    /// What is agreed to by turning a switch on is under it, outside its row: a screen reader has to say it with the switch.
    @Test func whatTurningASwitchOnMeansIsSaidWithIt() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        let lines = await bench.settings.lines
        for id in ["privacy.log", "privacy.history", "provider.localOnly"] {
            let after = try #require(lines.firstIndex { $0.id == id }) + 1
            let next = lines[after...].first { if case .note = $0 { true } else if case .row = $0 { true } else { false } }
            guard case let .note(words, explains) = next else { Issue.record("\(id) has no words"); continue }
            #expect(explains && !words.isEmpty, "\(id)")
        }
    }

    /// As on the Mac, the time is any number of seconds from 10 to 300.
    @Test func theTimeToGoOnListeningIsANumber() async throws {
        let bench = try Bench()
        defer { bench.end() }
        bench.defaults.set(45, forKey: WakeSettings.followUpSecondsKey)
        func field(_ value: String, enabled: Bool = true) -> SettingsLine { .text("followUp.seconds", value: value, width: 66, enabled: enabled) }
        let lines = await bench.settings.lines
        #expect(lines.contains(.row("Tempo (segundos)", "10–300", on: .inline)) && lines.contains(field("45")))
        // Before it is on: whom it hears, and where the words may go.
        let said = lines.compactMap { if case let .row(title, detail, _, _) = $0, title == "Continuar ouvindo depois do pedido" { detail } else { nil } }.first ?? ""
        #expect(said.contains("Por 45 segundos") && said.contains("mesmo a outra pessoa, pode ir com a tela ao modelo de texto"), "\(said)")
        for (typed, saved) in [(" 90 ", 90), ("999999", 300), ("muito", 300), ("1", 10)] {
            await bench.take("followUp.seconds\t\(typed)")
            #expect(WakeSettings.load(from: bench.defaults).followUpSeconds == saved)
            #expect(await bench.settings.lines.contains(field("\(saved)")), "what is not a time gives its place to the one that is saved")
        }
        await bench.take("followUp.enabled\t0")
        #expect(await bench.settings.lines.contains(field("10", enabled: false)))
    }

    @Test func theWordsAreCleanedAndWhatDoesNotFitIsSaid() async throws {
        let bench = try Bench()
        defer { bench.end() }

        // Adding cleans, splits on commas/newlines, deduplicates, lists newest first and adds remove buttons.
        await bench.take("words\t GitHub ,, Fulana\r\nde Exemplo, github, -")
        #expect(PersonalWords.load(from: bench.defaults).words == ["GitHub", "Fulana", "de Exemplo"])
        var lines = await bench.settings.lines
        #expect(lines.contains(.chip("words.remove:GitHub", word: "GitHub", name: "Remover “GitHub”")))
        #expect(lines.contains(.chip("words.remove:Fulana", word: "Fulana", name: "Remover “Fulana”")))
        #expect(lines.contains(.chip("words.remove:de Exemplo", word: "de Exemplo", name: "Remover “de Exemplo”")))
        #expect(lines.contains(.text("words", value: "-", width: 200, hint: "Outra palavra")))
        #expect(lines.contains(.status(.bad, "Falta uma letra ou um número.")))
        #expect(bench.asked.take() == ["session"])

        // Adding a word already in the list leaves the saved list untouched, marks it and does not rebuild the session.
        await bench.take("words\tgithub", "words.add\t")
        #expect(PersonalWords.load(from: bench.defaults).words == ["GitHub", "Fulana", "de Exemplo"])
        lines = await bench.settings.lines
        #expect(lines.contains(.status(.plain, "GitHub já está na lista.")))
        #expect(lines.contains(.chip("words.remove:GitHub", word: "GitHub", name: "Remover “GitHub”", lit: true)))
        #expect(bench.asked.take().isEmpty)

        // A word over the maximum length stays in the draft with its reason.
        let tooLong = String(repeating: "a", count: PersonalWords.maximumLength + 1)
        await bench.take("words\t\(tooLong)")
        #expect(await bench.settings.lines.contains(.text("words", value: tooLong, width: 200, hint: "Outra palavra")))
        #expect(await bench.settings.lines.contains(.status(.bad, "Comprida demais: use até 60 letras.")))

        // Removing a word updates the list and rebuilds the session.
        await bench.take("words.remove:Fulana\t")
        #expect(PersonalWords.load(from: bench.defaults).words == ["GitHub", "de Exemplo"])
        #expect(await !bench.settings.lines.contains(.chip("words.remove:Fulana", word: "Fulana", name: "Remover “Fulana”")))
        #expect(bench.asked.take() == ["session"])

        // Backspace in the empty field takes the newest away, and of an empty list, nothing.
        await bench.take("words\tNova", "words.add\tnewest")
        #expect(PersonalWords.load(from: bench.defaults).words == ["GitHub", "de Exemplo"])
        _ = bench.asked.take()

        // Filling to the limit turns the field off, collapses past 24 with Show All / Show Fewer, and re-enables after remove.
        await bench.take("words\t\((1...105).map { "palavra\($0)" }.joined(separator: ","))")
        #expect(PersonalWords.load(from: bench.defaults).words.count == PersonalWords.maximumCount)
        lines = await bench.settings.lines
        #expect(lines.contains(.text("words", value: "", width: 200, hint: "Lista cheia", enabled: false)))
        #expect(lines.contains(.button("words.more", "Mostrar todas as 100")))
        #expect(lines.filter { $0.id?.hasPrefix("words.remove:") == true }.count == WindowsPersonalWordsEditor.shownAtFirst)

        await bench.take("words.more\t")
        lines = await bench.settings.lines
        #expect(lines.contains(.button("words.more", "Mostrar menos")))
        #expect(lines.filter { $0.id?.hasPrefix("words.remove:") == true }.count == PersonalWords.maximumCount)

        await bench.take("words.remove:GitHub\t")
        #expect(PersonalWords.load(from: bench.defaults).words.count == PersonalWords.maximumCount - 1)
        #expect(await bench.settings.lines.contains(.text("words", value: "", width: 200, hint: "Outra palavra")))

        // Closing drops transient notices while keeping saved words.
        await bench.take("words\t---", "window.closed\t")
        #expect(await !bench.settings.lines.contains(.status(.bad, "Falta uma letra ou um número.")))
        #expect(PersonalWords.load(from: bench.defaults).words.count == PersonalWords.maximumCount - 1)
    }

    @Test func theWakeChoicesAreSavedAndReachTheAssembly() async throws {
        let changed = Asked()
        let bench = try Bench(languages: ["pt-BR"]) {
            $0.wakeChanged = { settings in
                changed.note("\(settings.isEnabled)|\(settings.phrases.joined(separator: ","))|\(settings.sensitivity.rawValue)|\(settings.followUpEnabled)")
            }
        }
        defer { bench.end() }
        WakeSettings(isEnabled: false, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]).save(to: bench.defaults)
        await bench.take("wake.enabled\t1", "wake.phrase.add\t", "wake.phrase:2\tOi Versailles", "wake.sensitivity\tlenient", "followUp.enabled\t0")
        let saved = WakeSettings.load(from: bench.defaults, preferredLanguages: ["pt-BR"])
        #expect(saved.isEnabled && saved.phrases == ["Versailles", "Oi Versailles"])
        #expect(saved.sensitivity == .lenient && !saved.followUpEnabled)
        #expect(changed.take() == [
            "true|Versailles|balanced|true",
            "true|Versailles,Oi Versailles|balanced|true",
            "true|Versailles,Oi Versailles|lenient|true",
            "true|Versailles,Oi Versailles|lenient|false",
        ])

        // Invalid draft stays in the field with its reason and does not overwrite saved phrases.
        await bench.take("wake.phrase:1\toi")
        #expect(WakeSettings.load(from: bench.defaults, preferredLanguages: ["pt-BR"]).phrases == ["Versailles", "Oi Versailles"])
        #expect(changed.take().isEmpty)
        let invalidLines = await bench.settings.lines
        #expect(invalidLines.contains(.text("wake.phrase:1", value: "oi", width: 260, hint: "Ex.: Versailles", name: "Frase 1")))
        #expect(invalidLines.contains(.status(.bad, WakeSettingsText.problem(.noNameWord, preferredLanguages: ["pt-BR"]))))

        // Duplicate draft resolves automatically when the conflicting row is removed.
        await bench.take("wake.phrase:1\tOi Versailles")
        #expect(await bench.settings.lines.contains(.status(.bad, WakeSettingsText.problem(.duplicate, preferredLanguages: ["pt-BR"]))))
        await bench.take("wake.phrase.remove:2\t")
        #expect(WakeSettings.load(from: bench.defaults, preferredLanguages: ["pt-BR"]).phrases == ["Oi Versailles"])
        #expect(await !bench.settings.lines.contains(.status(.bad, WakeSettingsText.problem(.duplicate, preferredLanguages: ["pt-BR"]))))

        // Add button disables at maximumPhrases, restore brings back the suggested list, and closing drops unsaved drafts.
        for number in 2...WakeSettings.maximumPhrases {
            await bench.take("wake.phrase.add\t")
            let ids = await bench.settings.lines.compactMap { $0.id?.hasPrefix("wake.phrase:") == true ? $0.id : nil }
            let newest = try #require(ids.last)
            await bench.take("\(newest)\tChamada\(number)")
        }
        #expect(WakeSettings.load(from: bench.defaults, preferredLanguages: ["pt-BR"]).phrases.count == WakeSettings.maximumPhrases)
        #expect(await bench.settings.lines.contains(.button("wake.phrase.add", "Adicionar frase", .add, enabled: false)))

        await bench.take("wake.phrase.restore\t")
        #expect(WakeSettings.load(from: bench.defaults, preferredLanguages: ["pt-BR"]).phrases == ["Versailles", "Oi Versailles"])
        #expect(await bench.settings.lines.contains(.button("wake.phrase.add", "Adicionar frase", .add, enabled: true)))

        await bench.take("wake.phrase.add\t", "window.closed\t")
        #expect(await bench.settings.lines.filter { $0.id?.hasPrefix("wake.phrase:") == true }.count == 2)
    }

    @Test func onlyWhatTheSessionIsBuiltWithBuildsItAgain() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("followUp.enabled\t0", "followUp.seconds\t120", "sound.lowers\t0", "replies.silent\t0")
        #expect(bench.asked.take() == ["silent false"])
        await bench.take("speech.language\tenglish", "words\tFulana")
        #expect(bench.asked.take() == ["session", "session"])
    }
}

/// With Ctrl+Shift, which writes nothing on any keyboard.
@Suite struct WindowsShortcutSettingsTests {
    /// Windows, where other programs have the `taken` ones.
    private static func bench(saved: String? = nil, taken: Set<String> = []) throws -> (Bench, Asked) {
        let asked = Asked(), bench = try Bench {
            $0.setShortcut = { shortcut, name in
                asked.note("\(shortcut.text) \(name)")
                return !taken.contains(shortcut.text)
            }
        }
        if let saved { bench.defaults.set(saved, forKey: WindowsShortcut.defaultsKey) }
        return (bench, asked)
    }

    private static func page(_ bench: Bench) async -> (keys: [String]?, problem: String?, canRestore: Bool) {
        let lines = await bench.settings.lines, first = lines.firstIndex { if case .page(.shortcut, _, _) = $0 { true } else { false } }!
        let page = lines[first...].dropFirst().prefix { if case .page = $0 { false } else { true } }
        return (page.lazy.compactMap { if case let .keys(names) = $0 { names } else { nil } }.first,
                page.lazy.compactMap { if case let .status(.bad, why) = $0 { why } else { nil } }.first, page.contains { $0.id == "shortcut.restore" })
    }

    @Test func theAppOpensWithTheSavedOnesInForce() async throws {
        let (bench, asked) = try Self.bench(saved: "6,\(Here.keyF9)")
        defer { bench.end() }
        PillThemeSettings(theme: .dark).save(to: bench.defaults)
        await bench.settings.start()
        #expect(asked.take() == ["6,\(Here.keyF9) Ctrl+Shift+F9"] && bench.asked.take() == ["theme dark"])
        #expect(await Self.page(bench) == (["Ctrl", "Shift", "F9"], nil, true))
    }

    @Test func theFactoryOnesAreForWhoRecordedNone() async throws {
        let (bench, asked) = try Self.bench(taken: ["3,32"])
        defer { bench.end() }
        await bench.settings.start()
        #expect(asked.take() == ["3,32 Ctrl+Alt+Espaço", "6,32 Ctrl+Shift+Espaço"])
        #expect(await Self.page(bench) == (["Ctrl", "Shift", "Espaço"], nil, false))
    }

    @Test func aSavedOneThatAnotherProgramTookIsSaidAndKept() async throws {
        let (bench, _) = try Self.bench(saved: "6,\(Here.keyF9)", taken: ["6,\(Here.keyF9)"])
        defer { bench.end() }
        await bench.settings.start()
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], "Outro programa já usa Ctrl+Shift+F9. Tente outra combinação.", true))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == "6,\(Here.keyF9)", "for when that program is gone")
        await bench.take("shortcut.restore\t")
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], nil, false))
    }

    @Test func theOneRecordedIsInForceAndSaved() async throws {
        let (bench, asked) = try Self.bench()
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("shortcut.record\t", "shortcut.record\t6,\(Here.keyF9)")
        #expect(asked.take().last == "6,\(Here.keyF9) Ctrl+Shift+F9")
        #expect(await Self.page(bench) == (["Ctrl", "Shift", "F9"], nil, true))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == "6,\(Here.keyF9)")
        await bench.take("shortcut.record\t3,32")
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], nil, false))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == nil)
    }

    @Test(arguments: [
        ("2,\(Here.keyC)", Here.says("Essa combinação é do Windows ou dos programas. Use duas entre Ctrl, Alt e Shift com outra tecla, ou só uma de F1 a F11.")),
        ("6,\(Here.keyF9)", "Outro programa já usa Ctrl+Shift+F9. Tente outra combinação."),
        ("6,0", "Outro programa já usa essa combinação com Ctrl+Shift. Tente outra."),
    ]) func aRefusedOneChangesNothingAndTheReasonIsThereUntilTheNextAnswer(_ pressed: String, _ why: String) async throws {
        let (bench, _) = try Self.bench(taken: ["6,\(Here.keyF9)"])
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("shortcut.record\t\(pressed)")
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], why, false))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == nil)
        let refused = await bench.settings.lines
        await bench.take("shortcut.record\t")
        #expect(await bench.settings.lines == refused, "with other lines the window makes the page again, and gives up the recording")
        await bench.take("shortcut.record\t5,\(Here.keyF10)")
        #expect(await Self.page(bench) == (["Alt", "Shift", "F10"], nil, true))
    }

    #if os(Windows)
    @Test func aPhysicalModifierChordIsRecordedWithItsSides() async throws {
        let (bench, asked) = try Self.bench()
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("shortcut.record\t", "shortcut.record\t3,0,5")
        #expect(asked.take().last == "3,0,5 Ctrl esquerdo+Alt esquerdo")
        #expect(await Self.page(bench) == (["Ctrl esquerdo", "Alt esquerdo"], nil, true))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == "3,0,5")
    }

    @Test(arguments: [
        ("3,0,9", "Ctrl esquerdo+Alt direito é o AltGr do seu teclado e serve para escrever caracteres. Ele não pode abrir o Versailles."),
        ("6,0,17", "Ctrl esquerdo+Shift esquerdo também troca o idioma do teclado no Windows. Para não abrir o app sem querer, escolha outra combinação."),
    ]) func aPhysicalChordThatWouldTypeOrChangeLanguageIsRefused(_ pressed: String, _ why: String) async throws {
        let (bench, _) = try Self.bench()
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("shortcut.record\t\(pressed)")
        #expect(await Self.page(bench) == (["Ctrl", "Alt", "Espaço"], why, false))
        #expect(bench.defaults.string(forKey: WindowsShortcut.defaultsKey) == nil)
    }
    #endif

    @Test func withoutAnyThePageSaysSo() async throws {
        let (bench, _) = try Self.bench(taken: ["3,32", "6,32"])
        defer { bench.end() }
        await bench.settings.start()
        #expect(await Self.page(bench) == (nil, nil, false))
        #expect(await bench.settings.lines.contains(.row("Nenhum", "Outros programas já usam os de fábrica. Grave um seu.")))
        await bench.take("shortcut.record\t6,\(Here.keyF9)", "shortcut.restore\t")
        #expect(await Self.page(bench) == (["Ctrl", "Shift", "F9"], "Outro programa já usa Ctrl+Alt+Espaço. Tente outra combinação.", true), "the recorded one stays")
    }
}

/// Provedores: three groups (Decision, Text, Voice), reserves, status, model search, and never deleting another provider.
@Suite struct WindowsProviderSettingsTests {
    private static func providerLines(_ bench: Bench) async -> [SettingsLine] {
        let lines = await bench.settings.lines
        guard let first = lines.firstIndex(where: { if case .page(.providers, _, _) = $0 { true } else { false } }) else { return [] }
        return Array(lines[first...].dropFirst().prefix { if case .page = $0 { false } else { true } })
    }

    private static func keyIsMissing(_ language: String) -> SettingsLine {
        .row(DecisionKeyHelp.text(.key, preferredLanguages: [language], on: .current), on: .bare)
    }
    private static let keyIsMissing = keyIsMissing("pt-BR")

    @Test(arguments: ["pt-BR", "en-US"]) func firstOpenShowsOneGroupAtATimeWithJevAndHaikuReadyAndDecisionWarning(_ language: String) async throws {
        let bench = try Bench(languages: [language])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        let page = await Self.providerLines(bench)
        let pt = language == "pt-BR"
        #expect(page.first == .tabs("provider.tab", value: "decision", [
            .init(value: "decision", title: pt ? "Decisão" : "Decision"), .init(value: "text", title: pt ? "Texto" : "Text"), .init(value: "voice", title: pt ? "Voz" : "Voice"),
        ]))
        let jev = SettingsLine.row("Jev 1.16", pt ? "Principal · jev-1.16.0" : "Primary · jev-1.16.0", on: .line)
        let haiku = SettingsLine.row("Anthropic", pt ? "Principal · claude-haiku-5-5" : "Primary · claude-haiku-5-5", on: .line)
        #expect(page.contains(jev) && !page.contains(haiku) && page.contains(Self.keyIsMissing(language)))
        // Decision missing notice uses plain words and offers key links for all four decision services.
        let encoded = SettingsLine.encode(page)
        #expect(encoded.contains(pt ? Here.notes.portuguese : Here.notes.english))
        for source in ["jev", "gemini-decision", "opencode-decision", "quebragalho-decision"] {
            #expect(page.contains { $0.id == "provider.keyPage:\(source)" })
        }
        // The text alone is not enough: that tab says so, and leads to the other.
        await bench.take("provider.tab\ttext")
        let texts = await Self.providerLines(bench)
        #expect(texts.contains(haiku) && !texts.contains(jev) && texts.contains { $0.id == "provider.decisions" } && !texts.contains { $0.id == "provider.localOnly" })
        await bench.take("provider.decisions\t")
        #expect(await Self.providerLines(bench) == page)
        // Nothing was written to disk before the person saves anything.
        #expect(try bench.store.loadIfPresent() == nil)
    }

    /// The most urgent fix: saving one provider must never delete another provider.
    @Test func savingOneProviderNeverDeletesAnother() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-key-exemplo-1234"), for: SecretRef(name: "provider.jev.apiKey"))
        try await secrets.setSecret(Secret("ant-key-exemplo-5678"), for: SecretRef(name: "provider.anthropic.apiKey"))
        let bench = try Bench(saved: [.jev(), .anthropic()], secrets: secrets)
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        // Edit and save Jev only.
        await bench.take("provider.edit:jev\t", "provider.edit.model\tjev-1.16.1", "provider.edit.save\t")
        let afterJev = try bench.store.load().providers
        #expect(afterJev.map(\.id.rawValue) == ["jev", "anthropic"])
        #expect(afterJev[0].model == "jev-1.16.1")
        #expect(afterJev[1].model == "claude-haiku-5-5")
        #expect(try await bench.key("provider.jev.apiKey") == "jev-key-exemplo-1234")
        #expect(try await bench.key("provider.anthropic.apiKey") == "ant-key-exemplo-5678")

        // Edit and save Anthropic only, with a new key: Jev stays intact.
        await bench.take("provider.edit:anthropic\t", "provider.edit.key\tant-key-nova-9999", "provider.edit.save\t")
        let afterAnthropic = try bench.store.load().providers
        #expect(afterAnthropic.map(\.id.rawValue) == ["jev", "anthropic"])
        #expect(afterAnthropic[0].model == "jev-1.16.1")
        #expect(try await bench.key("provider.jev.apiKey") == "jev-key-exemplo-1234")
        #expect(try await bench.key("provider.anthropic.apiKey") == "ant-key-nova-9999")
    }

    /// As far as the row went when it was let go, and no further than there are places.
    @Test(arguments: [("-2", ["openai", "anthropic", "ollama"]), ("-9", ["openai", "anthropic", "ollama"]), ("9", ["anthropic", "ollama", "openai"]), ("0", nil), ("", nil)])
    func aDraggedReserveGoesToItsPlace(_ by: String, _ order: [String]?) async throws {
        let before = [ConfiguredProvider.jev(), .anthropic(), .ollama(enabled: true), .openAI()], bench = try Bench(saved: before)
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        func reserves() throws -> [String] { try bench.store.load().groupedForUI()[1].entries.map(\.provider.id.rawValue) }
        let untouched = try reserves()
        await bench.take("provider.move:openai\t\(by)")
        #expect(try reserves() == order ?? untouched)
    }

    /// What was typed for a provider of one tab does not follow the person to another.
    @Test func anotherTabClosesTheEditorAndForgetsTheKey() async throws {
        let bench = try Bench(saved: [.jev(), .anthropic()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.edit:anthropic\t")
        #expect(await Self.providerLines(bench).first { $0.id == "provider.tab" }?.chosen == "text", "the editor is in its own tab")
        await bench.take("provider.edit.key\tnao-salvar-1234", "provider.tab\tdecision", "provider.tab\tnenhuma")
        let page = await bench.settings.provider
        #expect(page.mode == .list && page.tab == .decision)
        #expect(try await bench.key("provider.anthropic.apiKey") == nil)
    }

    @Test func reservesReorderWithTheirHandlesAndKeepKeys() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-key-exemplo-1234"), for: SecretRef(name: "provider.jev.apiKey"))
        let bench = try Bench(saved: [.jev(), .geminiDecision(), .anthropic(), .openAI()], secrets: secrets)
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        // Move Gemini Decision up to primary.
        await bench.take("provider.move:gemini-decision\t-1")
        let reordered = try bench.store.load().groupedForUI()
        #expect(reordered[0].entries.map(\.provider.id.rawValue) == ["gemini-decision", "jev"])
        #expect(reordered[1].entries.map(\.provider.id.rawValue) == ["anthropic", "openai"], "other group untouched")
        #expect(try await bench.key("provider.jev.apiKey") == "jev-key-exemplo-1234")
        let page = await Self.providerLines(bench)
        #expect(page.contains(.row("Gemini Decision 2", "Principal · gemini-decision-2", on: .line)))
        #expect(page.contains(.row("Jev 1.16", "Reserva 1 · jev-1.16.0", on: .line)))

        // Move it back down.
        await bench.take("provider.move:gemini-decision\t1")
        let back = try bench.store.load().groupedForUI()
        #expect(back[0].entries.map(\.provider.id.rawValue) == ["jev", "gemini-decision"])
    }

    @Test func disablingAProviderKeepsItsKey() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("ant-key-exemplo-5678"), for: SecretRef(name: "provider.anthropic.apiKey"))
        let bench = try Bench(saved: [.jev(), .anthropic()], secrets: secrets)
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        await bench.take("provider.edit:anthropic\t", "provider.edit.enabled\t0", "provider.edit.save\t")
        let disabled = try #require(try bench.store.load().providers.first { $0.id.rawValue == "anthropic" })
        #expect(!disabled.enabled)
        #expect(try await bench.key("provider.anthropic.apiKey") == "ant-key-exemplo-5678", "key is never deleted on disable")
        #expect(await Self.providerLines(bench).contains(.status(.plain, "Desativado")))

        await bench.take("provider.edit:anthropic\t", "provider.edit.enabled\t1", "provider.edit.save\t")
        let enabled = try #require(try bench.store.load().providers.first { $0.id.rawValue == "anthropic" })
        #expect(enabled.enabled)
        #expect(try await bench.key("provider.anthropic.apiKey") == "ant-key-exemplo-5678")
    }

    @Test func eachProviderShowsItsHonestConnectionStatus() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("ant-key-exemplo-5678"), for: SecretRef(name: "provider.anthropic.apiKey"))
        let bench = try Bench(saved: [.jev(), .anthropic(), .ollama(enabled: true), .lmStudio(enabled: false)], secrets: secrets) {
            $0.test = { entry in
                entry.id.rawValue == "anthropic"
                    ? ProviderConnectionReport(providerID: entry.id, isSuccess: true, messagePtBR: "Conexão funcionando.")
                    : ProviderConnectionReport(providerID: entry.id, isSuccess: false, failure: .rejectedKey, messagePtBR: "Chave recusada.")
            }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        #expect(await Self.providerLines(bench).contains(.status(.plain, "Falta a chave")), "Jev has no saved key")
        await bench.take("provider.tab\ttext")
        let before = await Self.providerLines(bench)
        #expect(before.contains(.status(.key, "Chave salva")), "Anthropic has a key, not tested yet")
        #expect(before.contains(.status(.plain, "Ainda não testado")), "Ollama has no key and was not tested")
        #expect(before.contains(.status(.plain, "Desativado")), "LM Studio is off")

        // Test Anthropic -> becomes verified and persists to onboarding.json.
        await bench.take("provider.edit:anthropic\t", "provider.edit.test\t")
        await bench.settings.provider.activeTask?.value
        await bench.take("provider.back\t")
        #expect(await Self.providerLines(bench).contains(.status(.ok, "Testado e funcionando")))

        // Test Ollama -> fails and shows failed status.
        await bench.take("provider.edit:ollama\t", "provider.edit.test\t")
        await bench.settings.provider.activeTask?.value
        await bench.take("provider.back\t")
        #expect(await Self.providerLines(bench).contains(.status(.bad, "Falhou no último teste")))
    }

    @Test func modelListingUsesSearchAndPicksModel() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("ant-key-exemplo-5678"), for: SecretRef(name: "provider.anthropic.apiKey"))
        let transport = MockHTTPTransport()
        let modelsURL = URL(string: "https://api.anthropic.com/v1/models?limit=1000")!
        let payload = Data(#"{"data":[{"id":"claude-haiku-5-5"},{"id":"claude-sonnet-5"},{"id":"claude-opus-5"}]}"#.utf8)
        transport.addResponse(HTTPResponse(statusCode: 200, headers: [:], body: payload), for: modelsURL)

        let bench = try Bench(saved: [.jev(), .anthropic()], secrets: secrets, transport: transport)
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        await bench.take("provider.edit:anthropic\t", "provider.edit.models\t")
        await bench.settings.provider.activeTask?.value

        let openLines = await Self.providerLines(bench)
        let search = openLines.first { if case .search("provider.edit.modelSearch", _, _, _, _, _, _) = $0 { true } else { false } }
        guard case let .search(_, value, hint, ofWord, noneWord, _, choices) = search else {
            Issue.record("expected .search control after listing models")
            return
        }
        #expect(value == "claude-haiku-5-5" && hint == "Buscar modelos" && ofWord == "de" && noneWord == "Nenhum modelo encontrado.")
        #expect(choices.map(\.value) == ["claude-haiku-5-5", "claude-opus-5", "claude-sonnet-5"])

        // Selecting a model fills the model field and closes the search.
        await bench.take("provider.edit.modelSearch\tclaude-sonnet-5", "provider.edit.save\t")
        let saved = try #require(try bench.store.load().providers.first { $0.id.rawValue == "anthropic" })
        #expect(saved.model == "claude-sonnet-5")
        #expect(try bench.store.load().providers.count == 2)
    }

    @Test func keyPagesExplainWhereToGetJevAndAnthropicKeys() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        _ = bench.asked.take()

        // Decision warning links.
        await bench.take("provider.keyPage:jev\t", "provider.keyPage:gemini-decision\t")
        #expect(bench.asked.take() == ["url https://console.typesafe.ai/keys", "url https://aistudio.google.com/apikey"])

        // Inside Jev editor.
        await bench.take("provider.edit:jev\t")
        let jevLines = await Self.providerLines(bench)
        #expect(jevLines.contains(.row("Onde pegar a chave", "https://console.typesafe.ai/keys")))
        await bench.take("provider.keyPage:jev\t", "provider.back\t")
        #expect(bench.asked.take() == ["url https://console.typesafe.ai/keys"])

        // Inside Anthropic editor (Haiku 5.5).
        await bench.take("provider.edit:anthropic\t")
        let antLines = await Self.providerLines(bench)
        #expect(antLines.contains(.text("provider.edit.model", value: "claude-haiku-5-5", width: 260, hint: "Nome do modelo")))
        #expect(antLines.contains(.row("Onde pegar a chave", "https://platform.claude.com/settings/keys")))
        await bench.take("provider.keyPage:anthropic\t")
        #expect(bench.asked.take() == ["url https://platform.claude.com/settings/keys"])
    }

    @Test func decisionWarningDisappearsOnceADecisionKeyIsSaved() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await Self.providerLines(bench).contains(Self.keyIsMissing))

        await bench.take("provider.edit:jev\t", "provider.edit.key\tjev-key-exemplo-1234", "provider.edit.save\t")
        #expect(await !Self.providerLines(bench).contains(Self.keyIsMissing))

        // Disabling the only decision provider with a key brings the warning back.
        await bench.take("provider.edit:jev\t", "provider.edit.enabled\t0", "provider.edit.save\t")
        #expect(await Self.providerLines(bench).contains(Self.keyIsMissing))
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func localOnlyIsNotAMissingDecisionAndTheChoiceCanBeTurnedOff(_ language: String) async throws {
        let bench = try Bench(languages: [language], saved: [.jev(), .anthropic()])
        defer { bench.end() }
        let onboarding = await bench.settings.onboardingStore
        try onboarding.save(OnboardingState(
            currentStep: .completed,
            completedSteps: [.welcome, .permissions, .shortcutAndDemo, .completed],
            skippedSteps: [.voice, .providers],
            welcomeAcknowledged: true,
            fastPathOnlyMode: true,
            fastPathOnlyUserChoice: true,
            demoCompleted: true
        ))
        await bench.settings.show(welcome: false)

        let page = await Self.providerLines(bench)
        #expect(!page.contains(Self.keyIsMissing(language)))
        #expect(page.contains(.toggle("provider.localOnly", true, side: .left)))
        let explanation = SettingsLine.encode(page)
        #expect(explanation.contains(language == "pt-BR" ? "Comandos simples" : "Simple commands"))

        await bench.take("provider.localOnly\t0")
        #expect(try LocalOnlyChoice.isOn(in: onboarding) == false)
        #expect(await Self.providerLines(bench).contains(.toggle("provider.localOnly", false, side: .left)))
    }

    @Test func localOnlyChoicePersistsBesideTheProvidersAndADecisionKeyClearsIt() async throws {
        let bench = try Bench(saved: [.jev(), .anthropic()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        let store = await bench.settings.onboardingStore
        #expect(try LocalOnlyChoice.isOn(in: store) == false)

        await bench.take("provider.localOnly\t1")
        #expect(try LocalOnlyChoice.isOn(in: store) == true)
        #expect(try #require(try store.loadIfPresent()).fastPathOnlyMode == true)
        #expect(await Self.providerLines(bench).contains(.toggle("provider.localOnly", true, side: .left)),
                "with no decision key, the person can still turn local mode off")

        // Saving a decision key clears the choice, like the welcome does.
        await bench.take("provider.edit:jev\t", "provider.edit.key\tjev-key-exemplo-1234", "provider.edit.save\t")
        #expect(try LocalOnlyChoice.isOn(in: store) == false)
    }

    /// The app then does only what is local, so the page says so and why, also to who already has a key saved.
    @Test(arguments: ["pt-BR", "en-US"]) func aLocalModeChoiceThatCannotBeReadIsSaidUntilTheGuideIsWalkedAgain(_ language: String) async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-key-exemplo-1234"), for: #require(ConfiguredProvider.jev().secretRef))
        let bench = try Bench(languages: [language], saved: [.jev()], secrets: secrets) {
            $0.isScreenReaderActive = { true } // The window then waits for the person at the end.
        }, broken = Data("{".utf8)
        defer { bench.end() }
        let store = await bench.settings.onboardingStore
        await bench.settings.start()
        await bench.settings.show(welcome: false)
        #expect(await !Self.providerLines(bench).contains { $0.id == "provider.localOnly" }, "nothing to say about a choice that was never made")

        try broken.write(to: store.fileURL)
        await bench.take("window.activated\t", "provider.localOnly\t0")
        let page = await Self.providerLines(bench)
        #expect(page.contains(.toggle("provider.localOnly", true, enabled: false, side: .left)))
        let (why, way) = language == "pt-BR"
            ? ("Não deu para ler a sua escolha de modo local", "Assistente inicial") : ("Your local-mode choice could not be read", "Welcome guide")
        #expect(page.contains { if case let .status(.bad, said) = $0 { said.contains(why) && said.contains(way) } else { false } })
        #expect(await bench.settings.generalPage.contains { if case let .row(title, _, _, _) = $0 { title == way } else { false } }, "the guide has that name")
        #expect(try Data(contentsOf: store.fileURL) == broken, "it is kept until the person chooses again")

        await bench.take("general.welcome\t", "welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.next\t", "welcome.next\t")
        _ = bench.asked.take()
        await bench.take("welcome.skip\t")
        #expect(try LocalOnlyChoice.isOn(in: store) == false)
        #expect(bench.asked.take().contains("session"), "the app reads the choice again")
        await bench.take("welcome.close\t", "window.closed\t") // The guide is there until the window closes.
        await bench.settings.show(welcome: false)
        let after = await Self.providerLines(bench)
        #expect(after.contains(.toggle("provider.localOnly", false, side: .left)))
        #expect(!after.contains { if case let .status(_, said) = $0 { said.contains(why) } else { false } })
    }

    /// Who has no key is told about the key as before.
    @Test func aLocalModeChoiceThatCannotBeReadDoesNotHideTheMissingKey() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        try Data("{".utf8).write(to: await bench.settings.onboardingStore.fileURL)
        await bench.settings.show(welcome: false)
        await bench.take("window.activated\t")
        let page = await Self.providerLines(bench)
        #expect(page.contains(Self.keyIsMissing))
        #expect(page.contains(.toggle("provider.localOnly", true, enabled: false, side: .left)))
    }

    @Test func oneSharedKeyOffersItsOtherUseInTheEditorOfOne() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("oc-key-exemplo-1234"), for: SharedKeyService.openCode.secretRef)
        let bench = try Bench(saved: [.openCode()], secrets: secrets)
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        await bench.take("provider.edit:opencode\t")
        #expect(await Self.providerLines(bench).contains(.button("provider.edit.otherUse", "Usar esta chave também para decidir")))

        await bench.take("provider.edit.otherUse\t")
        let saved = try bench.store.load().providers
        #expect(saved.contains { $0.id.rawValue == "opencode-decision" && $0.enabled })
        #expect(try await bench.key("provider.opencode.apiKey") == "oc-key-exemplo-1234")

        // Both uses saved: the editor says the key is shared.
        await bench.take("provider.edit:opencode\t")
        #expect(await Self.providerLines(bench).contains(.note("A mesma chave também serve para decidir.")))
    }

    @Test func openCodeKeyCanBeTestedBeforeSaving() async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.add\t", "provider.addKind:openCode\t")

        var lines = await Self.providerLines(bench)
        #expect(lines.contains(.button("provider.new.testKey", "Testar chave", enabled: false)))
        #expect(lines.contains(.row("Plano do OpenCode", "O Versailles descobre ao testar ou salvar a chave.")))
        #expect(lines.contains { if case let .row(title, detail, _, _) = $0 { title == "Chave de API" && detail.contains("opencode.ai") } else { false } })

        await bench.take("provider.new.key\topencode-chave-exemplo-1234", "provider.new.testKey\t")
        lines = await Self.providerLines(bench)
        #expect(lines.contains(.button("provider.new.testKey", "Testar chave", enabled: true)))
        #expect(lines.contains { if case .status(.bad, _) = $0 { true } else { false } }, "with no server answering, the failure is said")
        #expect(try bench.store.loadIfPresent() == nil)
    }

    /// A model that cannot serve here is refused before saving, with the reason, and nothing changes.
    @Test func aModelThatDoesNotServeIsRefusedBeforeSaving() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("oc-key-exemplo-1234"), for: SharedKeyService.openCode.secretRef)
        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 200, body: Data(ServiceModelLists.openCode.utf8)),
                              for: try #require(URL(string: "https://opencode.ai/inference/v1/models")))
        let bench = try Bench(saved: [.openCode()], secrets: secrets, transport: transport)
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        await bench.take("provider.edit:opencode\t", "provider.edit.model\tjev-1.16", "provider.edit.save\t")
        #expect(await Self.providerLines(bench).contains(.status(.bad, "O modelo jev-1.16 não funciona no Versailles. Escolha um da lista.")))
        let saved = try #require(try bench.store.load().providers.first { $0.id.rawValue == "opencode" })
        #expect(saved.model == "claude-haiku-5-5")
    }

    @Test func claudeEditorShowsStateModelsAndTestAndTurningOffWithdrawsTheAcceptance() async throws {
        let asked = Asked()
        let bench = try Bench(saved: [.claudeCodeSubscription()]) {
            $0.claudeState = { .notSignedIn }
            $0.acceptsClaudeRisk = { true }
            $0.showClaudeNotice = { asked.note("notice") }
            $0.revokeClaudeRisk = { asked.note("revoke") }
            $0.testClaude = { model in
                asked.note("test \(model)")
                return ClaudeCodeSubscriptionModel.TestResult(isSuccess: true, message: "Conexão funcionando. O Claude respondeu.")
            }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        let entry = try #require(try bench.store.load().providers.first { $0.type == .claudeCodeSubscription })
        await bench.take("provider.edit:\(entry.id.rawValue)\t")
        var lines = await Self.providerLines(bench)
        let notSignedIn = try #require(ClaudeCodeSubscriptionModel.message(for: .notSignedIn, preferredLanguages: ["pt-BR"]))
        #expect(lines.contains(.status(.bad, notSignedIn)))
        #expect(lines.contains(.list("provider.edit.claudeModel", value: entry.model, width: 200,
                                     ClaudeCodeSubscriptionModel.suggestedModels.map { .init(value: $0, title: ClaudeCodeLabels.model($0)) })))
        #expect(lines.contains(.button("provider.edit.claudeNotice", "Ver aviso de novo", .link)))
        #expect(lines.contains(.note("O teste usa o limite do seu plano.")))

        await bench.take("provider.edit.claudeNotice\t")
        #expect(asked.take() == ["notice"])

        await bench.take("provider.edit.testClaude\t")
        #expect(asked.take() == ["test \(entry.model)"])
        lines = await Self.providerLines(bench)
        #expect(lines.contains(.status(.ok, "Conexão funcionando. O Claude respondeu.")))
        #expect(await bench.settings.provider.claudeState == .ready)

        await bench.take("provider.back\t")
        #expect(await Self.providerLines(bench).contains(.status(.ok, "Pronto")))

        // Off and saved: the acceptance is withdrawn with it.
        await bench.take("provider.edit:\(entry.id.rawValue)\t", "provider.edit.enabled\t0", "provider.edit.save\t")
        #expect(asked.take() == ["revoke"])
        let saved = try #require(try bench.store.load().providers.first { $0.type == .claudeCodeSubscription })
        #expect(!saved.enabled)
        #expect(await bench.settings.provider.claudeState == .riskNotAccepted)
    }

    @Test func claudeNewFormShowsStateAndModelsAndRefusingOffStaysOff() async throws {
        let asked = Asked()
        let bench = try Bench(saved: [.jev(), .anthropic()]) {
            $0.claudeState = { .notInstalled }
            $0.acceptsClaudeRisk = { false }
            $0.showClaudeNotice = { asked.note("notice") }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.add\t", "provider.addKind:claudeCode\t")

        var lines = await Self.providerLines(bench)
        let notInstalled = try #require(ClaudeCodeSubscriptionModel.message(for: .notInstalled, preferredLanguages: ["pt-BR"]))
        #expect(lines.contains(.status(.bad, notInstalled)))
        #expect(lines.contains(.button("provider.new.claudeNotice", "Ver aviso", .link)))
        #expect(lines.contains { if case let .list(id, _, _, choices) = $0 { id == "provider.new.claudeModel" && choices.map(\.title) == ["Haiku 5.5", "Sonnet 5.5", "Opus 5.5"] } else { false } })

        await bench.take("provider.new.claudeNotice\t")
        #expect(asked.take() == ["notice"])
        #expect(try bench.store.load().providers.map(\.id.rawValue) == ["jev", "anthropic"])
        lines = await Self.providerLines(bench)
        #expect(!lines.contains { $0.id == "provider.new.key" || $0.id == "provider.new.models" })
    }

    @Test func addingCompatibleSharedKeyAndPresetProvidersPreservesExistingOnes() async throws {
        let bench = try Bench(saved: [.jev(), .anthropic()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        // Add preset into Voice group.
        await bench.take("provider.add\t", "provider.addPreset:openai-stt\t", "provider.back\t")
        #expect(try bench.store.load().providers.map(\.id.rawValue) == ["jev", "anthropic", "openai-stt"])

        // Add OpenAI-compatible provider into Text group.
        await bench.take("provider.add\t", "provider.addKind:openAI\t",
                         "provider.new.title\tMeu Servidor", "provider.new.address\thttps://meu.exemplo/v1",
                         "provider.new.key\tmeu-segredo-1234", "provider.new.model\tmodelo-x",
                         "provider.new.save\t", "provider.back\t")
        #expect(try bench.store.load().providers.map(\.id.rawValue) == ["jev", "anthropic", "openai-stt", "meu-servidor"])
        #expect(try await bench.key("provider.meu-servidor.apiKey") == "meu-segredo-1234")

        // Add QuebraGalho for both decision and writing with one key.
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t",
                         "provider.new.key\tqg-segredo-5678", "provider.new.save\t")
        let all = try bench.store.load().providers
        #expect(all.contains { $0.id.rawValue == "jev" } && all.contains { $0.id.rawValue == "anthropic" })
        #expect(all.contains { $0.id.rawValue == "quebragalho" } && all.contains { $0.id.rawValue == "quebragalho-decision" })
        #expect(try await bench.key("provider.quebragalho.apiKey") == "qg-segredo-5678")
    }

    private struct FailingSecretStore: SecretStore {
        let code: Int32
        init(code: Int32 = 1) { self.code = code }
        func secret(for ref: SecretRef) async throws -> Secret? { throw VersaillesError.system(operation: "credential.read", code: code) }
        func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw VersaillesError.system(operation: "credential.write", code: code) }
        func removeSecret(for ref: SecretRef) async throws {}
    }

    /// Reads normally until a write; the read that should confirm it fails or returns the old value.
    private final class UnconfirmedSecretStore: SecretStore, @unchecked Sendable {
        let readBack: Secret?
        let failsRead: Bool
        private let lock = NSLock()
        private var values: [String: Secret] = [:]
        private var written = false

        init(readBack: Secret? = nil, failsRead: Bool = true) {
            self.readBack = readBack
            self.failsRead = failsRead
        }

        func secret(for ref: SecretRef) async throws -> Secret? {
            try lock.withLock {
                if written {
                    if failsRead { throw VersaillesError.system(operation: "credential.read", code: 1312) }
                    return readBack
                }
                return values[ref.name]
            }
        }

        func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
            lock.withLock {
                values[ref.name] = secret
                written = true
            }
        }
        func removeSecret(for ref: SecretRef) async throws {
            _ = lock.withLock { values.removeValue(forKey: ref.name) }
        }
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func anUnconfirmedKeyKeepsLocalOnlyAndDoesNotAnnounceSuccess(_ language: String) async throws {
        let before = [ConfiguredProvider.jev(), .anthropic()]
        let bench = try Bench(languages: [language], saved: before, secrets: UnconfirmedSecretStore())
        defer { bench.end() }
        let onboarding = await bench.settings.onboardingStore
        try onboarding.save(OnboardingState(
            currentStep: .completed,
            completedSteps: [.welcome, .permissions, .shortcutAndDemo, .completed],
            skippedSteps: [.voice, .providers],
            welcomeAcknowledged: true,
            fastPathOnlyMode: true,
            fastPathOnlyUserChoice: true,
            demoCompleted: true
        ))
        await bench.settings.show(welcome: false)
        await bench.take("provider.edit:jev\t", "provider.edit.key\tchave-nova-1234", "provider.edit.save\t")

        let warning = language == "pt-BR"
            ? Here.says("O Windows não confirmou a chave no Gerenciador de Credenciais. Nada foi alterado; tente salvar de novo.")
            : Here.says("Windows could not confirm the key in Credential Manager. Nothing was changed; try saving again.")
        let success = language == "pt-BR" ? "Configurações do provedor salvas." : "Provider settings saved."
        #expect(try LocalOnlyChoice.isOn(in: onboarding) == true)
        #expect(try bench.store.load().providers == before)
        #expect(await Self.providerLines(bench).contains(.status(.bad, warning)))
        #expect(await !Self.providerLines(bench).contains(.status(.ok, success)))
        #expect(!bench.asked.take().contains("session"))
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func aKeyReadBackWithTheOldValueIsNotConfirmed(_ language: String) async throws {
        let before = [ConfiguredProvider.jev(), .anthropic()]
        let bench = try Bench(languages: [language], saved: before,
                              secrets: UnconfirmedSecretStore(readBack: Secret("chave-antiga-1234"), failsRead: false))
        defer { bench.end() }
        let onboarding = await bench.settings.onboardingStore
        try onboarding.save(OnboardingState(
            currentStep: .completed,
            completedSteps: [.welcome, .permissions, .shortcutAndDemo, .completed],
            skippedSteps: [.voice, .providers],
            welcomeAcknowledged: true,
            fastPathOnlyMode: true,
            fastPathOnlyUserChoice: true,
            demoCompleted: true
        ))
        await bench.settings.show(welcome: false)
        await bench.take("provider.edit:jev\t", "provider.edit.key\tchave-nova-1234", "provider.edit.save\t")

        let warning = language == "pt-BR"
            ? Here.says("O Windows não confirmou a chave no Gerenciador de Credenciais. Nada foi alterado; tente salvar de novo.")
            : Here.says("Windows could not confirm the key in Credential Manager. Nothing was changed; try saving again.")
        let success = language == "pt-BR" ? "Configurações do provedor salvas." : "Provider settings saved."
        #expect(try LocalOnlyChoice.isOn(in: onboarding) == true)
        #expect(try bench.store.load().providers == before)
        #expect(await Self.providerLines(bench).contains(.status(.bad, warning)))
        #expect(await !Self.providerLines(bench).contains(.status(.ok, success)))
        #expect(!bench.asked.take().contains("session"))
    }

    @Test func securityKeyNeverAppearsInLinesFilesOrErrorsAndShortKeyIsRefused() async throws {
        let bench = try Bench(saved: [.jev(), .anthropic()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        // Short key is refused.
        await bench.take("provider.edit:anthropic\t", "provider.edit.key\tcurta", "provider.edit.save\t")
        #expect(await Self.providerLines(bench).contains(.status(.bad, "A chave é curta demais. Confira e tente novamente.")))
        #expect(try await bench.key("provider.anthropic.apiKey") == nil)

        // Valid key is never echoed in SettingsLine, providers.json, or onboarding.json.
        let fakeSecret = "sk-ant-segredo-inventado-987654"
        await bench.take("provider.edit.key\t\(fakeSecret)")
        #expect(await !SettingsLine.encode(bench.settings.lines).contains(fakeSecret))
        await bench.take("provider.edit.save\t")
        #expect(await !SettingsLine.encode(bench.settings.lines).contains(fakeSecret))
        let providersJSON = try String(contentsOf: bench.store.fileURL, encoding: .utf8)
        #expect(!providersJSON.contains(fakeSecret))
        let onboardingURL = await bench.settings.onboardingStore.fileURL
        if let onboardingJSON = try? String(contentsOf: onboardingURL, encoding: .utf8) {
            #expect(!onboardingJSON.contains(fakeSecret))
        }

        // Closing the window discards an unsaved key.
        await bench.take("provider.edit:jev\t", "provider.edit.key\tnao-salvar-1234", "window.closed\t")
        #expect(try await bench.key("provider.jev.apiKey") == nil)
        #expect(await bench.settings.provider.mode == .list)
    }

    @Test func aKeyThatWindowsDoesNotKeepUndoesTheRest() async throws {
        let before = [ConfiguredProvider.jev(), ConfiguredProvider.anthropic(model: "claude-haiku-5-5")]
        let bench = try Bench(saved: before, secrets: FailingSecretStore())
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.edit:anthropic\t", "provider.edit.model\tclaude-outro",
                         "provider.edit.key\tchave-inventada-1234", "provider.edit.save\t")
        #expect(await Self.providerLines(bench).contains(.status(.bad, Here.says("O Windows não guardou a chave, e nada foi alterado."))))
        #expect(try bench.store.load().providers == before)
        #expect(!bench.asked.take().contains("session"))
    }

    @Test func unreadableVaultReportsCredentialManagerProblemInsteadOfMissingKey() async throws {
        let bench = try Bench(saved: [.jev(), .anthropic()], secrets: FailingSecretStore(code: 1312))
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        let page = await Self.providerLines(bench)
        #expect(!page.contains(Self.keyIsMissing))
        let vault = Here.says("Cofre de chaves do Windows")
        #expect(page.contains { if case .row(vault, _, .attention, _) = $0 { true } else { false } })
        #expect(page.contains(.status(.bad, "Cofre fechado")))
    }

    @Test func whatCannotBeReadIsNotWrittenOver() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let broken = Data("{ \"version\": 1, \"providers\": [ nada".utf8)
        try broken.write(to: bench.store.fileURL)
        await bench.settings.show(welcome: false)
        let page = await Self.providerLines(bench)
        #expect(page.contains { if case let .status(.bad, why) = $0 { why.contains("providers.json") && why.hasPrefix("Não deu para ler") } else { false } })
        await bench.take("provider.edit:jev\t", "provider.edit.enabled\t0", "provider.edit.save\t", "provider.back\t")
        #expect(try Data(contentsOf: bench.store.fileURL) == broken)
    }

    @Test func refusingClaudeRiskSavesNothing() async throws {
        let bench = try Bench(saved: [.jev(), .anthropic()]) { $0.acceptsClaudeRisk = { false } }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.add\t", "provider.addKind:claudeCode\t", "provider.new.save\t")
        #expect(await Self.providerLines(bench).contains(.status(.bad, "Sem aceitar o risco, nada foi salvo.")))
        #expect(try bench.store.load().providers.map(\.id.rawValue) == ["jev", "anthropic"])
    }

    @Test func jevFreeTestIsLocalAndPaidTestIsSeparate() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-key-exemplo-1234"), for: SecretRef(name: "provider.jev.apiKey"))
        let paidCalls = Asked()
        let bench = try Bench(saved: [.jev()], secrets: secrets) {
            $0.testPaid = { entry in
                paidCalls.note(entry.id.rawValue)
                return ProviderConnectionReport(providerID: entry.id, isSuccess: true, messagePtBR: "Chamada real ok",
                                                mayCostMoney: true, performedPaidCall: true)
            }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        await bench.take("provider.edit:jev\t", "provider.edit.test\t")
        #expect(paidCalls.take().isEmpty, "local test never makes a paid call")
        #expect(await Self.providerLines(bench).contains(.status(.ok, "Provedor pronto na verificação local. A API não foi consultada.")))

        await bench.take("provider.edit.paidTest\t")
        await bench.settings.provider.activeTask?.value
        #expect(paidCalls.take() == ["jev"])
        #expect(await Self.providerLines(bench).contains(.status(.ok, "Chamada real ok")))
    }

    /// A provider that answers when told to.
    private final class SlowProvider: Sendable {
        let (asked, ask) = AsyncStream<String>.makeStream()
        let (answers, answer) = AsyncStream<Bool>.makeStream()
        func test(_ entry: ConfiguredProvider) async -> ProviderConnectionReport {
            ask.yield(entry.model)
            var works = false
            for await answer in answers { works = answer; break }
            return ProviderConnectionReport(providerID: entry.id, isSuccess: works, messagePtBR: works ? "Funciona" : "Não funciona")
        }
        func isAsked() async -> String? { for await model in asked { return model }; return nil }
    }

    @Test func theAnswerOfTheTestComesByItselfAndCancelsOnEditOrClose() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("ant-key-exemplo-5678"), for: SecretRef(name: "provider.anthropic.apiKey"))
        let provider = SlowProvider(), shown = Asked()
        let bench = try Bench(saved: [.jev(), .anthropic()], secrets: secrets) {
            $0.test = { await provider.test($0) }
            $0.update = { shown.note($0) }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)

        await bench.take("provider.edit:anthropic\t", "provider.edit.model\tmodelo-x", "provider.edit.test\t")
        #expect(await Self.providerLines(bench).contains(.status(.plain, "Testando…")))
        #expect(await provider.isAsked() == "modelo-x")
        await bench.take("provider.edit.test\t") // ignored while testing
        let task = await bench.settings.provider.activeTask
        provider.answer.yield(false)
        await task?.value
        #expect(shown.take().last?.contains("Não funciona") == true)
        #expect(try bench.store.load().providers.first { $0.id.rawValue == "anthropic" }?.model == "modelo-x")

        // Cancelling on close ignores late answer.
        await bench.take("provider.edit.test\t")
        _ = await provider.isAsked()
        let second = await bench.settings.provider.activeTask
        await bench.take("window.closed\t")
        provider.answer.yield(true)
        await second?.value
        #expect(!shown.take().contains { $0.contains("Funciona") })
        #expect(await bench.settings.provider.activeTask == nil)
    }
}

#if os(Windows)
@Suite struct SessionPartsTests {
    /// Every building of the session reads the provider's key once.
    private actor CountingSecretStore: SecretStore {
        private(set) var reads = 0
        func secret(for ref: SecretRef) async throws -> Secret? { reads += 1; return Secret("chave-inventada") }
        func setSecret(_ secret: Secret, for ref: SecretRef) async throws {}
        func removeSecret(for ref: SecretRef) async throws {}
    }

    @Test func changesInARowBuildTheSessionAgainTogether() async throws {
        let bench = try Bench(saved: [.quebraGalho()]), secrets = CountingSecretStore()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(secrets: secrets, configurationStore: bench.store, voicesFolder: folderWithNoVoices())
        await assembly.start()
        let once = await secrets.reads
        #expect(once > 0)
        for change in (0..<6).map({ _ in assembly.sessionPartsChanged() }) { await change.value }
        // The first may already be at it when the others come.
        #expect(await [2, 3].contains(secrets.reads / once))
        await assembly.sessionPartsChanged().value
        #expect(await [3, 4].contains(secrets.reads / once), "and a later one does it again")
        await assembly.stop()
    }

    /// The shortcut pressed as soon as the app opens: the bar has to open listening, and the session comes meanwhile.
    @Test func aRecognizerIsKnownBeforeTheFirstSession() throws {
        let hears = try Bench(saved: [.openAISpeechToText(enabled: true)]), writes = try Bench(saved: [.quebraGalho()])
        defer { hears.end(); writes.end() }
        #expect(WindowsSessionAssembly(secrets: hears.secrets, configurationStore: hears.store, voicesFolder: folderWithNoVoices()).hearsSpeech)
        let assembly = WindowsSessionAssembly(secrets: writes.secrets, configurationStore: writes.store, voicesFolder: folderWithNoVoices())
        #expect(assembly.hearsSpeech == (assembly.voiceModels.inUse != nil), "a voice downloaded on this computer counts too")
    }

    /// A request typed as soon as the app opens: with two sessions, the voice being pressed is not the one that listens.
    @Test func whoCallsWhileTheSessionIsBuiltWaitsForTheSameOne() async throws {
        let bench = try Bench(saved: [.quebraGalho()]), secrets = CountingSecretStore()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(secrets: secrets, configurationStore: bench.store, voicesFolder: folderWithNoVoices())
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 { group.addTask { await assembly.start() } }
        }
        let together = await secrets.reads
        await assembly.sessionPartsChanged().value
        #expect(await secrets.reads == together * 2, "the three were one building, as this one")
        await assembly.stop()
    }
}
#endif
