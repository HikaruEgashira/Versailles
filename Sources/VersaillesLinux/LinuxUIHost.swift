import CLinux
import Foundation
import Glibc
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the app shows, through the extension: the pill, the questions, the answer, the bar and the icon by the clock. And the
/// Settings window, a program of its own (`Resources/linux/settings.js`), there only while it is open.
///
/// The names are the ones of `FromWindows/WindowsOverlay.swift`. Nothing here waits, and what is asked is done
/// in the order it was asked.
public final class LinuxUIHost: @unchecked Sendable {
    private let lock = NSLock()
    private let shell: GnomeShell
    private let shown: Attached
    private var subscriptions: [SessionBus.Subscription] = []
    private var shortcut: Keys?, theme = PillTheme.liquidGlass
    private var settings: LinuxSettingsWindow?
    private var action: (@Sendable (WindowsUIAction) -> Void)?
    /// What was told before there was who hears it.
    private var early: [ShellMessage] = []
    /// What the extension said last. Nil until it says something.
    private var here: Bool?
    private var dark = false
    /// When the last question was asked, in the time of `ShellMessage.at`.
    private var asked: UInt64 = 0
    /// Nobody reads a question sooner, and a click already on its way when it came is no answer: the Mac's own wait
    /// (`NotchOverlay.render`). The extension only offers the buttons after it, and counts it for what is typed (`ShellMessage`).
    static let toBeReadMilliseconds = QuestionOnScreen.toBeReadMilliseconds
    /// What a screen reader is told of what is drawn.
    private let narration: WindowsNarration
    /// Called for everything the person does, out of any actor.
    public var onAction: (@Sendable (WindowsUIAction) -> Void)? {
        get { lock.withLock { action } }
        set {
            let early = lock.withLock {
                action = newValue
                defer { if newValue != nil { self.early = [] } }
                return newValue == nil ? [] : self.early
            }
            for message in early where message.isCurrent() { answer(message) }
        }
    }
    /// The keys of the shortcut as they move, for who holds them to talk (`WindowsHoldToTalk`).
    var onShortcut: (@Sendable (ShortcutPhase, UInt64) -> Void)?
    /// How the field of the bar is, never what is written in it.
    var onInvocationField: (@Sendable (InvocationField) -> Void)?
    /// Nobody is while the screen is locked or the extension is off. Dark and not locked is neither.
    private var isPersonHere: Bool { lock.withLock { here } ?? shell.answersNow() }
    private let telling = NSLock()
    private let languages: [String]
    private var canTalk: (@Sendable () -> Bool)?
    private var catalog: InstalledAppsCatalog?

    /// Says whether the person is there, as it is now: what is said last is always what holds, whoever asks and whenever the news came.
    public func tellPresence() {
        telling.withLock {
            let isDark = lock.withLock { dark }
            act(isPersonHere ? .personReturned : isDark ? .screenDarkened : .personLeft)
        }
    }

    private struct Attached: Encodable, Sendable { var portuguese: Bool, icon: Bool }
    private struct Keys: Encodable, Sendable { var accelerator: String, name: String }
    private struct Pill: Encodable, Sendable { var state: Int, title: String?, detail: String? }
    private struct Notice: Encodable, Sendable { var title: String, text: String }
    private struct Level: Encodable, Sendable { var level: Float }
    private struct Place: Encodable, Sendable { var x: Double, y: Double, width: Double, height: Double, style: Int }
    private struct Move: Encodable, Sendable { var does: Arrow, x: Double?, y: Double? }
    private struct Question: Encodable, Sendable { var id: String, summary: String, seconds: Int }
    private struct MoreTime: Encodable, Sendable { var seconds: Int }
    private struct Hint: Encodable, Sendable { var text: String, isHeard: Bool }
    private struct Words: Encodable, Sendable { var text: String?, complete = false, brief = false }
    private struct Microphone: Encodable, Sendable { var remaining: Int, total: Int, words: String?, reason: String?, ofTheSession: Bool }
    private struct Bar: Encodable, Sendable { var voice: Bool, talk: Bool, hint: String? }
    private struct Offer: Encodable, Sendable {
        struct Program: Encodable, Sendable { var id: String, name: String }
        var turn: Int, at: Int?, size: Int?, apps: [Program]
    }
    private struct Theme: Encodable, Sendable { var theme: String }
    private struct Said: Encodable, Sendable { var `where`: String, text: String }

