import Foundation

/// Why opening an application failed, and the sentence the person reads about it.
///
/// The executor and the macOS adapter report failures as technical English strings. Those never
/// reach the pill: `userMessage(appName:reason:)` turns the ones about opening an app into a short,
/// clear sentence in the person's language, so a failed "abre o <app>" says what happened.
public enum ApplicationOpenFailure: Sendable {
    public static let notFoundPrefix = "Application not found: "
    public static let unresolvedPrefix = "Application identity is unresolved or ambiguous: "
    public static let launchFailedPrefix = "Failed to open application "
    public static let noWindowPrefix = "Application has no window: "

    public static func notFoundReason(_ name: String) -> String { notFoundPrefix + name }
    public static func unresolvedReason(_ name: String) -> String { unresolvedPrefix + name }
    public static func launchFailedReason(_ name: String, detail: String) -> String {
        "\(launchFailedPrefix)'\(name)': \(detail)"
    }
    public static func noWindowReason(_ name: String) -> String { noWindowPrefix + name }
    /// The application named in a reason of `noWindowReason`, or nil for any other reason.
    public static func noWindowName(in reason: String) -> String? {
        reason.hasPrefix(noWindowPrefix) ? String(reason.dropFirst(noWindowPrefix.count)) : nil
    }

    /// The pill sentence for a failed `.openApplication` step, or nil when `reason` is about something else.
    public static func userMessage(
        appName: String, reason: String, preferredLanguages languages: [String] = Locale.preferredLanguages, on system: HostSystem = .current
    ) -> String? {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if reason.hasPrefix(notFoundPrefix) || reason.hasPrefix(unresolvedPrefix) {
            return name.isEmpty
                ? localizedText("Não achei esse app.", "I couldn't find that app.", languages)
                : localizedText("Não achei o app \(name).", "I couldn't find the app \(name).", languages)
        }
        if reason.hasPrefix(launchFailedPrefix) {
            let os = SystemNames.on(system).system
            return name.isEmpty
                ? localizedText("Achei esse app, mas o \(os) não deixou abrir.", "I found that app, but \(os) didn't let it open.", languages)
                : localizedText("Achei o app \(name), mas o \(os) não deixou abrir.", "I found the app \(name), but \(os) didn't let it open.", languages)
        }
        if reason.hasPrefix(noWindowPrefix) {
            return name.isEmpty
                ? localizedText("O app está aberto, mas não abriu uma janela.", "The app is open, but it didn't open a window.", languages)
                : localizedText("O \(name) está aberto, mas não abriu uma janela.", "\(name) is open, but it didn't open a window.", languages)
        }
        return nil
    }
}
