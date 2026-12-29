import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Opens programs, pages and folders, and brings windows to the front, through the shell: a program opened by another one
/// would stay behind on Wayland.
///
/// `open(application:)` takes the name of a program that is installed and shown to the person, never a command.
public final class LinuxApplicationController: ApplicationController, @unchecked Sendable {
    private let shell: GnomeShell
    private let entries: DesktopEntries
    /// How long a program opened here gets to show its window: the shell tells of it by event, and this is only the ceiling.
    private let windowWait: Duration
    private let isRunning: @Sendable (DesktopEntry) -> Bool

    public convenience init() { self.init(entries: .shared) }
    init(entries: DesktopEntries, shell: GnomeShell = GnomeShell(), windowWait: Duration = .seconds(5),
         isRunning: @escaping @Sendable (DesktopEntry) -> Bool = LinuxApplicationController.isProcessRunning) {
        (self.entries, self.shell, self.windowWait, self.isRunning) = (entries, shell, windowWait, isRunning)
    }

    /// The spoken names that are the same here; the Mac's own apps are known by the names in `otherNames`.
    static let aliases = AppNameMatcher.defaultAliases.filter { !$0.value.hasPrefix("com.apple.") }

    /// Names the grammar gives to every way of asking for something, and what people call the programs of GNOME.
    private static let otherNames: [String: [String]] = [
        "org.gnome.settings": ["System Settings", "Settings", "Ajustes", "Configurações", "Definições", "gnome-control-center"],
        "org.gnome.nautilus": ["Files", "Arquivos", "Ficheiros", "Gerenciador de arquivos", "File manager"],
        "org.gnome.texteditor": ["Text Editor", "Editor de texto", "gedit", "Bloco de notas", "Notepad"],
        // In Portuguese too: a session in English knows them only by the English name, whatever language the person speaks.
        "org.gnome.calculator": ["Calculator", "Calculadora"], "org.gnome.calendar": ["Calendar", "Calendário"],
        "org.gnome.clocks": ["Clocks", "Relógios"], "org.gnome.contacts": ["Contacts", "Contatos"],
        "org.gnome.loupe": ["Image Viewer", "Visualizador de imagens"], "org.gnome.papers": ["Document Viewer", "Visualizador de documentos"],
        "org.gnome.diskutility": ["Disks", "Discos"],
        "org.gnome.ptyxis": ["Terminal"], "org.gnome.console": ["Terminal"], "org.gnome.terminal": ["Terminal"],
        "google-chrome": ["Google Chrome", "Chrome"], "com.google.chrome": ["Google Chrome", "Chrome"],
        "firefox_firefox": ["Firefox"], "firefox": ["Firefox"], "org.mozilla.firefox": ["Firefox"],
        "microsoft-edge": ["Microsoft Edge", "Edge"], "code": ["Visual Studio Code", "VS Code"], "code_code": ["Visual Studio Code", "VS Code"],
        "snap-store_snap-store": ["App Center", "Loja", "Ubuntu Software"],
        "thunderbird_thunderbird": ["Mail", "Correio", "Thunderbird"], "org.mozilla.thunderbird": ["Mail", "Correio", "Thunderbird"],
        "org.gnome.evolution": ["Evolution"], "libreoffice-writer": ["Writer", "Microsoft Word", "Word"],
        "libreoffice-calc": ["Calc", "Microsoft Excel", "Excel"], "libreoffice-impress": ["Impress", "Microsoft PowerPoint", "PowerPoint"],
    ]

    public func installedApplications() -> [InstalledApp] { Self.applications(entries.all) }
    func readAgain() -> [InstalledApp] { Self.applications(entries.readAgain()) }

