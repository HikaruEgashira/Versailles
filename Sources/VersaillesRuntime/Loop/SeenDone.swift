import Foundation
import VersaillesCore

/// A request whose every part was seen done. The model often ends an answer with the last step and no `done`, and the round after it
/// is asked only to hear that word, with the text already in its place and the result already on the display.
///
/// The parts before the last are the openings the local grammar reads in the words. The last one is judged on the screen: a text said
/// word by word, read back in the one place there was for it; a sum, whose result came up; the press on what was named, as `AskedHere` knows it; one scroll
/// to the end. A part that is not understood, or not seen, leaves the end to the model, as before: a request ended too early is
/// worse than one more round.
public struct SeenDone: Sendable {
    enum Last: Equatable, Sendable {
        /// The words to be written, in order, with their signs.
        case text([Substring])
        /// The result, in the ways a display may write it.
        case sum(Set<String>)
        /// An application opened after another opening.
        case application(String)
        /// A web address opened after another opening.
        case url(URL)
        /// Entering (`true`) or leaving (`false`) full screen after opening a page or app.
        case fullScreen(Bool)
        /// A slider or toggle read back from the screen after opening an app.
        case setting(name: [String], target: SettingTarget)
        /// Or a scroll.
        case press
    }

    /// What is opened before the last part.
    let openings: [Action]
    let last: Last
    /// The last part, as it was said.
    private let rest: Transcript

    init?(_ request: Transcript, reading: (Transcript) -> FastPathDecision) {
        var rest = request, openings: [Action] = [], read = reading(rest)
        while let left = read.remainder {
            // A title to write as well, or an item to make first, has its own way (`DirectWriting`).
            guard read.directWriteTitle == nil, !read.actions.isEmpty, left.count < rest.text.count,
                  Self.isAllowedOpeningBatch(read.actions, after: openings) else { return nil }
            openings += read.actions
            rest.text = SessionCoordinator.droppingLeadingConnector(left)
            read = reading(rest)
        }
        guard !read.stop, read.clarification == nil, read.textPlacement == nil else { return nil }
        if case let .typeText(text, nil)? = read.actions.first, read.actions.count == 1 {
            last = .text(Self.written(text))
        } else if let results = Self.results(of: rest) {
            last = .sum(results)
        } else {
            // Alone, it was already held against the screen it was said on.
            guard !openings.isEmpty else { return nil }
            if read.actions.count == 1, case let .openApplication(name) = read.actions[0] {
                last = .application(name)
            } else if read.actions.count == 1, case let .openURL(url) = read.actions[0] {
                last = .url(url)
            } else if let enter = Self.fullScreenGoal(of: read) {
                last = .fullScreen(enter)
            } else if let setting = Self.settingGoal(of: rest) {
                last = .setting(name: setting.name, target: setting.target)
            } else {
                last = .press
            }
        }
        (self.openings, self.rest) = (openings, rest)
    }

    /// What the loop saw of the request.
    struct Seen {
        /// The request's own local steps that worked, in order.
        var local: [Action]
        var worked: [RepeatedStepGuard.Worked]
        /// The field the last step's text was read back in.
        var written: ScreenElement?
        /// The application the request opened by itself.
        var opened: AppRef?
        /// The application where a local new-item shortcut ran and was confirmed.
        var newItem: AppRef? = nil
        var before: AccessibilitySnapshot?
        var now: AccessibilitySnapshot?
    }

    func isDone(_ seen: Seen) -> Bool {
        guard let act = seen.worked.last, let before = seen.before, let now = seen.now, isTheLast(act, on: before),
              hasOpened(seen, on: before),
              // What the screen says, and not its picture: a cursor that blinks changes that one.
              ContinuousScreenChange.fingerprint(before) != ContinuousScreenChange.fingerprint(now),
              !now.truncated, !now.elements.contains(where: DialogText.isDialog), !WaitingAnswers.isLoading(now, since: before)
        else { return false }
        switch last {
        case let .application(name):
            return before.app.pid != now.app.pid && Self.words(now.app.name) == Self.words(name)
                && (BroughtApplication.showsPage(now) ? !now.isPageUnread : BroughtApplication.mayBeWhole(now, since: before))
        case let .url(url):
            return KnownApplications.isBrowser(now.app.bundleID) && Self.isPage(url, on: now) && !now.isPageUnread
                && hasExpectedBrowser(seen, before: before, now: now)
        case .text:
            let needsNewItem = openings.contains { Self.newItemShortcut($0) == .note }
            guard !needsNewItem || seen.newItem?.pid == now.app.pid else { return false }
            return before.app.pid == now.app.pid && seen.written.map(ExistingTextProtection.isMultiline) == true && Self.hasOnePlace(now)
        case let .fullScreen(enter):
            return before.app.pid == now.app.pid && Self.isFullScreenDone(enter: enter, act: act, on: before, leaving: now)
        case let .setting(name, target):
            return before.app.pid == now.app.pid && Self.isSettingDone(name: name, target: target, act: act, on: before, leaving: now)
        case let .sum(results):
            return before.app.pid == now.app.pid && Self.displays(of: results, on: now) > Self.displays(of: results, on: before)
        case .press:
            guard before.app.pid == now.app.pid else { return false }
            if case .scroll = act.action { return OnePressRequest.isDone(rest.text, by: act, on: before, leaving: now) }
            return pressed(on: before)?.isDone(by: act, on: before, leaving: now) == true
        }
    }