    /// - Parameter enableShell: with the icon by the clock. Everything else exists either way.
    public convenience init(enableShell: Bool = false, languages: [String] = Locale.preferredLanguages) {
        self.init(enableShell: enableShell, languages: languages, shell: GnomeShell())
    }

    init(enableShell: Bool = false, languages: [String] = Locale.preferredLanguages, shell: GnomeShell) {
        self.shell = shell
        self.languages = languages
        narration = WindowsNarration { shell.send("Say", Said(where: $0.rawValue, text: $1)) }
        // Settings may close while it is being told something: that must not end the app.
        signal(SIGPIPE, SIG_IGN)
        shown = Attached(portuguese: appText("pt", "en", preferredLanguages: languages) == "pt", icon: enableShell)
        subscriptions = [shell.events { [weak self] in self?.heard($0) }]
        attach()
    }

    deinit { stop() }

    private func attach() {
        shell.send("Attach", shown)
        let (keys, theme) = lock.withLock { (shortcut, self.theme) }
        setTheme(theme)
        if let keys { shell.send("Shortcut", keys) }
        LinuxInputDriver.watchAgain()
    }

    private func heard(_ message: ShellMessage) {
        let hasWho = lock.withLock {
            switch message.event {
            case .window, .focus, .input, .takenBack: return false
            case let .presence(absence): (here, dark) = (absence == nil, absence == .dark)
            case .action, .gesture, .mention, .field: break
            }
            if action == nil { early.append(message) }
            return action != nil
        }
        if case let .gesture(gesture) = message.event, let phase = gesture.phase {
            lock.withLock { settings?.shortcut(phase, at: message.at) }
        }
        if case let .presence(absence) = message.event, absence != nil {
            lock.withLock { settings?.resetDrawnKeys() }
        }
        if hasWho { answer(message) }
    }

    private func answer(_ message: ShellMessage) {
        switch message.event {
        // No click answers a question before there was time to read it.
        case .action(.confirmationResolved(_, approved: true)) where message.at < readable: break
        case let .action(action): act(action)
        case let .gesture(gesture):
            if let phase = gesture.phase { act(.shortcut(phase, at: message.at)) }
        case let .presence(absence):
            // The extension took everything away meanwhile.
            if absence == nil { attach() } else { onInvocationField?(.gone) }
            tellPresence()
        case let .mention(turn, text, caret): offerApplications(turn, text, caret)
        case let .field(field): onInvocationField?(field)
        case .window, .focus, .input, .takenBack: break
        }
    }

    /// From when the question on the pill can be answered. Long gone when there is none.
    private var readable: UInt64 { lock.withLock { asked } + UInt64(Self.toBeReadMilliseconds) * 1_000_000 }

    private func act(_ action: WindowsUIAction) { onAction?(action) }

    public var isRunning: Bool { lock.withLock { !subscriptions.isEmpty } }

    public func stop() {
        let (subscriptions, settings) = lock.withLock {
            defer { (self.subscriptions, self.settings) = ([], nil) }
            return (self.subscriptions, self.settings)
        }
        settings?.close()
        // The extension takes everything away as soon as this program leaves.
        withExtendedLifetime(subscriptions) {}
    }

    // MARK: - Overlay

    public func overlayShow(stateCode: Int, title: String? = nil, detail: String? = nil) {
        shell.send("Pill", Pill(state: stateCode, title: title, detail: detail))
        // The question is said when it is drawn, with the words it is drawn with.
        guard stateCode != 4 else { return }
        // What comes after an end is said again, even when it is the same.
        guard stateCode != 0 else { return narration.hide(.pill) }
        let name: String? = switch stateCode {
        case 1: AgentState.listening.dobraTitle
        case 2: AgentState.thinking.dobraTitle
        case 3: AgentState.acting.dobraTitle
        case 5: appText("Falando", "Speaking")
        case 6: AgentState.interrupted.dobraTitle
        case 7: AgentState.error.dobraTitle
        default: nil
        }
        narration.show([detail, title, name].compactMap(\.self).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, on: .pill)
    }

