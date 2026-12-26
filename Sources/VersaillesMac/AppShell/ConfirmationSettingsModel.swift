import VersaillesCore
import VersaillesRuntime

/// The page of the confirmations, on every system: its lines in order, and what each change saves.
struct ConfirmationSettingsModel {
    enum Line: Hashable {
        case category(ConfirmationCategory)
    }

    let store: any ConfirmationPreferencesStore
    private(set) var preferences = ConfirmationPreferences.default

    /// The four lines, followed by the old lines only for those who had turned them on.
    var lines: [Line] {
        ConfirmationCategory.visible.map { .category($0) }
            + ConfirmationCategory.legacy.filter { preferences.asks(before: $0) }.map { .category($0) }
    }

    /// "Enviar ou publicar" asks before every send: "sempre" from before is still in force.
    var coversWithoutShortcut: Bool { preferences.asks(before: .sendOrPublish) }

    mutating func load() {
        preferences = store.load()
    }

    /// Turning "Enviar ou publicar" back on restores only the shortcut question, not "sempre".
    mutating func set(_ enabled: Bool, for category: ConfirmationCategory) {
        if category == .sendOrPublish {
            preferences.asksWithoutShortcut = enabled
            preferences.asksBefore.remove(.sendOrPublish)
        } else if enabled {
            preferences.asksBefore.insert(category)
        } else {
            preferences.asksBefore.remove(category)
        }
        store.save(preferences)
    }

    mutating func restore() {
        preferences = .default
        store.save(preferences)
    }
}
