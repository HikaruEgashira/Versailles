import Foundation
import VersaillesCore

/// Which kinds of action ask before running: the model behind the confirmation tab of Ajustes.
///
/// `ConfirmationCategory` itself is declared in `VersaillesCore` (the safety gate classifies steps into it)
/// and is visible here through `import VersaillesCore`.
///
/// The preferences only cover what the person asked for. Blocks, injection signals, untrusted steps, card,
/// CPF and payment data, and steps that text on the screen suggested without the person asking, keep their
/// own rules whatever is chosen here.
public struct ConfirmationPreferences: Codable, Equatable, Sendable {
    public var asksBefore: Set<ConfirmationCategory>
    /// Whether sending and publishing wait when the request was said without the shortcut, which anybody near the Mac can do.
    public var asksWithoutShortcut: Bool

    /// Product decision of 26/12/2026: the four lines of the confirmation tab ask, and sending asks
    /// only when the request was said without the shortcut.
    public static let `default` = ConfirmationPreferences(
        asksBefore: [.payOrBuy, .deletePermanently, .passwordManagersAndInstallers]
    )

    public init(asksBefore: Set<ConfirmationCategory>, asksWithoutShortcut: Bool = true) {
        self.asksBefore = asksBefore
        self.asksWithoutShortcut = asksWithoutShortcut
    }

    /// What counts for a request said without the shortcut, for the gate and in Ajustes. "Enviar ou publicar" asks before every
    /// send: with it on, this one is on too, and what was chosen for it waits.
    public var asksWhenSaidWithoutShortcut: Bool { asksWithoutShortcut || asks(before: .sendOrPublish) }

    public func asks(before category: ConfirmationCategory) -> Bool {
        asksBefore.contains(category)
    }

    private enum CodingKeys: String, CodingKey {
        case asksBefore, asksWithoutShortcut, asksBeforePaying
    }

    /// The default until 26/12/2026. "Restaurar padrão" saved it too, so by itself it is no choice of the person's.
    private static let formerDefault = ConfirmationPreferences(asksBefore: [.deletePermanently, .passwordManagersAndInstallers])

    /// A name this version does not know (written by a newer one) is skipped, not a reason to lose the rest.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = try container.decode([String].self, forKey: .asksBefore)
        let known = Set(names.compactMap(ConfirmationCategory.init(rawValue:)))
        // Names that are all unknown (a typo, a renamed category) are not "ask about nothing";
        // they read as the default. An explicit empty list stays a valid choice.
        self.asksBefore = !names.isEmpty && known.isEmpty ? ConfirmationPreferences.default.asksBefore : known
        // What was saved before this choice existed, or is not understood, asks.
        self.asksWithoutShortcut = (try? container.decodeIfPresent(Bool.self, forKey: .asksWithoutShortcut)) ?? true
        // Since then, whoever turns "Comprar ou pagar" off leaves it said.
        if self == Self.formerDefault, names.count == known.count, !container.contains(.asksBeforePaying) { self = .default }
    }

    /// Encodes the names sorted, so the stored JSON is stable, and the other choices only when they were made.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(asksBefore.map(\.rawValue).sorted(), forKey: .asksBefore)
        if !asksWithoutShortcut { try container.encode(false, forKey: .asksWithoutShortcut) }
        if self == Self.formerDefault { try container.encode(false, forKey: .asksBeforePaying) }
    }
}

/// Where the preferences are kept. The safety gate calls `load()` at every evaluation, so a change in
/// Ajustes applies to the next step without restarting anything.
public protocol ConfirmationPreferencesStore: Sendable {
    func load() -> ConfirmationPreferences
    func save(_ preferences: ConfirmationPreferences)
}

/// Keeps the preferences in `UserDefaults` under ``key``, as JSON (`{"asksBefore":["deletePermanently",…]}`).
/// A missing or unreadable value reads as ``ConfirmationPreferences/default``.
public final class UserDefaultsConfirmationPreferencesStore: ConfirmationPreferencesStore, @unchecked Sendable {
    /// `UserDefaults` key of the confirmation tab.
    public static let key = "confirmationPreferences"

