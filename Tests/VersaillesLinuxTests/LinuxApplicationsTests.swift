import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("Programs installed on Linux")
struct LinuxApplicationsTests {
    /// In a process of its own, for the language of the C library is one for all the tests.
    @Test("Reading the programs in Portuguese leaves the settings readable: a number with a comma lost them all",
          .enabled(if: newlocale(1 << LC_NUMERIC, "pt_BR.UTF-8", nil) != nil, "This computer does not have the Portuguese of Brazil"))
    func settingsAfterThePrograms() async {
        await #expect(processExitsWith: .success) {
            setenv("LC_ALL", "pt_BR.UTF-8", 1)
            let contents = "[Desktop Entry]\nType=Application\nName=Files\nX-Ubuntu-Gettext-Domain=nautilus\n"
            _ = try #require(DesktopEntry(id: "a.desktop", path: "/x", contents: contents))
            #expect(setlocale(LC_MESSAGES, nil).map { String(cString: $0) } == "pt_BR.UTF-8")

            let name = "versailles-test-\(UUID().uuidString)"
            let settings = try #require(UserDefaults(suiteName: name))
            defer { settings.removePersistentDomain(forName: name) }
            settings.set(false, forKey: "conversation")
            settings.set(0.25, forKey: "level")
            settings.synchronize()
            settings.set("later", forKey: "another")
            settings.synchronize()
            #expect(settings.object(forKey: "conversation") as? Bool == false)
            #expect(settings.double(forKey: "level") == 0.25)
            #expect(settings.string(forKey: "another") == "later")
        }
    }

    static let calculator = """
        # a comment
        [Desktop Entry]
        Name=Calculator
        Name[pt_BR]=Calculadora
        Name[pt]=Calculadora de bolso
        GenericName=Adding machine
        Exec=gnome-calculator %U
        Type=Application
        Categories=GNOME;Utility;
        [Desktop Action new]
        Name=New Window
        Exec=gnome-calculator --new-window
        """

    @Test("The name follows the language, and the actions of the file are not the program")
    func names() throws {
        let entry = try #require(DesktopEntry(id: "org.example.Calculator.desktop", path: "/x", contents: Self.calculator))
        #expect(entry.identifier == "org.example.Calculator")
        #expect(entry.name(in: ["pt-BR", "en-US"]) == "Calculadora")
        #expect(entry.name(in: ["pt-PT"]) == "Calculadora de bolso")
        #expect(entry.name(in: ["en-US", "pt-BR"]) == "Calculator")
        #expect(entry.name(in: ["fr-FR"]) == "Calculator")
        #expect(entry.program == "gnome-calculator")
        #expect(entry.isShown)
    }

    @Test("Control-N of a program that is not for documents or messages makes no note")
    func newItems() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-items-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, categories) in [("sums", "Utility;Calculator;"), ("pages", "Utility;TextEditor;"), ("mail", "Network;Email;"), ("days", "GNOME;Calendar;")] {
            try "[Desktop Entry]\nType=Application\nName=\(name)\nCategories=\(categories)\n"
                .write(to: root.appendingPathComponent(name + ".desktop"), atomically: true, encoding: .utf8)
        }
        let probe = LinuxNewItemProbe(entries: DesktopEntries(folders: [root.path]))
        func title(_ name: String) async -> String? {
            await probe.commandNMenuItemTitle(in: AppRef(bundleID: name, name: name, pid: 1), timeout: .milliseconds(50))
        }
        let sums = await title("sums")
        #expect(!ItemApplications.isMade(.note, by: "sums", menuItem: sums))
        #expect(ItemApplications.isMade(.window, by: "sums", menuItem: sums))
        for name in ["pages", "mail", "days", "unknown"] { #expect(await title(name) == nil, "\(name)") }
    }

    @Test("What is hidden, not a program or of another desktop is not offered", arguments: [
        ("Type=Link\nName=A", nil), ("Type=Application\nName=A\nHidden=true", nil), ("Type=Application", nil),
        ("Type=Application\nName=A\nNoDisplay=true", false), ("Type=Application\nName=A\nOnlyShowIn=KDE;", false),
        ("Type=Application\nName=A\nNotShowIn=GNOME;", false), ("Type=Application\nName=A\nOnlyShowIn=Unity;GNOME;", true),
    ] as [(String, Bool?)])
    func shown(contents: String, expected: Bool?) {
        #expect(DesktopEntry(id: "a.desktop", path: "/x", contents: "[Desktop Entry]\n" + contents)?.isShown == expected)
    }

    @Test("The person's own file takes the place of the system's, and folders inside count in the name")
    func folders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-entries-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, _ name: String) throws {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "[Desktop Entry]\nType=Application\nName=\(name)\n".write(to: file, atomically: true, encoding: .utf8)
        }
        try write("own/a.desktop", "Mine")
        try write("system/a.desktop", "Theirs")
        try write("system/kde/b.desktop", "Inside")
        let entries = DesktopEntries(folders: ["own", "system"].map { root.appendingPathComponent($0).path })
        #expect(entries.entry("A.desktop")?.names[""] == "Mine")
        #expect(entries.entry("kde-b")?.names[""] == "Inside")
    }

    @Test("The folders are the ones of the system's rules, the person's first")
    func whereTheyAre() {
        let folders = DesktopEntries.folders(["HOME": "/home/ana", "XDG_DATA_DIRS": "/usr/share/ubuntu:/usr/share/"])
        #expect(folders.first == "/home/ana/.local/share/applications")
        #expect(folders.contains("/usr/share/ubuntu/applications"))
        #expect(folders.filter { $0 == "/usr/share/applications" }.count == 1)
        #expect(folders.contains("/var/lib/snapd/desktop/applications"))
    }

    private func entry(_ id: String, _ contents: String) -> (String, DesktopEntry) {
        (id.lowercased(), DesktopEntry(id: id + ".desktop", path: "/x", contents: "[Desktop Entry]\nType=Application\n" + contents)!)
    }

    @Test("What the grammar calls the programs of the Mac finds the ones of here")
    func otherNames() {
        let apps = LinuxApplicationController.applications(Dictionary(uniqueKeysWithValues: [
            entry("org.gnome.Settings", "Name=Settings"), entry("org.gnome.Nautilus", "Name=Files"), entry("libreoffice-writer", "Name=LibreOffice Writer"),
        ]), languages: ["en"])
        func who(_ name: String) -> String? { apps.first { ([$0.displayName] + $0.alternateNames).contains(name) }?.bundleID }
        #expect(who("System Settings") == "org.gnome.Settings")
        #expect(who("Arquivos") == "org.gnome.Nautilus")
        #expect(who("Word") == "libreoffice-writer")
    }

    @Test("A program is opened by its Portuguese name in a session in English, exactly and with no guess",
          arguments: [("Calculadora", "org.gnome.Calculator", "Calculator"), ("Calendário", "org.gnome.Calendar", "Calendar"),
                      ("Relógios", "org.gnome.clocks", "Clocks"), ("Arquivos", "org.gnome.Nautilus", "Files")])
    func portugueseNamesInEnglish(_ said: String, _ id: String, _ name: String) {
        let apps = LinuxApplicationController.applications([entry(id, "Name=\(name)")].reduce(into: [:]) { $0[$1.0] = $1.1 }, languages: ["en"])
        // A sum "na calculadora", and a step of the model, carry the name that was said: it is taken as it is, unlike in "abre a Calculadora".
        let resolver = InstalledAppResolver(apps: apps, aliases: LinuxApplicationController.aliases)
        #expect(resolver.resolveExact(name: said)?.bundleID == id)
        #expect(resolver.resolveExact(name: name)?.bundleID == id)
    }

    @Test("An installed program keeps its name from its likeness")
    func realOnesFirst() {
        let apps = LinuxApplicationController.applications(Dictionary(uniqueKeysWithValues: [
            entry("word-web", "Name=Word"), entry("libreoffice-writer", "Name=LibreOffice Writer"),
        ]), languages: ["en"])
        #expect(apps.filter { ([$0.displayName] + $0.alternateNames).contains("Word") }.map(\.bundleID) == ["word-web"])
    }

    @Test("The text editor is called by the start of its name, in either language of the session", arguments: [
        (["pt-BR"], "escreve bom dia no editor", "bom dia"), (["en"], "write good morning in the editor", "good morning"),
        (["en"], "escreve bom dia no editor", "bom dia"),
    ])
    func editorByTheStartOfItsName(_ languages: [String], _ text: String, _ words: String) {
        // As Ubuntu ships it: the translations in the file only where it kept them.
        let name = languages == ["en"] ? "Name=Text Editor" : "Name=Text Editor\nName[pt_BR]=Editor de Texto"
        let apps = LinuxApplicationController.applications([entry("org.gnome.TextEditor", name)].reduce(into: [:]) { $0[$1.0] = $1.1 }, languages: languages)
        let catalog = InstalledAppsCatalog(initialApps: apps, aliases: LinuxApplicationController.aliases)
        let place = FastPathEngine(appResolver: catalog, system: .linux).textPlace(in: text)
        #expect(place?.application?.bundleID == "org.gnome.TextEditor" && place?.content == .words(words), "\(text): \(String(describing: place))")
    }

    @Test("The person's folders are where their own file says")
    func personFolders() {
        let dirs = "# x\nXDG_DOWNLOAD_DIR=\"$HOME/Transferências\"\nXDG_MUSIC_DIR=\"/data/music\"\nXDG_VIDEOS_DIR=\"relative\"\n"
        #expect(LinuxApplicationController.folder("DOWNLOAD", dirs: dirs, home: "/home/ana") == "/home/ana/Transferências")
        #expect(LinuxApplicationController.folder("MUSIC", dirs: dirs, home: "/home/ana") == "/data/music")
        #expect(LinuxApplicationController.folder("VIDEOS", dirs: dirs, home: "/home/ana") == "/home/ana/Videos")
        #expect(LinuxApplicationController.folder("DOWNLOAD", dirs: nil, home: "/home/ana") == "/home/ana/Downloads")
    }

    @Test("A folder said by name is a step that may be opened; the applications, which are no folder here, are not",
          arguments: [("abre a pasta downloads", "DOWNLOAD"), ("open the documents folder", "DOCUMENTS"), ("abre a pasta de fotos", "PICTURES"),
                      ("open my documents folder", "DOCUMENTS"), ("abre a pasta minhas fotos", "PICTURES"),
                      ("abre a pasta downloads?", nil), ("open my documents folder?", nil), ("abre a pasta aplicativos", nil)] as [(String, String?)])
    func opensFolders(_ text: String, _ directory: String?) throws {
        var config = FastPathConfig.default
        config.systemFolders = LinuxApplicationController.systemFolders
        let said = Transcript(id: UUID(), text: text, isFinal: true, locale: text.hasPrefix("open") ? "en-US" : "pt-BR", startedAt: .now,
                              updatedAt: .now, providerID: FastPathEngine.typedProviderID)
        let actions = FastPathEngine(config: config).evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).actions
        guard let directory else { return #expect(actions.isEmpty) }
        let name = try #require(LinuxApplicationController.folders.first { $0.directory == directory }).name
        #expect(actions == [.openApplication(name: name)])
        #expect(CatalogAndFolders(catalog: InstalledAppsCatalog(initialApps: [])).resolveExactApplication(named: name)?.bundleID == name)
    }

    @Test("What this system has no hand for goes to the model, as any other request, and is not done nor said to be",
          arguments: ["ativa o modo escuro", "desliga o modo escuro", "aumenta o brilho", "coloca o brilho em 40%", "desliga o wi-fi", "liga o wi-fi",
                      "abre as configurações de som", "abre as configurações do wi-fi", "turn on dark mode", "set the brightness to 40%", "turn off wi-fi",
                      "open sound settings"])
    func goesToTheModel(_ text: String) {
        #expect(steps(of: text).isEmpty)
    }

    @Test("The volume by its number is done here", arguments: ["coloca o volume em 40%", "set the volume to 40%"])
    func volumeByNumber(_ text: String) throws {
        let level = try KeyCombo(key: "volume-40")
        #expect(steps(of: text) == [.press(level)])
    }

    /// With what the app has a control for (`WindowsSessionAssembly.makeRouter`).
    private func steps(of text: String) -> [Action] {
        var config = FastPathConfig.default
        config.systemFolders = LinuxApplicationController.systemFolders
        config.settings = [.volume]
        let said = Transcript(id: UUID(), text: text, isFinal: true, locale: text.contains(/^(turn|set|open)/) ? "en-US" : "pt-BR", startedAt: .now,
                              updatedAt: .now, providerID: FastPathEngine.typedProviderID)
        return FastPathEngine(config: config).evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).actions
    }

    @Test("A terminal nobody heard of is still a terminal for the gate")
    func unknownTerminal() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-terminal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? "[Desktop Entry]\nType=Application\nName=Shiny\nCategories=System;TerminalEmulator;\n"
            .write(to: folder.appendingPathComponent("org.example.shiny.desktop"), atomically: true, encoding: .utf8)
        let app = applicationReference(pid: 1, desktopFile: "org.example.shiny.desktop", entries: DesktopEntries(folders: [folder.path]))
        #expect(app.bundleID == "org.example.shiny")
        #expect(KnownApplications.terminalNames.contains(app.name.lowercased()))
    }

    /// A window may say it is of any program: what runs is what tells.
    @Test("The calculator of GNOME is known by the file that runs", arguments: [
        ("/usr/bin/gnome-calculator", nil, true), ("/snap/gnome-calculator/970/usr/bin/gnome-calculator", nil, true),
        ("/app/bin/gnome-calculator", "app-flatpak-org.gnome.Calculator-4321.scope", true),
        ("/home/ana/bin/gnome-calculator", nil, false), ("/tmp/usr/bin/gnome-calculator", nil, false), ("/usr/bin/python3.14", nil, false),
        ("/snap/other/12/usr/bin/gnome-calculator", nil, false), ("/snap/gnome-calculator/970/home/usr/bin/gnome-calculator", nil, false),
        ("/app/bin/gnome-calculator", nil, false), ("/app/bin/gnome-calculator", "app-flatpak-org.example.Other-4321.scope", false),
        ("/usr/bin/gnome-calculator", "app-flatpak-org.example.Other-4321.scope", false), (nil, nil, false),
    ] as [(String?, String?, Bool)])
    func theCalculator(executable: String?, box: String?, isIt: Bool) {
        #expect(ApplicationDeclaration.isGnomeCalculator(executable: executable, box: box) == isIt)
    }

    @Test("A program that says it is the calculator, and is another, declares nothing")
    func aFalseCalculator() async {
        let app = AppRef(bundleID: "org.gnome.Calculator", name: "Calculadora", pid: ProcessInfo.processInfo.processIdentifier)
        #expect(await ApplicationDeclaration.installed(app) == nil)
    }

    @Test("A program without a desktop file is known by its executable")
    func bareProgram() {
        let own = ProcessInfo.processInfo.processIdentifier
        let app = applicationReference(pid: own, desktopFile: nil, entries: DesktopEntries(folders: []))
        #expect(app.bundleID == processExecutablePath(pid: own))
        #expect(app.pid == own)
        #expect(parentProcess(of: own) == getppid())
    }

    // MARK: An app opened too soon goes

    /// This very process stands for the program: no other is opened.
    private func shell(closes: Bool = true) -> FakeShell {
        let own = ProcessInfo.processInfo.processIdentifier
        func window(_ id: Int, _ pid: Int32, kind: Int = 0) -> String {
            #"{"id":\#(id),"pid":\#(pid),"title":"","kind":\#(kind),"app":null,"wmClass":null,"frame":[0,0,9,9],"focused":false,"x11":false,"shown":true}"#
        }
        let windows = [window(4, own), window(5, getppid()), window(6, own, kind: 6), window(7, own)].joined(separator: ",")
        return FakeShell { method in
            switch method {
            case "Windows": #"{"windows":[\#(windows)],"screens":[],"pointer":[0,0],"overview":false,"asking":false}"#
            case "Close": closes ? "null" : nil
            default: "null"
            }
        }
    }

    private func closed(_ gnome: FakeShell) -> [String] { gnome.everythingAsked.filter { $0.method == "Close" }.map(\.arguments) }

    private var opened: AppRef {
        applicationReference(pid: ProcessInfo.processInfo.processIdentifier, desktopFile: nil, entries: DesktopEntries(folders: []))
    }

    @Test("When a process began is read from the system")
    func whenItBegan() throws {
        let own = try #require(processBegan(pid: ProcessInfo.processInfo.processIdentifier)), first = try #require(processBegan(pid: getppid()))
        #expect(own < Date())
        // The system counts in hundredths, and one may start the other within the same.
        #expect(first <= own.addingTimeInterval(0.02))
        // Never told later than it was, or one that was there before would pass for new.
        #expect(processBegan(ticks: 1_000, perSecond: 100, sinceBoot: 25, now: Date(timeIntervalSince1970: 100)) == Date(timeIntervalSince1970: 85))
        #expect(processBegan(pid: -1) == nil)
        #expect(processBegan(pid: 0) == nil)
    }

    @Test("The app the request opened closes, by each window of its own and no other")
    func anAppOpenedTooSoonCloses() async throws {
        let gnome = shell()
        try await LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way)).quit(opened, launchedSince: .distantPast)
        #expect(closed(gnome) == [#"{"id":4}"#, #"{"id":7}"#])
    }

    @Test("One that was there before, that is gone, that has no window or that is another stays as it is")
    func anyOtherStaysOpen() async {
        let own = opened
        for (app, start) in [(own, Date()), (AppRef(bundleID: own.bundleID, name: own.name, pid: 0), .distantPast), (AppRef(bundleID: own.bundleID, name: own.name, pid: -1), .distantPast),
                             (AppRef(bundleID: "org.example.Other", name: own.name, pid: own.pid), .distantPast), (AppRef(bundleID: nil, name: own.name, pid: own.pid), .distantPast),
                             (AppRef(bundleID: own.bundleID, name: own.name, pid: 1), .distantPast)] {
            let gnome = shell()
            await #expect(throws: VersaillesError.self) {
                try await LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way)).quit(app, launchedSince: start)
            }
            #expect(closed(gnome).isEmpty)
        }
    }

    @Test("What the shell does not close is told as open: an extension from before the update closes nothing")
    func theShellRefuses() async {
        let gnome = shell(closes: false), app = opened
        await #expect(throws: (any Error).self) {
            try await LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way)).quit(app, launchedSince: .distantPast)
        }
    }

    /// A program the shell has no window for, though it is installed: the person is told in one sentence, never given a pid of zero to act on.
    @Test("A program that opens with no window is said, and the shell was asked to open it")
    func aProgramWithNoWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-nowin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "[Desktop Entry]\nType=Application\nName=Somente Bandeja\nExec=true\n"
            .write(to: root.appendingPathComponent("org.example.tray.desktop"), atomically: true, encoding: .utf8)
        // The shell answers every question, and opens: no window ever shows up.
        let gnome = FakeShell { method in
            method == "Windows" ? #"{"windows":[],"screens":[],"pointer":[0,0],"overview":false,"asking":false}"# : "null"
        }
        let entries = DesktopEntries(folders: [root.path])
        let controller = LinuxApplicationController(entries: entries, shell: GnomeShell(bus: gnome.way), windowWait: .milliseconds(30), isRunning: { _ in true })
        await #expect(throws: VersaillesError.providerUnavailable(ApplicationOpenFailure.noWindowReason("Somente Bandeja"))) {
            _ = try await controller.open(application: "Somente Bandeja")
        }
        #expect(gnome.everythingAsked.contains { $0.method == "Open" && $0.arguments.contains("org.example.tray") })
    }

    @Test("A newly launched program that is slow to open returns pid 0 instead of failing with no window")
    func aSlowNewlyLaunchedProgram() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-slow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "[Desktop Entry]\nType=Application\nName=Editor Lento\nExec=editor-lento\n"
            .write(to: root.appendingPathComponent("org.example.slow.desktop"), atomically: true, encoding: .utf8)
        let gnome = FakeShell { method in
            method == "Windows" ? #"{"windows":[],"screens":[],"pointer":[0,0],"overview":false,"asking":false}"# : "null"
        }
        let entries = DesktopEntries(folders: [root.path])
        let controller = LinuxApplicationController(entries: entries, shell: GnomeShell(bus: gnome.way), windowWait: .milliseconds(30), isRunning: { _ in false })
        let opened = try await controller.open(application: "Editor Lento")
        #expect(opened.bundleID == "org.example.slow")
        #expect(opened.pid == 0)
        #expect(LinuxApplicationController.executableName(in: #"env FOO=1 "/usr/bin/libreoffice" --writer %U"#) == "libreoffice")
        #expect(LinuxApplicationController.executableName(in: "flatpak run org.gnome.Calculator") == nil)
    }

    @Test("An existing window that GNOME never focused is still returned instead of failing with no window")
    func anExistingUnfocusedWindowIsReturned() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-unfocused-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "[Desktop Entry]\nType=Application\nName=Janela Atras\nExec=janela-atras\n"
            .write(to: root.appendingPathComponent("org.example.behind.desktop"), atomically: true, encoding: .utf8)
        let window = #"{"id":42,"pid":9001,"title":"Janela","kind":0,"app":"org.example.behind.desktop","wmClass":null,"frame":[0,0,800,600],"focused":false,"x11":false,"shown":true}"#
        let gnome = FakeShell { method in
            method == "Windows" ? #"{"windows":[\#(window)],"screens":[],"pointer":[0,0],"overview":false,"asking":false}"# : "null"
        }
        let entries = DesktopEntries(folders: [root.path])
        let controller = LinuxApplicationController(entries: entries, shell: GnomeShell(bus: gnome.way), windowWait: .milliseconds(30), isRunning: { _ in true })
        let opened = try await controller.open(application: "Janela Atras")
        #expect(opened.pid == 9001)
    }
}
