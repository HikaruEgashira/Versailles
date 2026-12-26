import Foundation
import VersaillesCore
import VersaillesRuntime

/// Confirmations: what it asks before. The lines and what each one saves are the Mac's (`ConfirmationSettingsModel`).
extension WindowsSettings {
    private var confirmations: ConfirmationSettingsModel {
        var model = ConfirmationSettingsModel(store: UserDefaultsConfirmationPreferencesStore(defaults: defaults))
        model.load()
        return model
    }

    func takeConfirmations(_ id: String, _ value: String) -> Taken {
        guard id.hasPrefix("confirm.") else { return .elsewhere }
        var model = confirmations
        switch id {
        case "confirm.restore": model.restore()
        default:
            guard let category = ConfirmationCategory(rawValue: String(id.dropFirst("confirm.".count))) else { return .quiet }
            model.set(value == "1", for: category)
        }
        return .shown
    }

    var confirmationsPage: [SettingsLine] {
        typealias Shared = ConfirmationPreferencesStrings
        let locale = OnboardingLocale.system(preferredLanguages: languages), model = confirmations
        return [
            .page(.confirmations, title: Shared.tabTitle(locale: locale), detail: Shared.sectionFooter(locale: locale)),
            .group(Shared.sectionTitle(locale: locale)),
            .button("confirm.restore", Shared.restore(locale: locale), .plain, enabled: model.preferences != .default),
        ] + model.lines.flatMap { line -> [SettingsLine] in
            guard case let .category(category) = line else { return [] }
            let detail = category == .sendOrPublish
                ? Shared.sendDetails(asksBeforeEverySend: model.coversWithoutShortcut, locale: locale)
                : Shared.example(category, locale: locale)
            let isOn = category == .sendOrPublish
                ? model.preferences.asksWhenSaidWithoutShortcut
                : model.preferences.asks(before: category)
            return [.row(Shared.title(category, locale: locale), detail),
                    .toggle("confirm.\(category.rawValue)", isOn, word: Shared.ask(locale: locale))]
        } + [
            .group(Shared.blockedTitle(locale: locale)),
            .row(Shared.blockedDetails(locale: locale), Shared.blockedFooter(locale: locale)),
        ]
    }
}