    // UserDefaults is documented as thread-safe; it is held here, never mutated as a reference.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> ConfirmationPreferences {
        guard let data = Self.storedData(defaults.object(forKey: Self.key)),
              let preferences = try? JSONDecoder().decode(ConfirmationPreferences.self, from: data) else {
            return .default
        }
        return preferences
    }

    public func save(_ preferences: ConfirmationPreferences) {
        guard let data = try? JSONEncoder().encode(preferences),
              let json = String(data: data, encoding: .utf8) else { return }
        defaults.set(json, forKey: Self.key)
    }

    /// The value is saved as a JSON string; raw data is accepted too.
    private static func storedData(_ value: Any?) -> Data? {
        if let string = value as? String { return Data(string.utf8) }
        return value as? Data
    }
}

/// Keeps the preferences in memory: for tests and previews.
public final class InMemoryConfirmationPreferencesStore: ConfirmationPreferencesStore, @unchecked Sendable {
    // NSLock rather than `Mutex`: `Synchronization.Mutex` needs macOS 15, and the package targets macOS 14.
    private let lock = NSLock()
    private var current: ConfirmationPreferences

    public init(_ preferences: ConfirmationPreferences = .default) {
        self.current = preferences
    }

    public func load() -> ConfirmationPreferences {
        lock.withLock { current }
    }

    public func save(_ preferences: ConfirmationPreferences) {
        lock.withLock { current = preferences }
    }
}

/// Short texts of the confirmation tab, for the Ajustes screen: a title and a one-line example per category.
public enum ConfirmationPreferencesStrings: Sendable {
    public static func tabTitle(locale: OnboardingLocale) -> String {
        locale == .ptBR ? "Confirmações" : "Confirmations"
    }

    public static func ask(locale: OnboardingLocale) -> String {
        locale == .ptBR ? "Perguntar antes" : "Ask before"
    }

    public static func restore(locale: OnboardingLocale) -> String {
        locale == .ptBR ? "Restaurar padrão" : "Restore defaults"
    }

    /// The switch under the questions: ``StopOnUserInput``.
    public static func stopOnInputTitle(locale: OnboardingLocale) -> String {
        locale == .ptBR ? "Parar quando eu usar o mouse ou o teclado" : "Stop when I use the mouse or keyboard"
    }

    public static func stopOnInputDetail(locale: OnboardingLocale) -> String {
        locale == .ptBR
            ? "Desligado, o pedido continua de onde a tela estiver depois que você usar o mouse ou o teclado. Esc e “Versailles, para” sempre param."
            : "When off, the request goes on from the screen as you left it after using the mouse or the keyboard. Esc and “Versailles, stop” always stop it."
    }

    public static func blockedTitle(locale: OnboardingLocale) -> String {
        locale == .ptBR ? "Sempre bloqueado" : "Always blocked"
    }

    public static func blockedDetails(locale: OnboardingLocale) -> String {
        locale == .ptBR
            ? "Campos de senha, cartão, CPF, dados de pagamento e textos suspeitos de páginas."
            : "Password fields, cards, Brazilian tax IDs (CPF), payment details and suspicious text from web pages."
    }

    public static func blockedFooter(locale: OnboardingLocale) -> String {
        locale == .ptBR ? "Esses bloqueios não podem ser desativados." : "These protections cannot be turned off."
    }