    /// Something short from the app itself, with nothing going on: read once, it leaves by itself. False when the place is taken.
    func overlayNotice(title: String, text: String) -> Bool {
        guard shell.callNow("Notice", Notice(title: title, text: text), as: Bool.self) == true else { return false }
        narration.show("\(title). \(text)", on: .pill)
        return true
    }

    public func setAudioLevel(_ level: Float) { if level.isFinite { shell.send("Level", Level(level: level)) } }

    public func overlayHighlight(x: Double, y: Double, width: Double, height: Double, style: Int) {
        shell.send("Highlight", Place(x: x, y: y, width: width, height: height, style: style))
    }

    public func overlayPointerIntent(x: Double, y: Double) { arrow(.travel, Point(x: x, y: y)) }

    /// What the arrow that shows where it acts does (`cursor.js`).
    enum Arrow: String, Encodable, Sendable { case travel, click, type, leave }

    func arrow(_ does: Arrow, _ point: Point? = nil) { shell.send("Arrow", Move(does: does, x: point?.x, y: point?.y)) }

    /// How long the arrow takes to be there.
    func arrowTravels(to point: Point) async -> Duration {
        .milliseconds((try? await shell.call("Arrow", Move(does: .travel, x: point.x, y: point.y), as: Int.self)) ?? 0)
    }

    public func overlayConfirm(requestID: String, summary: String, risk: String, timeoutSeconds: Int) {
        lock.withLock { asked = DispatchTime.now().uptimeNanoseconds }
        shell.send("Ask", Question(id: requestID, summary: summary, seconds: timeoutSeconds))
        narration.show(summary, on: .pill)
    }

    /// `isHeard`: the words of the person, as they say them. The last ones are what is seen of a long line.
    public func overlayConfirmHint(_ text: String, isHeard: Bool = false) {
        shell.send("Hint", Hint(text: text, isHeard: isHeard))
        narration.show(text, on: .pill)
    }

    public func overlayConfirmMoreTime(seconds: Int) { shell.send("MoreTime", MoreTime(seconds: seconds)) }

    public func overlayConfirmInvitation(_ text: String?) {
        shell.send("Invite", Words(text: text))
        narration.show(text, on: .pill)
    }

    public func overlayAnswer(_ text: String, isComplete: Bool, isBrief: Bool = false) {
        shell.send("Answer", Words(text: text, complete: isComplete, brief: isBrief))
        // Never while it is being written.
        if isComplete { narration.show(text, on: .pill) }
    }

    public func overlayHide() {
        lock.withLock { asked = 0 }
        shell.send("Hide")
        narration.hide(.pill)
    }

    /// The microphone still open after a request: how long it still listens, what it hears or why that was set aside, and a click that
    /// closes it (`invocationListeningStopped`). `ofTheSession`: it is the session that listens, and the pill's next state takes this
    /// away too. The extension counts down by itself.
    public func overlayOpenMicrophone(remaining: Int, total: Int, face: OpenWindowHearing.Face = .ready, ofTheSession: Bool = false) {
        let (words, reason): (String?, String?) = switch face {
        case .ready: (nil, nil)
        case let .words(words): (words, nil)
        case let .explanation(line): (nil, line)
        }
        shell.send("Microphone", Microphone(remaining: remaining, total: max(1, total), words: words, reason: reason, ofTheSession: ofTheSession))
        if let reason { narration.show(reason, on: .pill) }
    }

    public func hideOpenMicrophone() { shell.send("Microphone") }

    /// The extension says nothing of the clicks on what it draws.
    public func isOwnPoint(x: Double, y: Double) -> Bool { false }

    // MARK: - Bar

    public func showInvocation(focusVoice: Bool) { showInvocation(focusVoice: focusVoice, defaults: .standard) }

    func showInvocation(focusVoice: Bool, defaults: UserDefaults) {
        let (canTalk, keys) = lock.withLock { (self.canTalk, shortcut) }
        let hears = canTalk?() ?? true
        // Asked for at each opening: the line leaves for good with the first request said with the shortcut.
        let hint = hears ? TalkHint.line(shortcut: keys?.name, defaults: defaults, preferredLanguages: languages) : nil
        shell.send("Bar", Bar(voice: focusVoice, talk: hears, hint: hint))
        narration.hide(.invocationBar)
    }