    static func applications(_ entries: [String: DesktopEntry], languages: [String] = Locale.preferredLanguages) -> [InstalledApp] {
        let shown = entries.filter(\.value.isShown)
        // An installed Word is Word: only without it do the words lead to its likeness.
        let taken = Set(shown.values.flatMap { $0.names.values }.map { $0.lowercased() })
        // Nor is "Text Editor", the kind an installed editor calls itself, a name of it where GNOME's is installed.
        let spoken = taken.union(shown.keys.flatMap { otherNames[$0] ?? [] }.map { $0.lowercased() })
        return shown.map { key, entry in
            let name = entry.name(in: languages)
            let given = (otherNames[key] ?? []).filter { !taken.contains($0.lowercased()) || entry.names.values.contains($0) }
            // Its names in the two languages the assistant hears, and what it calls the kind of program it is.
            func said(_ names: [String: String]) -> [String] { ["", "pt_BR", "pt", "en"].compactMap { names[$0] } }
            let kinds = said(entry.otherNames).filter { kind in
                !spoken.contains(kind.lowercased()) || entry.names.values.contains(kind) || otherNames[key]?.contains(kind) == true
            }
            let others = Set(said(entry.names) + kinds + given + [entry.program].compactMap { $0 }).subtracting([name])
            return InstalledApp(displayName: name, bundleID: entry.identifier, path: entry.path, alternateNames: others.sorted(),
                                writesText: entry.writesText)
        }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// An installed program by its identifier or one of its names, exactly.
    func resolve(_ name: String) -> DesktopEntry? {
        let asked = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !asked.isEmpty else { return nil }
        if let entry = entries.entry(asked), entry.isShown { return entry }
        let apps = installedApplications()
        let found = apps.first { $0.displayName.lowercased() == asked } ?? apps.first { $0.alternateNames.contains { $0.lowercased() == asked } }
        return found.flatMap { entries.entry($0.bundleID) }
    }

    /// The person's folders the grammar opens by name. A step carries the name they are shown by, for the pill reads it.
    static let folders: [(directory: String, name: String, spoken: [String])] = [
        ("DOWNLOAD", appText("pasta Downloads", "Downloads folder"), ["downloads", "download"]),
        ("DOCUMENTS", appText("pasta Documentos", "Documents folder"), ["documentos", "documents"]),
        ("DESKTOP", appText("Área de Trabalho", "Desktop folder"), ["mesa", "area de trabalho", "desktop"]),
        ("PICTURES", appText("pasta Imagens", "Pictures folder"), ["imagens", "fotos", "pictures"]),
        ("MUSIC", appText("pasta Músicas", "Music folder"), ["musicas", "musica", "music"]),
        ("VIDEOS", appText("pasta Vídeos", "Videos folder"), ["videos"]),
    ]
    static let systemFolders = Dictionary(uniqueKeysWithValues: folders.flatMap { folder in folder.spoken.map { ($0, folder.name) } })

    /// Where a folder of the person is: they may be in any language and anywhere (`user-dirs.dirs`).
    static func folder(_ name: String, dirs: String?, home: String) -> String {
        for line in (dirs ?? "").split(whereSeparator: \.isNewline) where line.hasPrefix("XDG_\(name)_DIR=") {
            let path = line.drop { $0 != "\"" }.dropFirst().prefix { $0 != "\"" }.replacingOccurrences(of: "$HOME", with: home)
            if path.hasPrefix("/") { return path }
        }
        return home + "/" + (name == "DOWNLOAD" ? "Downloads" : name.capitalized)
    }

    private struct Program: Encodable, Sendable { var app: String }
    private struct Address: Encodable, Sendable { var address: String; var app: String? }
    private struct Folder: Encodable, Sendable { var folder: String }
    private struct Number: Encodable, Sendable { var id: UInt64 }

    public func open(application: String) async throws -> AppRef {
        if let folder = Self.folders.first(where: { $0.name == application }) {
            let home = NSHomeDirectory()
            let dirs = try? String(contentsOfFile: (ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? home + "/.config") + "/user-dirs.dirs", encoding: .utf8)
            let before = try await shell.state()
            try await shell.call("OpenFolder", Folder(folder: Self.folder(folder.directory, dirs: dirs, home: home)))
            return try await window(besides: before) { KnownApplications.isFileManager($0.appRef.bundleID) }?.appRef
                ?? AppRef(bundleID: nil, name: appText("Arquivos", "Files"), pid: 0)
        }
        guard let entry = resolve(application) else {
            throw VersaillesError.invalidInput("Application is not a plain catalogued name")
        }
        let before = try await shell.state()
        let isWanted: (ShellWindow) -> Bool = { DesktopEntry.identifier(of: $0.app ?? "").lowercased() == entry.identifier.lowercased() }
        let wasRunning = before.windows.contains(where: { $0.isMain && isWanted($0) }) || isRunning(entry)
        try await shell.call("Open", Program(app: entry.id))
        let name = entry.name(in: Locale.preferredLanguages)
        if let window = try await window(besides: before, isWanted) { return window.appRef }
        if wasRunning {
            throw VersaillesError.providerUnavailable(ApplicationOpenFailure.noWindowReason(name))
        }
        return AppRef(bundleID: entry.identifier, name: name, pid: 0)
    }

    /// The executable basename of a desktop entry's `Exec=` line, skipping `env`, variable assignments and shared launchers.
    static func executableName(in command: String?) -> String? {
        guard let command else { return nil }
        var tokens: [String] = []
        var current = "", quote: Character?
        for character in command {
            if let q = quote {
                if character == q { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character.isWhitespace {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token == "env" || token.contains("=") && !token.hasPrefix("/") { index += 1; continue }
            let name = URL(fileURLWithPath: token).lastPathComponent.lowercased()
            let shared: Set<String> = ["sh", "bash", "dash", "flatpak", "snap", "python", "python3", "xdg-open", "gio"]
            return name.isEmpty || shared.contains(name) ? nil : name
        }
        return nil
    }

    /// Whether a process matching `entry`'s executable is already running (for programs without any open window).
    static func isProcessRunning(_ entry: DesktopEntry) -> Bool {
        guard let target = executableName(in: entry.command),
              let names = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return false }
        let short = String(target.prefix(15))
        return names.contains { name in
            guard let pid = Int32(name) else { return false }
            if let path = processExecutablePath(pid: pid),
               URL(fileURLWithPath: path).lastPathComponent.lowercased() == target { return true }
            return processName(pid)?.lowercased() == short
        }
    }

    /// The window of what was just opened: a program takes from tenths to several seconds. A new window comes to the front a
    /// moment after it exists, and is waited for a little; one that stays behind is told as it is.
    private func window(besides before: ShellState, _ isWanted: (ShellWindow) -> Bool) async throws -> ShellWindow? {
        let known = Set(before.windows.map(\.id))
        var cameAt: ContinuousClock.Instant?
        var lastSeen = before.windows.first { $0.isMain && isWanted($0) }
        let found = try await shell.firstState(within: windowWait) { state -> ShellWindow? in
            let windows = state.windows.filter { $0.isMain && isWanted($0) }
            lastSeen = windows.first(where: \.focused) ?? windows.first(where: { !known.contains($0.id) }) ?? windows.first
            if let window = windows.first(where: \.focused) { return window }
            guard let window = windows.first(where: { !known.contains($0.id) }) else { return nil }
            let since = cameAt ?? .now
            cameAt = since
            return since.duration(to: .now) >= .seconds(1) ? window : nil
        }
        let picked = found ?? lastSeen
        if let picked, !known.contains(picked.id) { PlacedWindows.shared.opened(picked.id) }
        return picked
    }

    private static func check(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            throw VersaillesError.invalidInput("URL scheme is not allowed on Linux: \(url.scheme ?? "none")")
        }
    }

    public func open(url: URL) async throws {
        try Self.check(url)
        try await shell.call("OpenAddress", Address(address: url.absoluteString))
    }

    public func open(url: URL, with application: AppRef) async throws {
        try Self.check(url)
        let browser = entries.entry(application.bundleID) ?? resolve(application.name)
        guard let browser, KnownApplications.isBrowser(browser.identifier) else { return try await open(url: url) }
        try await shell.call("OpenAddress", Address(address: url.absoluteString, app: browser.id))
    }

    public func activate(_ app: AppRef) async throws {
        guard let window = try await shell.state().window(of: app.pid) else {
            throw VersaillesError.system(operation: "activateApplication", code: 0)
        }
        try await shell.call("Activate", Number(id: window.id))
        if try await shell.firstState(within: .seconds(1), { $0.front?.pid == app.pid ? true : nil }) == true { return }
        throw VersaillesError.system(operation: "activateApplication.denied", code: 0)
    }

    public func perform(_ command: WindowsCommand, in application: AppRef) async throws {
        try Task.checkCancellation()
        switch command {
        case .closeWindow:
            let state = try await shell.state()
            guard let window = Self.windowToClose(for: application, in: state) else {
                throw VersaillesError.invalidInput("Application has no window: \(application.name)")
            }
            try await shell.call("Close", Number(id: window.id))
        case .quitApp:
            let state = try await shell.state()
            try await Self.closeAllWindows(of: application, in: state, shell: shell)
        default:
            throw VersaillesError.providerUnavailable("No way to \(command.rawValue) here")
        }
    }

    /// Main windows belonging to `application`, including sibling processes sharing the same desktop-file identity.
    static func windows(of application: AppRef, in state: ShellState) -> [ShellWindow] {
        let bundle = application.bundleID.map { DesktopEntry.identifier(of: $0.lowercased()) }
        return state.windows.filter { window in
            guard window.isMain else { return false }
            if window.pid == application.pid { return true }
            guard let bundle else { return false }
            return [window.appRef.bundleID, window.app].compactMap { $0 }.contains {
                DesktopEntry.identifier(of: $0.lowercased()) == bundle
            }
        }
    }

    /// The single window in use for `application` (preferring focused, then normal visible windows).
    static func windowToClose(for application: AppRef, in state: ShellState) -> ShellWindow? {
        let own = windows(of: application, in: state)
        return own.first { $0.focused } ?? own.first { $0.shown && $0.kind == 0 } ?? own.first { $0.shown } ?? own.first
    }

    /// Windows to close when quitting `application`: Files only closes its window in use, and normal windows are preferred
    /// so an open "Save?" modal dialog stays untouched for the person.
    static func windowsToClose(forQuit application: AppRef, in state: ShellState) -> [ShellWindow] {
        if KnownApplications.isFileManager(application.bundleID) {
            return windowToClose(for: application, in: state).map { [$0] } ?? []
        }
        let own = windows(of: application, in: state)
        let normal = own.filter { $0.kind == 0 }
        return normal.isEmpty ? own : normal
    }

    static func closeAllWindows(of application: AppRef, in state: ShellState, shell: GnomeShell) async throws {
        let own = windowsToClose(forQuit: application, in: state)
        guard !own.isEmpty else { throw VersaillesError.invalidInput("Application has no window: \(application.name)") }
        for window in own { try await shell.call("Close", Number(id: window.id)) }
    }

    /// As the close button of each of its windows, so it may still ask about what was not saved.
    ///
    /// Only the program that was asked for, in a process that began with the request: most programs of GNOME have one process for
    /// all their windows, and one that was there without any (Files, a mail program) is not of this request. In doubt it stays open.
    public func quit(_ app: AppRef, launchedSince start: Date) async throws {
        let windows = try await shell.state().windows.filter { $0.isMain && $0.pid == app.pid }
        // After the windows were told: the process they are of is the one looked at here.
        guard let began = processBegan(pid: app.pid), began >= start else {
            throw VersaillesError.invalidInput("Application was running already: \(app.name)")
        }
        let own = windows.filter { app.bundleID != nil && $0.appRef.bundleID?.lowercased() == app.bundleID?.lowercased() }
        guard !own.isEmpty else { throw VersaillesError.invalidInput("Application has no window: \(app.name)") }
        for window in own { try await shell.call("Close", Number(id: window.id)) }
    }

    public func runningApplications() async throws -> [AppRef] {
        var seen: Set<Int32> = []
        return try await shell.state().windows.filter { $0.isMain && seen.insert($0.pid).inserted }.map(\.appRef)
    }

    // MARK: What the planner is told

    /// What the shell last said, for the grammar: it asks several times in a row, without waiting.
    private static let last = LastState()
    private final class LastState: @unchecked Sendable {
        let lock = NSLock()
        var value: (state: ShellState?, at: ContinuousClock.Instant)?
    }

    private static func stateNow() -> ShellState? {
        last.lock.withLock {
            if let value = last.value, value.at.duration(to: .now) < .milliseconds(250) { return value.state }
            let state = GnomeShell().callNow("Windows", as: ShellState.self)
            last.value = (state, .now)
            return state
        }
    }

    /// The identifiers of the programs with a window open; nil when the shell does not answer.
    private static func openNow() -> Set<String>? {
        stateNow().map { Set($0.windows.filter(\.isMain).compactMap { $0.appRef.bundleID }) }
    }

    static func openIdentities() -> Set<String> { openNow() ?? [] }

    @Sendable static func isRunning(bundleID: String) -> Bool? {
        openNow().map { $0.contains { $0.lowercased() == bundleID.lowercased() } }
    }

    @Sendable static func frontBundleID() -> String? { stateNow()?.front?.appRef.bundleID }

    /// The program that opens an https address.
    @Sendable static func defaultBrowser() -> FastPathApplication? { program(for: "x-scheme-handler/https") }
    /// The one that writes an e-mail.
    @Sendable static func defaultMail() -> FastPathApplication? { program(for: "x-scheme-handler/mailto") }

    private static func program(for kind: String) -> FastPathApplication? {
        guard let entry = DesktopEntries.shared.entry(defaultHandler(of: kind)) else { return nil }
        return FastPathApplication(displayName: entry.name(in: Locale.preferredLanguages), bundleID: entry.identifier)
    }
}

extension DesktopEntry {
    /// The program its command runs, a name people also say: `gedit`, `code`.
    var program: String? {
        // Launchers of every program say nothing of this one.
        command?.split(separator: " ").first?.split(separator: "/").last.map(String.init)
            .flatMap { ["env", "sh", "bash", "flatpak", "snap", "python3", "gapplication"].contains($0) ? nil : $0 }
    }
}
