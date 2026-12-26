import SwiftUI
import Testing
import VersaillesCore
import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// The four lines of the page, on Mac, Windows and Linux, and the extra lines for old choices.
struct FourLinesSettingsTests {
    private static let four: [ConfirmationSettingsModel.Line] = [
        .category(.payOrBuy),
        .category(.sendOrPublish),
        .category(.deletePermanently),
        .category(.passwordManagersAndInstallers),
    ]

    private func loaded(_ store: any ConfirmationPreferencesStore) -> ConfirmationSettingsModel {
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        return model
    }

    @Test func someoneNewGetsFourLinesAndTheFourDefaults() {
        let store = InMemoryConfirmationPreferencesStore()
        let model = loaded(store)
        #expect(model.lines == Self.four)
        #expect(model.preferences == .default)
        #expect(model.preferences.asks(before: .payOrBuy))
        #expect(model.preferences.asksWhenSaidWithoutShortcut)
    }

    @Test(arguments: ConfirmationCategory.legacy)
    func aSavedLegacyChoiceKeepsItsLineUntilTurnedOff(legacy: ConfirmationCategory) {
        let store = InMemoryConfirmationPreferencesStore(.init(asksBefore: [legacy]))
        var model = loaded(store)
        #expect(model.lines == Self.four + [.category(legacy)])
        model.set(false, for: legacy)
        #expect(model.lines == Self.four)
        #expect(!store.load().asks(before: legacy))
    }

    @Test func savedPayOrBuyOffIsKeptAndNotMixedWithTheNewDefault() {
        let store = InMemoryConfirmationPreferencesStore(.init(asksBefore: [
            .sendOrPublish, .deletePermanently, .passwordManagersAndInstallers,
        ]))
        var model = loaded(store)
        #expect(model.lines == Self.four)
        #expect(!model.preferences.asks(before: .payOrBuy))
        model.restore()
        #expect(model.preferences == .default)
        #expect(store.load().asks(before: .payOrBuy))
    }

    @Test func savedSendOrPublishMeansAlwaysUntilTheLineIsTouched() {
        let store = InMemoryConfirmationPreferencesStore(.init(asksBefore: [.sendOrPublish], asksWithoutShortcut: false))
        var model = loaded(store)
        #expect(model.coversWithoutShortcut)
        #expect(model.preferences.asksWhenSaidWithoutShortcut)
        model.set(false, for: .sendOrPublish)
        #expect(!model.coversWithoutShortcut)
        #expect(!model.preferences.asksWhenSaidWithoutShortcut)
        model.set(true, for: .sendOrPublish)
        #expect(!model.coversWithoutShortcut && model.preferences.asksWithoutShortcut)
    }

    @Test func restoreTurnsOnTheFourAndHidesEveryLegacyLine() {
        let store = InMemoryConfirmationPreferencesStore(.init(asksBefore: Set(ConfirmationCategory.allCases), asksWithoutShortcut: false))
        var model = loaded(store)
        #expect(model.lines == Self.four + ConfirmationCategory.legacy.map { .category($0) })
        model.restore()
        #expect(store.load() == .default)
        #expect(model.lines == Self.four)
    }
}
