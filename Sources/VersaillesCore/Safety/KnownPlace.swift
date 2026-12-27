import Foundation

/// The pages of the system's settings and the folders of the person's that this app opens from tables of its own. Opening one only
/// shows it, so it needs no question whoever spoke. What is changed there has its own rules.
enum KnownPlace {
    /// Whether the local grammar opens it by an address of the tables. The whole address counts: one with anything more, or written
    /// by a model or by the screen, may be of another place.
    static func isOpenedByTheGrammar(_ step: ActionStep) -> Bool {
        guard step.origin == .fastPath, case let .openURL(url) = step.action else { return false }
        return settingsPages.contains(url.absoluteString) || folders.contains(url.absoluteString)
    }

    /// Whether it opens a page of the settings of the system, which on Windows is opened by its name, like an application.
    static func isASettingsPage(_ action: Action, on system: HostSystem) -> Bool {
        switch action {
        case let .openURL(url): settingsPages.contains(url.absoluteString)
        case let .openApplication(name): system == .windows && FastPathConfig.windowsSettingsPage(named: name) != nil
        default: false
        }
    }

    private static let settingsPages = Set(FastPathConfig.macSettingsPages.values.map { FastPathConfig.macSettingsScheme + $0 })
    private static let folders = Set(FastPathConfig.macSystemFolders(home: FileManager.default.homeDirectoryForCurrentUser).values)
}