    /// Words were heard: the bar leaves, so the request finds the person's app in front. False when the person is typing.
    func invocationGivesWay() -> Bool { shell.callNow("GiveWay", as: Bool.self) ?? true }

    public func hideInvocation() {
        shell.send("CloseBar")
        narration.hide(.invocationBar)
    }

    public func invocationSetStatus(_ status: String) {
        shell.send("BarStatus", Words(text: status))
        narration.show(status, on: .invocationBar)
    }

    /// Whether there is a voice to talk with: without one the bar offers no microphone, and does not teach the shortcut.
    public func offerTalk(_ canTalk: @escaping @Sendable () -> Bool) { lock.withLock { self.canTalk = canTalk } }

    /// Which programs can be tagged in the bar with `@`.
    public func tag(from catalog: InstalledAppsCatalog) { lock.withLock { self.catalog = catalog } }

    /// The Mac's own rule: where an `@` starts a name, and which programs it may be. Nothing of what is written stays here.
    private func offerApplications(_ turn: Int, _ text: String, _ caret: Int) {
        guard let catalog = lock.withLock({ catalog }), let trigger = AppMentionComposer(rawText: text).activeTrigger(cursorUTF16Offset: caret) else {
            return shell.send("Mentions", Offer(turn: turn, at: nil, size: nil, apps: []))
        }
        let found = AppMentionFilter(apps: catalog.snapshot()).filter(query: trigger.query)
        // One installed a moment ago is there for the next letter.
        if found.isEmpty { _ = catalog.resolve(name: trigger.query) }
        shell.send("Mentions", Offer(turn: turn, at: trigger.anchorUTF16Offset, size: trigger.lengthUTF16,
                                     apps: found.map { .init(id: $0.bundleID, name: $0.displayName) }))
    }

    /// The line under the field is worked out when the bar opens (`showInvocation`), and one said with the keys closes it.
    func invocationSetTalkHint(_ hint: String?) {}

    /// The theme of the bar, the pill and the answer.
    public func setTheme(_ theme: PillTheme) {
        lock.withLock { self.theme = theme }
        shell.send("Theme", Theme(theme: theme == .liquidGlass ? "system" : theme == .dark ? "dark" : "light"))
    }

    /// The keys that open the bar. False when another program has them: the ones before stay. `name`: what the menu shows.
    func setShortcut(_ shortcut: LinuxShortcut, name: String) -> Bool {
        guard let accelerator = shortcut.accelerator else { return false }
        let keys = Keys(accelerator: accelerator, name: name)
        // Without the extension there is nobody to ask, and it is asked for once there is.
        guard shell.callNow("Shortcut", keys, as: Bool.self) != false else { return false }
        lock.withLock { self.shortcut = keys }
        return true
    }

    /// "Ctrl+Alt+Espaço", or nil before anybody took the keys.
    var shortcutName: String? { lock.withLock { shortcut }?.name }

    // MARK: - Settings

    /// Opens Settings, or brings it to the front with what was typed in it. `section`: nil keeps the one it shows.
    func openSettings(_ description: String, section: SettingsSection?, hidden: Bool = false) {
        let window = lock.withLock { () -> LinuxSettingsWindow? in
            if settings?.isOpen != true { settings = LinuxSettingsWindow { [weak self] in self?.act(.settingsChanged($0)) } }
            return settings
        }
        // Without the extension nothing works yet, and that page says what to do.
        window?.tell(.init(open: description, section: (shell.answersNow() ? section : .permissions)?.rawValue))
    }

    /// Does nothing while Settings is closed.
    func updateSettings(_ description: String) { tellSettings(.init(update: description)) }

    func closeSettings() { tellSettings(.init(close: true)) }

    /// How loud it is now, from 0 to 100.
    func showSettingsLevel(_ percent: Int) { tellSettings(.init(level: percent)) }

    /// The pointer is over it, or the keyboard on one of its buttons.
    var isSettingsHeld: Bool { lock.withLock { settings }?.isHeld == true }

