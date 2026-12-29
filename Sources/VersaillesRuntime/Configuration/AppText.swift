import Foundation

/// One sentence in the person's language: Portuguese or Japanese when it is this Mac's first language, English otherwise.
public func appText(_ portuguese: String, _ english: String,
                    preferredLanguages: [String] = Locale.preferredLanguages) -> String {
    (preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false) ? portuguese : JapaneseText.of(english, preferredLanguages: preferredLanguages)
}
