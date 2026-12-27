import Foundation
import Testing
@testable import VersaillesCore
@testable import VersaillesRuntime

/// A page of the settings or a folder of the app's own tables opens with no question, whoever spoke. Any other address asks as before.
@Suite("Opening a known place asks nobody")
struct KnownPlaceTests {
    private struct Apps: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            ["settings", "ajustes do sistema", "system settings"].contains(TextNormalizer.normalize(name))
                ? FastPathApplication(displayName: name, bundleID: "com.example.settings") : nil
        }
    }

    private static let everybody: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]
    private static let maybeNobody: [RequestSpeaker] = [.anyone, .overheard, .loudspeaker]
    private let front = AppRef(bundleID: "com.example.mail", name: "Mail", pid: 41)

    /// What the grammar of the app makes of `text`.
    private func said(_ text: String, on system: HostSystem = .mac) -> [Action] {
        var config = FastPathConfig.default
        config.systemFolders = system == .mac ? FastPathConfig.macSystemFolders(home: FileManager.default.homeDirectoryForCurrentUser) : FastPathConfig.windowsSystemFolders
        let now = Date(timeIntervalSince1970: 0)
        return FastPathEngine(config: config, appResolver: Apps(), system: system).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .wakePhrase),
            sessionOpen: true, snapshot: nil, lastActionLine: nil).actions
    }

    private func runs(
        _ action: Action, _ speaker: RequestSpeaker, origin: ActionOrigin = .fastPath, on system: HostSystem = .mac, choices: ConfirmationPreferences = .default,
        afterReadingTheScreen: Bool = false
    ) async -> Bool {
        let store = InMemoryConfirmationPreferencesStore(choices)
        let snapshot = AccessibilitySnapshot(app: front, windowTitle: "Entrada", elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        var place = StepGateContext(snapshot: snapshot, focusedApp: front, screenTextInPrompt: origin == .planner || afterReadingTheScreen,
                                    userRequestText: "abre", turnID: UUID(), speaker: speaker)
        // The key of "a pasta Downloads" goes to the file manager that the step before it brought to the front.
        if case .press = action { place.frontApplicationWasOpenedByThisRequest = true }
        return await SafetyStepGate(preferencesStore: store, system: system).evaluate(step: ActionStep(id: UUID(), action: action, origin: origin), context: place) == .allow
    }

    @Test("said by anybody, over sound or not", arguments: [
        "abre os ajustes de som", "open Sound settings", "abre os ajustes de privacidade", "abre a pasta Imagens", "abre a pasta Músicas",
        "abre a pasta Filmes", "open the Pictures folder", "abre a pasta downloads", "abre os ajustes do sistema",
    ])
    func opensForAnybody(_ text: String) async {
        let steps = said(text)
        #expect(!steps.isEmpty, "\(text)")
        for step in steps { for speaker in Self.everybody { #expect(await runs(step, speaker), "\(text) \(speaker) \(step)") } }
    }

    @Test("the same on Windows", arguments: ["abre as configurações de som", "open Bluetooth settings", "abre a pasta downloads", "abre a pasta imagens"])
    func onWindows(_ text: String) async {
        let steps = said(text, on: .windows)
        #expect(!steps.isEmpty, "\(text)")
        for step in steps { for speaker in Self.everybody { #expect(await runs(step, speaker, on: .windows), "\(text) \(speaker) \(step)") } }
    }

    @Test func everyAddressOfTheTables() async throws {
        let addresses = FastPathConfig.macSettingsPages.values.map { "x-apple.systempreferences:" + $0 }
            + FastPathConfig.macSystemFolders(home: FileManager.default.homeDirectoryForCurrentUser).values
        for address in Set(addresses) {
            let url = try #require(URL(string: address))
            for speaker in Self.everybody { #expect(await runs(.openURL(url), speaker), "\(address) \(speaker)") }
        }
    }

    /// One more letter is another place.
    @Test("an address that is not of the tables still asks", arguments: [
        "x-apple.systempreferences:com.apple.Sound-Settings.extension?input", "x-apple.systempreferences:com.apple.Sound-Settings.extension#output",
        "x-apple.systempreferences:com.apple.Sound-Settings.extension/", "x-apple.systempreferences:", "x-apple.systempreferences:com.apple.Passwords-Settings.extension",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility", "X-APPLE.systempreferences:com.apple.Sound-Settings.extension",
        "ms-settings:sound", "shell:Downloads", "tel:+5511999999999", "mailto:ana@example.com", "sms:+5511999999999", "shortcuts://run-shortcut?name=Teste",
        "ssh://host.example", "example-app://open", "file:///tmp/", "file:///Users/someoneelse/Pictures/", "HOME/Pictures/Contas/", "HOME/Pictures", "HOME/Documents/", "HOME/",
    ])
    func otherAddresses(_ written: String) async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.absoluteString
        let url = try #require(URL(string: written.replacingOccurrences(of: "HOME/", with: home.hasSuffix("/") ? home : home + "/")))
        for speaker in Self.maybeNobody { #expect(await !runs(.openURL(url), speaker), "\(written) \(speaker)") }
    }

    /// The same address, when it was not the grammar that wrote it.
    @Test(arguments: ["abre os ajustes de som", "abre a pasta Imagens"])
    func fromTheModelOrTheScreen(_ text: String) async throws {
        let step = try #require(said(text).first)
        for origin in [ActionOrigin.planner, .untrusted] {
            for speaker in Self.maybeNobody { #expect(await !runs(step, speaker, origin: origin), "\(text) \(origin) \(speaker)") }
        }
    }

    /// "Terminal e Ajustes do Sistema" counts for each of the pages too, and not for a folder. Only who had turned it on still has
    /// that line, so it is read here from what an older version saved.
    @Test func theLineOfTheSettingsHasTheLastWord() async throws {
        let choices = try saved(#"{"asksBefore":["deletePermanently","passwordManagersAndInstallers","terminalAndSystemSettings"]}"#)
        let page = try #require(said("abre os ajustes de som").first), folder = try #require(said("abre a pasta Imagens").first)
        let onWindows = try #require(said("abre as configurações de som", on: .windows).first)
        for speaker in Self.everybody {
            #expect(await !runs(page, speaker, choices: choices), "\(speaker)")
            #expect(await !runs(onWindows, speaker, on: .windows, choices: choices), "\(speaker)")
            #expect(await runs(folder, speaker, choices: choices), "\(speaker)")
        }
    }

    /// Who never turned it on is not asked, whatever else is on: by default, saved by an older version, or every line there is now.
    @Test("no question without that line", arguments: [
        #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers"]}"#, #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers","payOrBuy"]}"#,
        #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers","payOrBuy","sendOrPublish"]}"#, #"{"asksBefore":[]}"#,
    ])
    func withoutThatLine(_ json: String) async throws {
        let choices = try saved(json)
        for (system, texts) in [(HostSystem.mac, ["abre os ajustes de som", "abre a pasta Imagens"]), (.windows, ["abre as configurações de som", "abre a pasta imagens"])] {
            for text in texts {
                for step in said(text, on: system) { for speaker in Self.everybody { #expect(await runs(step, speaker, on: system, choices: choices), "\(text) \(speaker)") } }
            }
        }
    }

    private func saved(_ json: String) throws -> ConfirmationPreferences { try JSONDecoder().decode(ConfirmationPreferences.self, from: Data(json.utf8)) }

    /// Who spoke is one thing, and a model that has read the screen in this conversation is another: that rule stays as it was.
    @Test func afterAModelReadTheScreen() async throws {
        let page = try #require(said("abre os ajustes de som").first), folder = try #require(said("abre a pasta Imagens").first)
        for speaker in Self.everybody {
            #expect(await !runs(page, speaker, afterReadingTheScreen: true), "\(speaker)")
            #expect(await runs(folder, speaker, afterReadingTheScreen: true), "\(speaker)")
        }
    }
}