    /// False when there is no window: a program without one may not write there.
    func copy(_ text: String) -> Bool { tellSettings(.init(copy: text)) }

    /// Asks where to keep a file, and writes it there: the window says `saved.report` when it is over, and nothing when the
    /// person gives up. False when there is no window.
    func save(_ text: String, as name: String) -> Bool { tellSettings(.init(save: .init(name: name, text: text))) }

    @discardableResult private func tellSettings(_ message: LinuxSettingsWindow.Message) -> Bool {
        guard let window = lock.withLock({ settings }), window.isOpen else { return false }
        window.tell(message)
        return true
    }

    /// A question that needs more words than the pill has room for. No when Settings is closed meanwhile.
    func ask(_ title: String, _ body: String, yes: String?) async -> Bool {
        guard let window = lock.withLock({ settings }), window.isOpen else { return false }
        return await window.ask(title, body, yes: yes)
    }
}

/// The program that draws Settings, and the lines the two exchange, by a socket that nothing else can open.
final class LinuxSettingsWindow: @unchecked Sendable {
    struct Message: Encodable {
        struct Question: Encodable { var title: String, body: String, yes: String? }
        struct File: Encodable { var name: String, text: String }
        struct Drawn: Encodable { var mask: UInt32 }
        var open: String?, section: String?, update: String?, ask: Question?, copy: String?, save: File?, level: Int?, close: Bool?, drawn: Drawn?
    }

    private let program = Process()
    private let way: FileHandle
    private let lock = NSLock()
    private let changed: @Sendable (String) -> Void
    private var heard = Data(), held = false, isOver = false
    private var active = false
    private var drawn = LinuxDrawnKeys()
    private var release: DispatchWorkItem?
    private var releaseGeneration = 0
    private var question: CheckedContinuation<Bool, Never>?

    /// Beside the program, or where whoever builds it says.
    private static var script: String {
        if let folder = developmentResources { return folder + "/settings.js" }
        return (processExecutablePath(pid: getpid()) ?? "").split(separator: "/").dropLast().reduce("") { $0 + "/" + $1 } + "/settings.js"
    }

