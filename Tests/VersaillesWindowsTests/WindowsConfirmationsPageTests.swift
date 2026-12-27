import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
#if canImport(VersaillesLinux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

/// The rule of each line is the Mac's, and its tests run here too (`ConfirmationSettingsTests`): these are of what the page makes of it.
@Suite struct WindowsConfirmationsPageTests {
    private static func line(_ id: String, _ bench: Bench) async -> SettingsLine? { await bench.settings.confirmationsPage.first { $0.id == id } }

    @Test func theFourLinesAreShownInOrderAndSendingAsksWithoutTheShortcutByDefault() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let ids = await bench.settings.confirmationsPage.compactMap(\.id)
        #expect(ids.filter { $0.hasPrefix("confirm.") } == [
            "confirm.restore", "confirm.payOrBuy", "confirm.sendOrPublish",
            "confirm.deletePermanently", "confirm.passwordManagersAndInstallers",
        ])
        #expect(await Self.line("confirm.sendOrPublish", bench) == .toggle("confirm.sendOrPublish", true, word: "Perguntar antes"))
        #expect(await Self.line("confirm.withoutShortcut", bench) == nil)
        #expect(await Self.line("confirm.restore", bench) == .button("confirm.restore", "Restaurar padrão", .plain, enabled: false))
    }

    @Test(arguments: [true, false])
    func turningOffSendClearsBothRules(_ chosen: Bool) async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("confirm.sendOrPublish\t\(chosen ? 1 : 0)")
        let words = OnboardingLocale.ptBR
        #expect(await Self.line("confirm.sendOrPublish", bench) == .toggle("confirm.sendOrPublish", chosen, word: "Perguntar antes"))
        #expect(await bench.settings.confirmationsPage.contains(.row(
            ConfirmationPreferencesStrings.title(.sendOrPublish, locale: words),
            ConfirmationPreferencesStrings.sendDetails(asksBeforeEverySend: false, locale: words))))
        let store = UserDefaultsConfirmationPreferencesStore(defaults: bench.defaults)
        #expect(store.load().asksWhenSaidWithoutShortcut == chosen)
        #expect(!store.load().asks(before: .sendOrPublish))
    }

    @Test func someoneWhoChoseAlwaysKeepsItUntilTheLineIsTouched() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let store = UserDefaultsConfirmationPreferencesStore(defaults: bench.defaults)
        store.save(.init(asksBefore: [.sendOrPublish], asksWithoutShortcut: false))
        let words = OnboardingLocale.ptBR
        #expect(await Self.line("confirm.sendOrPublish", bench) == .toggle("confirm.sendOrPublish", true, word: "Perguntar antes"))
        #expect(await bench.settings.confirmationsPage.contains(.row(
            ConfirmationPreferencesStrings.title(.sendOrPublish, locale: words),
            ConfirmationPreferencesStrings.sendDetails(asksBeforeEverySend: true, locale: words))))
        await bench.take("confirm.sendOrPublish\t0")
        #expect(!store.load().asksWhenSaidWithoutShortcut && !store.load().asks(before: .sendOrPublish))
    }

    @Test(arguments: ConfirmationCategory.legacy)
    func aLegacyChoiceAddsOneLineThatDisappearsWhenTurnedOff(legacy: ConfirmationCategory) async throws {
        let bench = try Bench()
        defer { bench.end() }
        let store = UserDefaultsConfirmationPreferencesStore(defaults: bench.defaults)
        store.save(.init(asksBefore: [legacy]))
        let id = "confirm.\(legacy.rawValue)"
        #expect(await Self.line(id, bench) == .toggle(id, true, word: "Perguntar antes"))
        await bench.take("\(id)\t0")
        #expect(await Self.line(id, bench) == nil)
        #expect(!store.load().asks(before: legacy))
    }

    @Test func thereIsSomethingToRestoreOnlyWhenAChoiceIsNotTheFactoryOne() async throws {
        let bench = try Bench()
        defer { bench.end() }
        func canRestore() async -> Bool { await Self.line("confirm.restore", bench) == .button("confirm.restore", "Restaurar padrão", .plain) }
        #expect(await !canRestore())
        for change in ["confirm.payOrBuy\t0", "confirm.deletePermanently\t0", "confirm.sendOrPublish\t0"] {
            await bench.take(change)
            #expect(await canRestore(), "\(change)")
            await bench.take("confirm.restore")
            #expect(await !canRestore(), "\(change)")
        }
        await bench.take("confirm.payOrBuy\t0", "confirm.payOrBuy\t1")
        #expect(await !canRestore(), "put back by hand")
    }
}