    /// Whether the request may end with `act`, about to run on `screen`: nothing is asked ahead of seeing it.
    func mayBeTheLast(_ act: RepeatedStepGuard.Worked, on screen: AccessibilitySnapshot) -> Bool {
        if case .text = last, !Self.hasOnePlace(screen) { return false }
        return isTheLast(act, on: screen)
    }

    /// Whether `act`, chosen by the model on `screen`, is what the last part asks for.
    private func isTheLast(_ act: RepeatedStepGuard.Worked, on screen: AccessibilitySnapshot) -> Bool {
        guard act.byModel else { return false }
        switch (last, act.action) {
        case let (.text(wanted), .typeText(text, _)), let (.text(wanted), .setValue(_, text)): return !wanted.isEmpty && Self.written(text) == wanted
        // What only brings the calculator to the front shows the result of another day.
        case (.sum, _): return Self.closesASum(act.action, on: screen)
        case let (.application(name), .openApplication(opened)): return Self.words(opened) == Self.words(name)
        case let (.url(url), .openURL(opened)): return Self.isSameAddress(opened, url)
        case let (.fullScreen(enter), _): return Self.isFullScreenAction(act, on: screen, enter: enter)
        case let (.setting(name, target), _): return Self.isSettingAction(act, on: screen, name: name, target: target)
        case (.text, _), (.application, _), (.url, _): return false
        case (.press, .scroll): return OnePressRequest.end(of: rest.text) != nil
        case (.press, _): return pressed(on: screen)?.isIt(act, on: screen) == true
        }
    }

    /// Each opening of the words was done, in its order, and the last thing opened is what `screen` shows.
    private func hasOpened(_ seen: Seen, on screen: AccessibilitySnapshot) -> Bool {
        var done = (seen.local + seen.worked.filter(\.byModel).map(\.action))[...]
        for opening in openings {
            guard let at = done.firstIndex(of: opening) else { return false }
            done = done[(at + 1)...]
        }
        let lastPlace = openings.reversed().first { action in
            switch action {
            case .openApplication, .openURL: true
            default: false
            }
        }
        switch lastPlace {
        case let .openApplication(name)? where !seen.local.contains(.openApplication(name: name)):
            guard Self.sameBrowserName(name, screen.app.name) else { return false }
        case .openApplication?:
            guard seen.opened?.pid == screen.app.pid else { return false }
        case let .openURL(url)?:
            guard KnownApplications.isBrowser(screen.app.bundleID), Self.isPage(url, on: screen) else { return false }
        default: break
        }
        if openings.contains(where: { Self.newItemShortcut($0) == .tab }), !KnownApplications.isBrowser(screen.app.bundleID) {
            return false
        }
        if openings.contains(where: { Self.newItemShortcut($0) == .note }), seen.newItem?.pid != screen.app.pid {
            return false
        }
        return true
    }

    /// When the request explicitly named a browser before opening a URL, the URL must land in that browser.
    private func hasExpectedBrowser(_ seen: Seen, before: AccessibilitySnapshot, now: AccessibilitySnapshot) -> Bool {
        guard let named = openings.reversed().compactMap({ action -> String? in
            if case let .openApplication(name) = action { name } else { nil }
        }).first else { return true }
        if let opened = seen.opened, Self.sameBrowserName(opened.name, named), KnownApplications.isBrowser(opened.bundleID) {
            return now.app.pid == opened.pid
        }
        if Self.sameBrowserName(before.app.name, named), KnownApplications.isBrowser(before.app.bundleID) {
            return now.app.pid == before.app.pid
        }
        if Self.isKnownBrowserName(named) {
            return Self.sameBrowserName(now.app.name, named)
        }
        return true
    }

