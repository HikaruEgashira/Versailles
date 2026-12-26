import CLinux
import Foundation
import Glibc
import VersaillesCore

/// A program as its desktop file describes it (`org.gnome.Calculator.desktop`).
struct DesktopEntry: Equatable, Sendable {
    var id: String
    /// Every name it gives itself, by language; the empty one is the one for all.
    var names: [String: String]
    var otherNames: [String: String] = [:]
    var command: String?
    var categories: Set<String> = []
    var isShown = true
    var path: String

    /// The identifier the rest of the app knows it by.
    var identifier: String { Self.identifier(of: id) }
    static func identifier(of file: String) -> String { file.hasSuffix(".desktop") ? String(file.dropLast(8)) : file }

    func name(in languages: [String]) -> String {
        for language in languages {
            let own = language.replacingOccurrences(of: "-", with: "_")
            if let name = names[own] ?? names[String(own.prefix { $0 != "_" })] { return name }
            // The name for all is in English.
            if own.hasPrefix("en") { break }
        }
        return names[""] ?? identifier
    }

    /// `pt_BR`, once the C library knows it too.
    private static let sessionLanguage: String? = {
        // Only the words. With the numbers of the person too, Foundation writes a setting of 0.25 as "0,25", which it cannot read back: it then
        // takes the whole file for an empty one, and the next setting saved erases all the others.
        for part in [LC_CTYPE, LC_MESSAGES] { setlocale(part, "") }
        let language = Locale.windowsLanguages[0].replacingOccurrences(of: "-", with: "_")
        return language == "en" ? nil : language
    }()

    /// Nil when the file describes no program.
    init?(id: String, path: String, contents: String, desktop: String = "GNOME") {
        var values: [String: String] = [:], isOurs = false
        for line in contents.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("[") { isOurs = line == "[Desktop Entry]"; continue }
            guard isOurs, !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            values[line[..<equals].trimmingCharacters(in: .whitespaces)] = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        }
        func localized(_ key: String) -> [String: String] {
            Dictionary(values.compactMap { name, value in
                name == key ? ("", value) : name.hasPrefix(key + "[") ? (String(name.dropFirst(key.count + 1).dropLast()), value) : nil
            }, uniquingKeysWith: { first, _ in first })
        }
        guard values["Type"] == "Application", values["Hidden"] != "true", values["Name"] != nil else { return nil }
        (self.id, self.path, names, otherNames) = (id, path, localized("Name"), localized("GenericName"))
        // Ubuntu takes the translations out of the files and into its language packs, where only the language of the session is.
        if let pack = values["X-Ubuntu-Gettext-Domain"], let language = Self.sessionLanguage {
            if let name = translate(pack, names[""]) { names[language] = names[language] ?? name }
            if let name = translate(pack, otherNames[""]) { otherNames[language] = otherNames[language] ?? name }
        }
        command = values["Exec"]
        func list(_ key: String) -> Set<String>? { values[key].map { Set($0.split(separator: ";").map(String.init)) } }
        categories = list("Categories") ?? []
        isShown = values["NoDisplay"] != "true" && list("OnlyShowIn")?.contains(desktop) != false && list("NotShowIn")?.contains(desktop) != true
    }
}

private func translate(_ pack: String, _ words: String?) -> String? {
    guard let words, !words.isEmpty, let found = dgettext(pack, words) else { return nil }
    let translated = String(cString: found)
    return translated == words ? nil : translated
}

/// The programs installed on this computer, from the desktop files of the system, of the person, of the snaps and of Flatpak.
final class DesktopEntries: @unchecked Sendable {
    static let shared = DesktopEntries()

    private let lock = NSLock()
    private var entries: [String: DesktopEntry]?
    private let folders: [String]

    init(folders: [String] = DesktopEntries.folders(ProcessInfo.processInfo.environment)) { self.folders = folders }