    public static func sectionTitle(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Perguntar antes de"
        case .en: return "Ask before"
        }
    }

    public static func sectionFooter(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR:
            return "Estas escolhas valem para ações que você pediu."
        case .en:
            return "These choices apply to actions you requested."
        }
    }

    /// The small text under "Enviar ou publicar": says which of the two rules is in force.
    public static func sendDetails(asksBeforeEverySend: Bool, locale: OnboardingLocale) -> String {
        switch (asksBeforeEverySend, locale) {
        case (true, .ptBR): return "Pergunta antes de cada envio ou publicação."
        case (true, .en): return "Asks before every send or post."
        case (false, .ptBR): return "Pergunta quando você falar sem o atalho."
        case (false, .en): return "Asks when you speak without the shortcut."
        }
    }

    public static func title(_ category: ConfirmationCategory, locale: OnboardingLocale, on system: HostSystem = .current) -> String {
        let names = SystemNames.on(system)
        switch (category, locale) {
        case (.sendOrPublish, .ptBR): return "Enviar ou publicar"
        case (.sendOrPublish, .en): return "Send or publish"
        case (.payOrBuy, .ptBR): return "Comprar ou pagar"
        case (.payOrBuy, .en): return "Buy or pay"
        case (.deletePermanently, .ptBR): return "Apagar para sempre"
        case (.deletePermanently, .en): return "Delete permanently"
        case (.deleteRecoverably, .ptBR): return "Mover para \(names.theBin)"
        case (.deleteRecoverably, .en): return system == .mac ? "Move to Trash" : "Move to \(names.englishTheBin)"
        case (.closeOrQuit, .ptBR): return "Fechar janela ou sair de app"
        case (.closeOrQuit, .en): return "Close a window or quit an app"
        case (.copyAndPaste, .ptBR): return "Copiar e colar"
        case (.copyAndPaste, .en): return "Copy and paste"
        // A title has one line: on Windows the settings need no second name.
        case (.terminalAndSystemSettings, .ptBR): return "Abrir Terminal ou \(system == .mac ? names.systemSettings : names.settings)"
        case (.terminalAndSystemSettings, .en): return "Open Terminal or \(system == .mac ? names.englishSystemSettings : "Settings")"
        case (.passwordManagersAndInstallers, .ptBR): return "Senhas e instaladores"
        case (.passwordManagersAndInstallers, .en): return "Passwords and installers"
        }
    }

    public static func example(_ category: ConfirmationCategory, locale: OnboardingLocale, on system: HostSystem = .current) -> String {
        let names = SystemNames.on(system)
        // The keys that close a tab and leave an app, and the program that keeps passwords, as each system has them.
        let closeTab = system == .mac ? "Cmd+W" : "Ctrl+W", quit = system == .mac ? "Cmd+Q" : "Alt+F4"
        switch (category, locale) {
        case (.sendOrPublish, .ptBR): return "Mensagens, e-mails e publicações."
        case (.sendOrPublish, .en): return "Messages, e-mails and posts."
        case (.payOrBuy, .ptBR): return "Compras, pagamentos e assinaturas."
        case (.payOrBuy, .en): return "Purchases, payments and subscriptions."
        case (.deletePermanently, .ptBR): return "Apagar sem poder recuperar."
        case (.deletePermanently, .en): return "Delete for good."
        case (.deleteRecoverably, .ptBR): return "Ex.: mandar um arquivo ou um e-mail para \(names.theBin)."
        case (.deleteRecoverably, .en): return "E.g. moving a file or an e-mail to \(names.englishTheBin)."
        case (.closeOrQuit, .ptBR): return "Ex.: fechar uma aba (\(closeTab)) ou sair de um app (\(quit))."
        case (.closeOrQuit, .en): return "E.g. closing a tab (\(closeTab)) or quitting an app (\(quit))."
        case (.copyAndPaste, .ptBR): return "Ex.: copiar um texto e colar numa nota."
        case (.copyAndPaste, .en): return "E.g. copying some text and pasting it into a note."
        case (.terminalAndSystemSettings, .ptBR):
            return "Desligado, só pergunta quando a ideia não veio de você. Ligado, pergunta sempre."
        case (.terminalAndSystemSettings, .en):
            return "Off: asks only when you did not ask for it. On: always asks."
        case (.passwordManagersAndInstallers, .ptBR): return "Gerenciadores de senhas e instalações."
        case (.passwordManagersAndInstallers, .en): return "Password managers and installing apps."
        }
    }
}