    private static func sameBrowserName(_ lhs: String, _ rhs: String) -> Bool {
        let left = words(lhs), right = words(rhs)
        if left == right { return true }
        let aliases: Set<[String]> = [["chrome"], ["google", "chrome"]]
        return aliases.contains(left) && aliases.contains(right)
    }

    private static func isKnownBrowserName(_ name: String) -> Bool {
        let known: Set<String> = [
            "safari", "chrome", "chromium", "firefox", "edge", "brave", "arc", "opera", "vivaldi", "zen", "epiphany", "ardia",
        ]
        return !Set(words(name)).isDisjoint(with: known)
    }

    /// Only the address that was asked, as a browser writes it. One that led to another may still be on its way.
    static func isPage(_ url: URL, on screen: AccessibilitySnapshot) -> Bool {
        guard let page = screen.pageFingerprint else { return false }
        return fingerprints(of: url).contains(page)
    }

    private static func fingerprints(of url: URL) -> Set<UInt64> {
        guard var asked = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = asked.host else { return [] }
        if asked.path.isEmpty { asked.path = "/" }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return Set([bare, "www." + bare].compactMap { name in
            asked.host = name
            return asked.url.map(PageAddress.fingerprint)
        })
    }

    private static func isSameAddress(_ lhs: URL, _ rhs: URL) -> Bool {
        let left = fingerprints(of: lhs), right = fingerprints(of: rhs)
        return !left.isEmpty && !left.isDisjoint(with: right)
    }

    /// The words do not say in which of two fields. A document has one text, and maybe its title; on a page the other field may be the one meant.
    /// The field that was read back is known by its kind: an id is of one reading, and it was read in another.
    private static func hasOnePlace(_ screen: AccessibilitySnapshot) -> Bool {
        let fields = screen.elements.filter { FieldFinder.isTextField($0) && !FieldFinder.isSearch($0) }
        return fields.filter(ExistingTextProtection.isMultiline).count == 1 && fields.count <= (KnownApplications.isBrowser(screen.app.bundleID) ? 1 : 2)
    }

    /// "=", Return, or the key of the calculator that says so.
    private static func closesASum(_ action: Action, on screen: AccessibilitySnapshot) -> Bool {
        switch action {
        case let .typeText(text, _): return text.last == "=" || text.last?.isNewline == true
        // With Shift, the key of "=" is the one of "+".
        case let .press(combo): return ["return", "enter", "equal"].contains(combo.key) && combo.modifiers.isEmpty
        case let .click(.element(id), _, _), let .performElementAction(id, _):
            guard let key = screen.elements.first(where: { $0.id == id }) else { return false }
            return [key.label, key.title].contains { ["=", "igual", "igual a", "equals"].contains($0?.lowercased()) }
        default: return false
        }
    }

    /// What is on `screen` and watched or listened to is over when it plays, and not when it is pressed.
    private func pressed(on screen: AccessibilitySnapshot) -> AskedHere? {
        AskedHere(rest, on: screen).flatMap { $0.isOn(screen) && !$0.isToWatch ? $0 : nil }
    }