    /// Nil when it did not start. `changed`: one thing done in the window, `"id\tvalue"`.
    init?(command: [String]? = nil, changed: @escaping @Sendable (String) -> Void) {
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &ends) == 0 else { return nil }
        way = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true)
        self.changed = changed
        let command = command ?? ["/usr/bin/gjs", "-m", Self.script]
        program.executableURL = URL(fileURLWithPath: command[0])
        program.arguments = Array(command.dropFirst())
        // The window is a desktop program: it gets the session's variables, not this app's.
        program.environment = ChildEnvironment.environment()
        let end = FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        (program.standardInput, program.standardOutput) = (end, end)
        // One that was ended by force did not say that it closed, and a test may have the microphone open.
        program.terminationHandler = { [weak self] _ in
            guard let self else { return }
            answer(false)
            let notify = lock.withLock { () -> Bool in
                active = false
                drawn.reset()
                release?.cancel()
                release = nil
                releaseGeneration += 1
                defer { isOver = true }
                return !isOver
            }
            if notify { changed("window.closed\t") }
        }
        do { try program.run() } catch {
            WindowsTrace.log("settings: the window did not open")
            return nil
        }
        // Only the window keeps it: while it is ours too, nothing tells that the window is gone, and what is said to it piles up.
        try? end.close()
        // A thread of its own, and no `readabilityHandler`: on Linux that is a libdispatch source over epoll, and the end of the
        // socket, which every window that closes causes, can crash the whole process (see `PipeReader`, of the Claude Code process).
        Thread.detachNewThread { [weak self, way] in
            while case let data = Self.data(from: way.fileDescriptor), !data.isEmpty { self?.read(data) }
        }
    }

    /// The thread that reads keeps the socket: this ends it, and tells the window that nobody is there any more.
    deinit { shutdown(way.fileDescriptor, Int32(SHUT_RDWR)) }

    var isOpen: Bool { program.isRunning }
    var isHeld: Bool { isOpen && lock.withLock { held } }

    func shortcut(_ phase: ShortcutPhase, at moment: UInt64) {
        let now = Double(moment) / 1_000_000_000
        lock.withLock {
            guard active else { return }
            drawn.shortcut(phase, at: now)
            publishDrawnLocked(now: now)
        }
    }

    func resetDrawnKeys() {
        lock.withLock {
            drawn.reset()
            publishDrawnLocked(now: Self.now)
        }
    }

    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    private func publishDrawnLocked(now: Double) {
        tell(.init(drawn: .init(mask: drawn.down)))
        release?.cancel()
        release = nil
        releaseGeneration += 1
        guard let next = drawn.nextRelease else { return }
        let generation = releaseGeneration
        let item = DispatchWorkItem { [weak self] in self?.advanceDrawn(at: next, generation: generation) }
        release = item
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + max(0, next - now), execute: item)
    }

    private func advanceDrawn(at now: Double, generation: Int) {
        lock.withLock {
            guard generation == releaseGeneration else { return }
            drawn.advance(to: now)
            publishDrawnLocked(now: now)
        }
    }

    func tell(_ message: Message) {
        guard var line = try? JSONEncoder().encode(message) else { return }
        line.append(0x0A)
        try? way.write(contentsOf: line)
    }

    func ask(_ title: String, _ body: String, yes: String?) async -> Bool {
        answer(false)
        return await withCheckedContinuation { continuation in
            lock.withLock { question = continuation }
            tell(.init(ask: .init(title: title, body: body, yes: yes)))
            if !isOpen { answer(false) }
        }
    }

    private func answer(_ yes: Bool) {
        lock.withLock { defer { question = nil }; return question }?.resume(returning: yes)
    }

    /// What has arrived, or nothing once the other end is gone. `availableData` ends the app instead when that end left with something
    /// of ours still unread, which is how a closed window leaves.
    static func data(from end: Int32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 65_536)
        var count = Glibc.read(end, &bytes, bytes.count)
        while count < 0, errno == EINTR { count = Glibc.read(end, &bytes, bytes.count) }
        return Data(bytes.prefix(max(0, count)))
    }

    private func read(_ data: Data) {
        let lines = lock.withLock { () -> [Data] in
            heard += data
            let lines = heard.split(separator: 0x0A, omittingEmptySubsequences: false)
            heard = Data(lines.last ?? Data())
            return lines.dropLast().map { Data($0) }
        }
        for line in lines {
            guard let text = try? JSONDecoder().decode(String.self, from: line) else { continue }
            switch text.prefix(while: { $0 != "\t" }) {
            case "ask": answer(text == "ask\tyes")
            case "held": lock.withLock { held = text == "held\t1" }
            case "window.activated": lock.withLock { active = true }
            case "window.deactivated": lock.withLock {
                active = false
                drawn.reset()
                publishDrawnLocked(now: Self.now)
            }
            case "drawn.show":
                lock.withLock {
                    drawn.show(Array(text.split(separator: "\t").dropFirst()).map(String.init))
                    publishDrawnLocked(now: Self.now)
                }
            case "drawn.reset":
                lock.withLock {
                    drawn.reset()
                    publishDrawnLocked(now: Self.now)
                }
            case "drawn.key":
                let fields = text.split(separator: "\t").map(String.init)
                if fields.count == 4 {
                    lock.withLock {
                        drawn.key(fields[1], source: fields[2], down: fields[3] == "1", at: Self.now)
                        publishDrawnLocked(now: Self.now)
                    }
                }
            case "drawn.pointer":
                let fields = text.split(separator: "\t").map(String.init)
                if fields.count == 3, let index = Int(fields[1]) {
                    lock.withLock {
                        drawn.pointer(index, down: fields[2] == "1", at: Self.now)
                        publishDrawnLocked(now: Self.now)
                    }
                }
            default:
                if text.hasPrefix("window.closed\t") {
                    lock.withLock {
                        active = false
                        drawn.reset()
                        release?.cancel()
                        release = nil
                        releaseGeneration += 1
                        isOver = true
                    }
                }
                changed(text)
            }
        }
    }

    func close() {
        lock.withLock {
            active = false
            drawn.reset()
            release?.cancel()
            release = nil
            releaseGeneration += 1
        }
        shutdown(way.fileDescriptor, Int32(SHUT_WR))
    }
}