    /// The person's own first: a file there takes the place of the one of the system.
    static func folders(_ environment: [String: String]) -> [String] {
        let home = environment["HOME"] ?? NSHomeDirectory()
        let own = environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? home + "/.local/share"
        let shared = (environment["XDG_DATA_DIRS"] ?? "").split(separator: ":").map(String.init)
        return ([own, home + "/.local/share/flatpak/exports/share"] + shared
            + ["/usr/local/share", "/usr/share", "/var/lib/flatpak/exports/share", "/var/lib/snapd/desktop"])
            .map { ($0.hasSuffix("/") ? String($0.dropLast()) : $0) + "/applications" }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// By identifier in lowercase.
    var all: [String: DesktopEntry] { lock.withLock { entries } ?? readAgain() }

    @discardableResult
    func readAgain() -> [String: DesktopEntry] {
        var found: [String: DesktopEntry] = [:]
        for folder in folders {
            guard let files = FileManager.default.enumerator(atPath: folder) else { continue }
            for case let file as String in files where file.hasSuffix(".desktop") {
                let id = file.replacingOccurrences(of: "/", with: "-"), key = DesktopEntry.identifier(of: id).lowercased()
                guard found[key] == nil, let contents = try? String(contentsOfFile: folder + "/" + file, encoding: .utf8),
                      let entry = DesktopEntry(id: id, path: folder + "/" + file, contents: contents) else { continue }
                found[key] = entry
            }
        }
        lock.withLock { entries = found }
        return found
    }

    func entry(_ identifier: String?) -> DesktopEntry? { identifier.flatMap { all[DesktopEntry.identifier(of: $0).lowercased()] } }
}

// MARK: - Processes

func processExecutablePath(pid: Int32) -> String? {
    // Of another person's program only the administrator may read it.
    try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")
}

/// The name the system keeps, up to 15 letters.
func processName(_ pid: Int32) -> String? {
    (try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The box of Flatpak that the control groups of a process put it in. The program in it, and the helper that talks on the bus for it, are in the same one.
func flatpakScope(in cgroup: String) -> String? {
    guard let scope = cgroup.split(whereSeparator: \.isNewline).first?.split(separator: "/").last,
          scope.hasPrefix("app-flatpak-"), scope.hasSuffix(".scope") else { return nil }
    return String(scope)
}

func flatpakScope(of pid: Int32) -> String? { (try? String(contentsOfFile: "/proc/\(pid)/cgroup", encoding: .utf8)).flatMap(flatpakScope(in:)) }

/// The unit that GNOME opens each application in, with all the processes it starts.
func applicationScope(in cgroup: String) -> String? {
    cgroup.split(whereSeparator: \.isNewline).first?.split(separator: "/").last { $0.hasPrefix("app-") }.map(String.init)
}

func applicationScope(of pid: Int32) -> String? { (try? String(contentsOfFile: "/proc/\(pid)/cgroup", encoding: .utf8)).flatMap(applicationScope(in:)) }

/// Whether a program keeps the outer end of a terminal open, as every terminal does whatever it is called.
private func holdsATerminal(_ pid: Int32) -> Bool {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: "/proc/\(pid)/fd")) ?? []
    return files.contains { file in
        (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/fd/\(file)"))?.hasSuffix("/ptmx") == true
    }
}

/// What the system says of a process, from its state on.
private func processFields(_ pid: Int32) -> [Substring]? {
    // "12 (a name) S 7 …": the name may hold anything, so what counts comes after its last bracket.
    guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8), let end = stat.lastIndex(of: ")") else { return nil }
    return stat[stat.index(after: end)...].split(separator: " ")
}

func parentProcess(of pid: Int32) -> Int32? { processFields(pid)?.dropFirst().first.flatMap { Int32($0) } }

/// When a process began, up to a hundredth of a second before it did and never after. Nil when there is none.
func processBegan(pid: Int32) -> Date? {
    // Read first: whatever goes by until the other clock is read makes the process older, not newer.
    let now = Date()
    var boot = timespec()
    guard pid > 0, let fields = processFields(pid), fields.count > 19, let ticks = Double(fields[19]),
          clock_gettime(CLOCK_BOOTTIME, &boot) == 0 else { return nil }
    return processBegan(ticks: ticks, perSecond: Double(sysconf(Int32(_SC_CLK_TCK))), sinceBoot: Double(boot.tv_sec) + Double(boot.tv_nsec) / 1e9, now: now)
}

/// The system counts it from when the computer was turned on.
func processBegan(ticks: Double, perSecond: Double, sinceBoot: Double, now: Date) -> Date { now.addingTimeInterval(ticks / perSecond - sinceBoot) }

/// How a program is named to the rest of the app: its name in the person's language and the identifier of its desktop file.
/// One without a desktop file is known by its executable, as on Windows.
func applicationReference(pid: Int32, desktopFile: String?, wmClass: String? = nil, title: String = "",
                          entries: DesktopEntries = .shared) -> AppRef {
    guard let entry = entries.entry(desktopFile) ?? entries.entry(wmClass) else {
        let path = processExecutablePath(pid: pid)
        let name = path?.split(separator: "/").last.map(String.init) ?? processName(pid) ?? (title.isEmpty ? "pid-\(pid)" : title)
        let isUnknownTerminal = !KnownApplications.isTerminal(path ?? wmClass) && (KnownApplications.isTerminal(wmClass) || holdsATerminal(pid))
        return AppRef(bundleID: path ?? wmClass, name: isUnknownTerminal ? "Terminal" : name, pid: pid)
    }
    var name = entry.name(in: Locale.preferredLanguages)
    // The gate knows the usual terminals by their identifier. One it never heard of says what it is in its own file, and the
    // gate must know that what is typed there is run.
    if entry.categories.contains("TerminalEmulator"), !KnownApplications.isTerminal(entry.identifier) { name = "Terminal" }
    return AppRef(bundleID: entry.identifier, name: name, pid: pid)
}