    // MARK: - Words and numbers

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    /// "-5" is not "5", nor "C++" "C": only case, accents and the mark after a word are of no account.
    private static func written(_ text: String) -> [Substring] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(whereSeparator: \.isWhitespace).compactMap { word in
            word.lastIndex { !".,;:!?…".contains($0) }.map { word[...$0] }
        }
    }

    /// "Faz 12 vezes 8". Nil for no sum, for a question, whose answer is to be told, for an amount of something, and for a result a display would cut.
    private static func results(of request: Transcript) -> Set<String>? {
        // "…, quanto dá?": the reader of sums takes the end off, and does not say that it asked.
        guard !request.text.contains("?"), Set(words(request.text)).isDisjoint(with: ["quanto", "how", "what", "whats"]) else { return nil }
        let verb = request.text.prefix { !$0.isWhitespace }
        let sum = ["faz", "faca", "fazer", "do"].contains(TextNormalizer.normalize(String(verb))) ? String(request.text.dropFirst(verb.count)) : request.text
        guard let answer = SpokenArithmetic.answer(sum, locale: request.locale), !answer.isQuestion, answer.value.unit == nil else { return nil }
        return written(answer.value.value)
    }

    /// The ways a display writes `result`. Nil for one it would cut.
    static func written(_ result: Decimal) -> Set<String>? {
        let parts = "\(abs(result))".split(separator: ".").map(String.init)
        guard let whole = parts.first, parts.count == 1 || parts[1].count <= 6 else { return nil }
        let written = [("", "."), ("", ","), (".", ","), (",", ".")].map { group, point in
            whole.enumerated().map { ($0.offset > 0 && (whole.count - $0.offset) % 3 == 0 ? group : "") + String($0.element) }.joined()
                + (parts.count == 1 ? "" : point + parts[1])
        }
        return Set(result < 0 ? written.flatMap { ["-" + $0, "−" + $0] } : written)
    }

    /// How many texts of the screen have one of these as their only number: the display of a calculator, and never its keys.
    static func displays(of results: Set<String>, on screen: AccessibilitySnapshot) -> Int {
        screen.elements.filter { onlyNumber(of: $0).map(results.contains) == true }.count
    }

    /// Whether the display shows a number that is not `value`, however it writes its own. A list is the history, and a text
    /// with a sign of a sum is what is being written: neither is the display. With nothing to read, and with a power of ten
    /// anywhere, nobody can say.
    static func showsAnotherNumber(than value: Decimal, on screen: AccessibilitySnapshot) -> Bool {
        // The reader lists an element after what holds it.
        var inList: Set<ElementID> = []
        var shown: [Decimal] = []
        for element in screen.elements {
            if element.parent.map(inList.contains) == true || [.list, .row, .cell].contains(element.role) {
                inList.insert(element.id)
                continue
            }
            guard let text = shownText(of: element) else { continue }
            if text.contains(/[0-9][eE][-+−]?[0-9]/) { return false }
            guard !text.contains(where: "×÷+".contains) else { continue }
            shown += values(of: text)
        }
        return !shown.isEmpty && !shown.contains(value)
    }

    /// What the one number of `text` may be: "4,50" is four and a half, "5.000" five thousand or five. None for a text
    /// with no number, with more than one, or with one that is written in no way known.
    static func values(of text: String) -> [Decimal] {
        // The sign may be written apart: "− 3".
        let words = text.replacing(/([-−])\s+(?=\d)/) { String($0.1) }.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isNumber) }
        guard words.count == 1 else { return [] }
        let number = words[0].filter { $0.isNumber || ".,-−".contains($0) }
        let isNegative = number.first == "-" || number.first == "−"
        let digits = isNegative ? String(number.dropFirst()) : number
        return [(",", "."), (".", ",")].compactMap { group, point in
            let parts = digits.components(separatedBy: point)
            guard parts.count <= 2, parts.count == 1 || parts[1].allSatisfy(\.isNumber) else { return nil }
            // Digits are grouped by threes, or not at all.
            let groups = parts[0].components(separatedBy: group)
            guard groups.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
                  groups.count == 1 || groups[0].count <= 3 && groups.dropFirst().allSatisfy({ $0.count == 3 }),
                  let value = Decimal(string: groups.joined() + "." + (parts.count == 2 ? parts[1] : "0"), locale: Locale(identifier: "en_US_POSIX"))
            else { return nil }
            return isNegative ? -value : value
        }
    }

    private static func shownText(of element: ScreenElement) -> String? {
        [.staticText, .textField, .textArea].contains(element.role) ? element.value ?? element.label ?? element.title : nil
    }

    private static func onlyNumber(of element: ScreenElement) -> String? {
        guard let text = shownText(of: element) else { return nil }
        let numbers = text.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isNumber) }
        // Some displays write marks that are not seen around the number.
        return numbers.count == 1 ? numbers[0].filter { $0.isNumber || ".,-−".contains($0) } : nil
    }
}

/// The request as the local grammar reads it by the words alone, with no screen.
public protocol RequestReading: Sendable {
    func seenDone(_ request: Transcript) -> SeenDone?
}

extension TurnRouterEngine: RequestReading {
    public func seenDone(_ request: Transcript) -> SeenDone? {
        SeenDone(request) { fastPath.evaluate(transcript: $0, sessionOpen: true, snapshot: nil, lastActionLine: nil) }
    }
}

/// The router of the app of each system: without this the loop would never find the reading.
extension InvokedRouter: RequestReading {
    public func seenDone(_ request: Transcript) -> SeenDone? { engine.seenDone(request) }
}
