import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// A keyring nobody opened: there may be a key in it.
private struct ClosedKeyring: SecretStore {
    private let problem = LinuxSecretStore.problem("read", refusal: 1, code: 2)
    func secret(for ref: SecretRef) async throws -> Secret? { throw problem }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw problem }
    func removeSecret(for ref: SecretRef) async throws { throw problem }
}

private extension Bench {
    var welcome: OnboardingStateStore { OnboardingStateStore(beside: store) }
    var isLocalOnly: Bool { get throws { try LocalOnlyChoice.isOn(in: welcome) } }
    /// Every text of the window, in the language of the bench.
    var texts: String { get async { await SettingsLine.encode(settings.lines) } }
}

@Suite struct LinuxModelsTests {
    private func assembly(_ bench: Bench) async throws -> WindowsSessionAssembly {
        for key in try bench.store.load().providers.compactMap(\.secretRef) { try await bench.secrets.setSecret(Secret("chave-inventada"), for: key) }
        return WindowsSessionAssembly(secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
    }

    private func models(of assembly: WindowsSessionAssembly) async -> WindowsSessionAssembly.Models {
        let (registry, keyProblem) = await assembly.buildRegistry()
        return await assembly.models(in: registry, keyProblem: keyProblem)
    }

    @Test(arguments: [ConfiguredProvider.jev(), .geminiDecision()]) func eachServiceThatDecidesIsAsked(_ service: ConfiguredProvider) async throws {
        let bench = try Bench(saved: [service, .quebraGalho()])
        defer { bench.end() }
        let assembly = try await assembly(bench), models = await models(of: assembly)
        #expect(models.decision?.id == service.id)
        #expect(models.generators.count == 1)
    }

    /// Without who decides, asking a text model would send the screen out and end in nothing.
    @Test func aTextModelAloneIsNotAskedAndThePersonHearsWhatIsMissing() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        let assembly = try await assembly(bench), models = await self.models(of: assembly)
        #expect(models.decision == nil && models.generators.isEmpty)
        #expect(models.missingDecision == .notConfigured)
        try LocalOnlyChoice.set(true, in: bench.welcome)
        #expect(await self.models(of: assembly).missingDecision == .localMode, "who chose it is missing nothing")
    }

    /// The key may be there: asking for another one would be wrong.
    @Test func aClosedKeyringIsSaidAsItIs() async throws {
        let bench = try Bench(saved: [.quebraGalho(), .jev()])
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(secrets: ClosedKeyring(), transport: MockHTTPTransport(), configurationStore: bench.store)
        #expect(await models(of: assembly).missingDecision == .unreadableKey(.keychainUnavailable(code: 1312)))
    }

    @Test func theWelcomeIsForWhoHasNoServiceAndNeverSaidToDoWithoutOne() async throws {
        let new = try Bench(), ready = try Bench(saved: [.quebraGalho()])
        defer { new.end(); ready.end() }
        #expect(try await assembly(ready).needsWelcome == false)
        let assembly = WindowsSessionAssembly(secrets: new.secrets, configurationStore: new.store)
        #expect(assembly.needsWelcome)
        try LocalOnlyChoice.set(true, in: new.welcome)
        #expect(!assembly.needsWelcome)
    }
}

@Suite struct LinuxLocalOnlySettingsTests {
    @Test func theChoiceIsSavedAndTheSessionIsBuiltAgain() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        for on in [true, false] {
            _ = bench.asked.take()
            await bench.take("provider.localOnly\t\(on ? 1 : 0)")
            #expect(try bench.isLocalOnly == on)
            #expect(await bench.settings.lines.contains(.toggle("provider.localOnly", on, side: .left)))
            #expect(bench.asked.take().contains("session"))
        }
    }
}

@Suite struct LinuxProviderEditorTests {
    private func isEditing(_ bench: Bench) async -> Bool {
        await bench.settings.lines.contains { if case .button("provider.back", _, _, _) = $0 { true } else { false } }
    }

    /// As on the Mac: a window that opens has the first provider that decides open. One already there stays where the person was.
    @Test func aNewWindowOpensOnTheMainProvider() async throws {
        let bench = try Bench(saved: [.jev(), .quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(isNew: true)
        #expect(await isEditing(bench))
        #expect(await bench.settings.lines.contains(.group(try #require(ConfiguredProvider.jev().displayName))))
        await bench.take("provider.back\t")
        await bench.settings.show()
        #expect(await !isEditing(bench))
        #expect(await bench.settings.isOpen)
        await bench.take("window.closed\t")
        #expect(await !bench.settings.isOpen)
        await bench.settings.show(at: "provider.localOnly", isNew: true)
        #expect(await !isEditing(bench), "who comes for one control finds it")
    }

    /// The guide asked for from Settings has its own beginning.
    @Test func theGuideHasTheListAndNotWhatWasBeingChanged() async throws {
        let bench = try Bench(saved: [.jev()])
        defer { bench.end() }
        await bench.settings.show(isNew: true)
        #expect(await isEditing(bench))
        await bench.settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.skip\t")
        #expect(await bench.settings.lines.contains { if case .setup(4, _, _, _, _, _, _) = $0 { true } else { false } })
        #expect(await !isEditing(bench))
    }

    /// What is over the list, and under it, is there while one is changed too.
    @Test(arguments: ["pt-BR", "en-US"]) func theEditorIsWithinTheList(_ language: String) async throws {
        let bench = try Bench(languages: [language], saved: [.jev()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("provider.localOnly\t1")
        let list = await bench.settings.providersPage
        await bench.take("provider.edit:jev\t")
        let editor = await bench.settings.providersPage
        #expect(editor.contains(.toggle("provider.localOnly", true, side: .left)))
        #expect(editor.last == list.last)
    }
}

@Suite struct LinuxKeyringTests {
    @Test func theFileThatCannotBeReadIsNamedAsItIsHere() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try Data("{".utf8).write(to: bench.store.fileURL)
        await bench.settings.show(welcome: false)
        #expect(await bench.texts.contains(bench.store.fileURL.path))
        #expect(try Data(contentsOf: bench.store.fileURL) == Data("{".utf8))
    }

    @Test func aRefusalOfTheKeyringIsKnownByWhatItIs() {
        func problem(_ refusal: Int32) -> SecretAccessProblem? { SecretAccessProblem(error: LinuxSecretStore.problem("read", refusal: refusal, code: 7)) }
        #expect(problem(1) == .keychainUnavailable(code: 1312))
        #expect(problem(2) == .cancelled(code: 1223))
        #expect(problem(0) == .other(code: 7))
    }

    @Test(arguments: ["pt-BR", "en-US"]) func aClosedKeyringIsNotAMissingKeyAndNothingIsLost(_ language: String) async throws {
        let bench = try Bench(languages: [language], saved: [.quebraGalho()], secrets: ClosedKeyring())
        defer { bench.end() }
        let before = try bench.store.load().providers
        let why = SecretAccessProblem.keychainUnavailable(code: 1312).shortLabel(preferredLanguages: [language])
        await bench.settings.show(welcome: false)
        await bench.take("provider.tab\ttext")
        #expect(await bench.settings.lines.contains(.status(.bad, why)))
        let id = ConfiguredProvider.quebraGalho().id.rawValue
        await bench.take("provider.edit:\(id)\t", "provider.edit.key\tchave-inventada-1234", "provider.edit.save\t")
        #expect(try bench.store.load().providers == before)
        #expect(!bench.asked.take().contains("session"))
    }
}
