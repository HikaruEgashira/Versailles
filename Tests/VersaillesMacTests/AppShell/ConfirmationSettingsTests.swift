import Testing
import VersaillesCore
import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

struct ConfirmationSettingsTests {
    @Test func savesOnlyTheChangedCategory() {
        let store = InMemoryConfirmationPreferencesStore(.init(asksBefore: []))
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        #expect(model.preferences.asksBefore.isEmpty)
        var expected = Set<ConfirmationCategory>()
        for category in ConfirmationCategory.visible {
            model.set(true, for: category)
            if category != .sendOrPublish { expected.insert(category) }
            #expect(store.load().asksBefore == expected)
            #expect(model.preferences == store.load())
            if category == .sendOrPublish { #expect(store.load().asksWithoutShortcut) }
        }
        model.set(false, for: .payOrBuy)
        expected.remove(.payOrBuy)
        #expect(store.load().asksBefore == expected)
    }

    @Test func theFourLinesAreInOrder() {
        let store = InMemoryConfirmationPreferencesStore()
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        #expect(model.lines == ConfirmationCategory.visible.map { .category($0) })
    }

    @Test(arguments: [true, false])
    func turningOffSendClearsBothRules(chosen: Bool) {
        let store = InMemoryConfirmationPreferencesStore(.init(asksBefore: [.payOrBuy], asksWithoutShortcut: chosen))
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        #expect(!model.coversWithoutShortcut && model.preferences.asksWhenSaidWithoutShortcut == chosen)

        // Someone who had "sempre" keeps it until the line is touched.
        store.save(.init(asksBefore: [.sendOrPublish], asksWithoutShortcut: false))
        model.load()
        #expect(model.coversWithoutShortcut && model.preferences.asksWhenSaidWithoutShortcut)

        model.set(false, for: .sendOrPublish)
        #expect(!model.coversWithoutShortcut && !model.preferences.asksWhenSaidWithoutShortcut)
        model.set(true, for: .sendOrPublish)
        #expect(!model.coversWithoutShortcut && model.preferences.asksWithoutShortcut)
        #expect(!store.load().asks(before: .sendOrPublish))
    }

    @Test func reloadsAndRestoresDefaults() {
        let store = InMemoryConfirmationPreferencesStore()
        var model = ConfirmationSettingsModel(store: store)
        model.load()
        store.save(.init(asksBefore: [.deleteRecoverably]))
        model.load()
        #expect(model.preferences.asksBefore == [.deleteRecoverably])
        model.restore()
        #expect(model.preferences == .default)
        #expect(store.load() == .default)
    }
}
