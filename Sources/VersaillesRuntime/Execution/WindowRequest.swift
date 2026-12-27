import Foundation
import VersaillesCore

/// "Põe o Safari na esquerda", "Notes and Mail side by side", "esconde o Mail": what the system does with windows by itself, read
/// from the words alone. No screen shows a control for it, so a model looking for one ends saying that it cannot.
///
/// What is named has to be an application of this computer, or a window: "põe o texto na esquerda" and "put France on the map"
/// go on to whoever reads the screen.
enum WindowRequest {
    /// Each application comes to the front, and there the system does the rest (`CommonCommand`). Nil for any other request.
    static func actions(for request: String, front: AppRef?, applications: CitedApplicationFinder, on system: HostSystem = .current) -> [Action]? {
        guard !FastPathEngine.isQuoted(request) else { return nil }
        let words = Reader(request, system, front)
        guard words.mayBeAboutWindows,
              let orders = words.hides(applications) ?? words.standsSideBySide(applications) ?? words.places(applications) else { return nil }
        var front = front?.bundleID
        return orders.flatMap { order -> [Action] in
            guard let application = order.application, application.bundleID != front else { return [.press(order.keys)] }
            front = application.bundleID
            return [.openApplication(name: application.displayName), .press(order.keys)]
        }
    }

    /// Whether all that `request` asks is where the window of `app` goes, with it in front.
    static func onlyPlaces(_ app: AppRef, _ request: String, applications: (any FastPathApplicationResolving)?, on system: HostSystem) -> Bool {
        placement(of: app, request, applications: applications, on: system) != nil
    }

    /// The step that does it, when that is all.
    static func placement(of app: AppRef, _ request: String, applications: (any FastPathApplicationResolving)?, on system: HostSystem) -> KeyCombo? {
        guard let applications else { return nil }
        let finder = CitedApplicationFinder(applications: applications) { Set([app.bundleID].compactMap { $0 }) }
        guard let actions = actions(for: request, front: app, applications: finder, on: system), actions.count == 1,
              case let .press(keys) = actions[0], WindowPlace(keys) != nil else { return nil }
        return keys
    }

    private struct Order {
        /// Nil: the window in front.
        var application: CitedApplication?
        var keys: KeyCombo
    }

    /// What the words name.
    private enum Subject {
        case front, application(CitedApplication)

        var application: CitedApplication? { if case let .application(application) = self { application } else { nil } }
    }

    /// The words, as written and as compared, from the first one not read yet.
    private struct Reader {
        private let written: [String]
        private let plain: [String]
        /// Whether a comma or another mark comes after each word.
        private let isMarked: [Bool]
        private let isAskedBack: Bool
        private var isForThePerson = false
        private var start = 0
        private let system: HostSystem
        private let front: AppRef?

        init(_ request: String, _ system: HostSystem, _ front: AppRef?) {
            (self.system, self.front) = (system, front)
            var words = request.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.contains { !$0.isPunctuation } }
                // "The top-right corner", and no name with a hyphen.
                .flatMap { word -> [String] in
                    let parts = word.split(separator: "-").map(String.init)
                    let isPlace = parts.count == 2 && parts.allSatisfy { WindowPlace.mayBeSaid(in: [TextNormalizer.normalize($0.trimmingCharacters(in: .punctuationCharacters))]) }
                    return isPlace ? parts : [word]
                }
            let compared = words.map { TextNormalizer.normalize($0.trimmingCharacters(in: .punctuationCharacters)) }
            isAskedBack = FastPathEngine.isAskedBackOrQuoted(request)
            if !isAskedBack, let aside = forThePerson.first(where: { compared.count > $0.count && compared.suffix($0.count).elementsEqual($0) }) { words.removeLast(aside.count); isForThePerson = true }
            written = words.map { $0.trimmingCharacters(in: .punctuationCharacters) }
            // "É o Safari na direita?" asks, and "e o Safari na direita" goes on.
            plain = written.map { $0.lowercased() == "é" ? "é" : TextNormalizer.normalize($0) }
            isMarked = words.map { $0.last?.isPunctuation == true }
        }

        var mayBeAboutWindows: Bool {
            WindowPlace.mayBeSaid(in: plain) || plain.contains(where: hiding.contains) || sideBySideEnding != nil || theOtherSide != nil || asksToSplit
        }
        private var theOtherSide: [String]? { WindowRequest.theOtherSide.first { plain.suffix($0.count).elementsEqual($0) } }
        /// "Divide a tela entre", wherever the courtesies before it end.
        private var splitting: [String]? { WindowRequest.splitting.first { plain[start...].starts(with: $0) } }
        private var asksToSplit: Bool {
            var asked = self
            asked.skip(courtesy)
            return asked.splitting != nil
        }
        private var sideBySideEnding: [String]? { sideBySide.first { plain.suffix($0.count).elementsEqual($0) } }

        /// Whether any was there.
        @discardableResult
        private mutating func skip(_ words: Set<String>) -> Bool {
            let from = start
            while start < plain.count, words.contains(plain[start]) { start += 1 }
            return start > from
        }

        /// "o Safari", "essa janela", "a janela do Notas": all that is left before `end`. Nil when it is neither an
        /// application nor a window.
        private mutating func subject(upTo end: Int, _ applications: CitedApplicationFinder, isAskedToOpen: Bool = false) -> Subject? {
            defer { start = end }
            var isWindow = false
            while start < end, articles.contains(plain[start]) || windows.contains(plain[start]) {
                isWindow = isWindow || windows.contains(plain[start])
                start += 1
            }
            guard start < end else { return isWindow ? .front : nil }
            // "Abre um Safari" is how "abre o Safari" is heard; "abre uma janela" asks for a new one.
            if ["um", "uma"].contains(plain[start]), start + 1 < end, !windows.contains(plain[start + 1]) { start += 1 }
            let nameEnd = end > start + 1 && plain[end - 1] == "app" ? end - 1 : end
            let name = plain[start..<nameEnd].joined(separator: " ")
            if CommandGrammar.browserObjects.contains(name),
               let browser = applications.browser(front: CommandGrammar.defaultBrowserObjects.contains(name) ? nil : front) { return .application(browser) }
            return applications.application(named: written[start..<nameEnd].joined(separator: " "), isAskedToOpen: isAskedToOpen).map(Subject.application)
        }

        func hides(_ applications: CitedApplicationFinder) -> [Order]? {
            var rest = self
            rest.skip(courtesy)
            var end = plain.count
            while end > 0, courtesy.contains(plain[end - 1]) { end -= 1 }
            // With "pra mim" the grammar reads it, and looks for a panel of that name first.
            guard !isForThePerson, rest.skip(hiding), rest.start < end, let subject = rest.subject(upTo: end, applications), let keys = CommonCommand.hideApp.keys(on: system).first
            else { return nil }
            // One that is not open has nothing to hide.
            if case let .application(application) = subject, !application.isOpen { return nil }
            return [Order(application: subject.application, keys: keys)]
        }

        /// "Notes and Mail side by side", "divide a tela entre o Safari e o Notas", "Safari de um lado e Notas do outro".
        func standsSideBySide(_ applications: CitedApplicationFinder) -> [Order]? {
            var asked = self
            asked.skip(courtesy)
            // "Safari de um lado e Notas do outro?" tells what somebody sees.
            let opening = isAskedBack ? nil : asked.splitting, other = isAskedBack ? nil : theOtherSide
            guard let ending = sideBySideEnding ?? other ?? (opening == nil ? nil : []), let toLeft = WindowPlace.left.keys(on: system), let toRight = WindowPlace.right.keys(on: system) else { return nil }
            var rest = self
            rest.skip(courtesy)
            if let opening { rest.start += opening.count } else { rest.skip(placing) }
            var end = plain.count - ending.count
            while opening != nil, end > rest.start, courtesy.contains(plain[end - 1]) { end -= 1 }
            guard rest.start < end, let middle = plain[rest.start..<end].firstIndex(where: { ["e", "and", "com", "with"].contains($0) }) else { return nil }
            var leftEnd = middle
            if other != nil, sideBySideEnding == nil {
                guard let one = oneSide.first(where: { plain[rest.start..<middle].count > $0.count && plain[rest.start..<middle].suffix($0.count).elementsEqual($0) })
                else { return nil }
                leftEnd -= one.count
            }
            guard let left = rest.subject(upTo: leftEnd, applications)?.application else { return nil }
            rest.start = middle + 1
            guard rest.start < end, let right = rest.subject(upTo: end, applications)?.application else { return nil }
            return [Order(application: left, keys: toLeft), Order(application: right, keys: toRight)]
        }

        /// "Safari na esquerda e Notas na direita": every part of the request has to be one of these.
        func places(_ applications: CitedApplicationFinder) -> [Order]? {
            var rest = self, orders: [Order] = [], opens = false, keeps = false
            // "Safari embaixo?" asks about what somebody sees. "Põe o Safari embaixo?" is an order said with the voice going up.
            var isOrder = !isAskedBack
            rest.skip(courtesy)
            while rest.start < plain.count {
                let hasVerb = rest.skip(placing)
                if hasVerb {
                    isOrder = true
                    opens = opening.contains(plain[rest.start - 1])
                    keeps = keeping.contains(plain[rest.start - 1])
                }
                guard let said = WindowPlace.said(in: plain, from: rest.start), let keys = said.place.keys(on: system) else { return nil }
                let end = said.words.lowerBound
                // "Snap Safari left", but not "Safari left", which may be news. "Keep the window on the top" is over all others.
                guard isOrder || [.left, .right].contains(said.place), said.isLed || hasVerb, end > rest.start, !(keeps && said.mayBeOverTheRest),
                      opens || [.left, .right].contains(said.place) || !namesThings(rest.start..<end),
                      let subject = rest.subject(upTo: end, applications, isAskedToOpen: opens) else { return nil }
                orders.append(Order(application: subject.application, keys: keys))
                guard rest.goPast(said) else { return nil }
                while isOrder, let isDenied = rest.takesBack() {
                    rest.skip(placing)
                    guard let other = WindowPlace.said(in: plain, from: rest.start), other.words.lowerBound == rest.start,
                          let keys = other.place.keys(on: system), rest.goPast(other) else { return nil }
                    if !isDenied { orders[orders.count - 1].keys = keys }
                }
                guard rest.skip(courtesy) || rest.start == plain.count || isOrder && isMarked[rest.start - 1] else { return nil }
            }
            return orders.isEmpty ? nil : orders
        }

        /// False when the rest of it was not heard: "em cima do…".
        private mutating func goPast(_ said: WindowPlace.Said) -> Bool {
            start = said.words.upperBound
            skip(ofTheScreen)
            return !(said.mayBeOfSomething && ["do", "da", "of", "the", "my"].contains(plain[start - 1]))
        }

        /// "Na direita, não, na esquerda": past the words that put another place in that one's. True when it is the other one that is denied
        /// ("na direita, não na esquerda", "on the right, not the left"), as for an application (`OpeningTakenBack`). Nil when nothing is.
        private mutating func takesBack() -> Bool? {
            let from = start
            var isDenied = false
            while start < plain.count {
                if let two = OpeningTakenBack.corrections.first(where: { plain[start...].starts(with: $0) }) {
                    (start, isDenied) = (start + two.count, false)
                } else if plain[start] == "not" {
                    (start, isDenied) = (start + 1, true)
                // "No" is said of a place in Portuguese: "no canto".
                } else if LiveSpeechCoordinator.correctionWords.contains(plain[start]),
                          plain[start] != "no" || isMarked[start] || start + 1 < plain.count && ["on", "in", "at", "to", "the", "left", "right"].contains(plain[start + 1]) {
                    (start, isDenied) = (start + 1, ["nao", "no"].contains(plain[start]) && isMarked[start - 1] && !isMarked[start])
                } else { break }
            }
            return start > from ? isDenied : nil
        }

        /// "Põe as notas embaixo", "put the photos at the top": what is on a page, though applications are called so.
        private func namesThings(_ range: Range<Int>) -> Bool {
            guard windows.isDisjoint(with: plain[range]) else { return false }
            return ["os", "as"].contains(plain[range.lowerBound])
                || plain[range].contains("the") && plain[range.upperBound - 1].hasSuffix("s") && written[range.upperBound - 1].first?.isLowercase == true
        }
    }

    private static let sideBySide = [["lado", "a", "lado"], ["side", "by", "side"], ["um", "do", "lado", "do", "outro"], ["um", "ao", "lado", "do", "outro"],
                                     ["next", "to", "each", "other"]]
    private static let splitting = ["divide", "divida", "dividir"].map { [$0, "a", "tela", "entre"] } + ["split", "divide"].map { [$0, "the", "screen", "between"] }
    private static let oneSide = [["de", "um", "lado"], ["num", "lado"], ["em", "um", "lado"], ["on", "one", "side"], ["on", "1", "side"]]
    private static let theOtherSide = [["do", "outro"], ["no", "outro"], ["do", "outro", "lado"], ["no", "outro", "lado"], ["on", "the", "other"], ["on", "the", "other", "side"]]
    /// Said at the end, it asks for nothing more.
    private static let forThePerson = [["pra", "mim"], ["para", "mim"], ["for", "me"]]
    private static let hiding: Set<String> = ["esconde", "esconda", "esconder", "oculta", "oculte", "ocultar", "hide"]
    private static let placing: Set<String> = [
        "poe", "ponha", "por", "coloca", "coloque", "colocar", "bota", "bote", "botar", "joga", "jogue", "jogar", "deixa", "deixe", "deixar", "encosta",
        "encoste", "encostar", "manda", "mande", "mandar", "move", "mova", "mover", "leva", "leve", "levar", "passa", "passe", "passar", "arrasta",
        "arraste", "arrastar", "abre", "abra", "abrir", "put", "place", "snap", "send", "tile", "drag", "open", "keep", "set",
    ]
    private static let opening: Set<String> = ["abre", "abra", "abrir", "open"]
    private static let keeping: Set<String> = ["deixa", "deixe", "deixar", "keep"]
    private static let articles: Set<String> = ["o", "a", "os", "as", "do", "da", "essa", "esta", "esse", "este", "minha", "meu", "the", "this", "my", "of"]
    private static let windows: Set<String> = ["janela", "window", "app", "aplicativo"]
    private static let ofTheScreen: Set<String> = ["side", "half", "da", "do", "of", "the", "my", "tela", "monitor", "screen"]
    private static let courtesy: Set<String> = [
        "e", "and", "agora", "now", "then", "depois", "ai", "entao", "por", "favor", "please", "can", "could", "you", "pode", "voce",
    ]
}

extension WindowPlace {
    /// As macOS writes them in English and in the Portuguese of Brazil and of Portugal.
    static let menuTitles = ["Move & Resize", "Mover e Redimensionar"]
    var itemTitles: [String] {
        switch self {
        case .left: ["Left", "Esquerda", "À esquerda"]
        case .right: ["Right", "Direita", "À direita"]
        case .top: ["Top", "Superior", "Em cima"]
        case .bottom: ["Bottom", "Inferior", "Em baixo"]
        case .topLeft: ["Top Left", "Superior Esquerda", "Em cima, à esquerda"]
        case .topRight: ["Top Right", "Superior Direita", "Em cima, à direita"]
        case .bottomLeft: ["Bottom Left", "Inferior Esquerda", "Em baixo, à esquerda"]
        case .bottomRight: ["Bottom Right", "Inferior Direita", "Em baixo, à direita"]
        }
    }

    /// Puts the window in front of `app` there. The keys are only the name of the step: sent by an application they arrive without the mark of the
    /// keyboard's own arrows, and macOS may take them for Control and an arrow, which leave for another desktop. So the window itself is moved, or
    /// the item of the Window menu is pressed: whichever comes first (`movesWindowsFirst`), the other one is for when it fails. The menu slides the
    /// window, and moving it does not. False when both failed.
    /// With a question of the system in front no menu is pressed (`mayPlaceWindow`), and whether the window may still be moved is for `moveWindow` to say.
    /// A menu bar is read item by item and no key follows it, so it may take longer than a command that has one.
    func place(_ app: AppRef, by menu: any MenuCommandPressing) async throws -> Bool {
        let mayPress = await menu.mayPlaceWindow(of: app), movesFirst = await menu.movesWindowsFirst(of: app)
        if movesFirst {
            // Nil: the person has it, and it is left to them.
            guard let isThere = await menu.moveWindow(of: app, to: self) else { return true }
            if isThere {
                if !Task.isCancelled { _ = await menu.keepWindow(of: app, at: self, isThere: true) }
                return true
            }
        }
        guard !Task.isCancelled, mayPress || movesFirst else { return false }
        if mayPress, try await menu.pressMenuItem(titledAnyOf: itemTitles, inSubmenuTitledAnyOf: Self.menuTitles, in: app, timeout: .milliseconds(800)) != .notPressed {
            await menu.watchWindow(of: app, goingTo: self)
            return true
        }
        guard let isThere = movesFirst || Task.isCancelled ? false : await menu.moveWindow(of: app, to: self) else { return true }
        guard !Task.isCancelled else { return isThere }
        let isKept = await menu.keepWindow(of: app, at: self, isThere: isThere)
        return isThere || isKept
    }

    /// An item that was pressed may do nothing, and a window may stop on its way: one that is not there is moved by itself. False when that failed too.
    public func check(_ app: AppRef, by menu: any MenuCommandPressing) async -> Bool {
        guard await menu.windowRests(at: self, of: app) == false, !Task.isCancelled else { return true }
        return await menu.moveWindow(of: app, to: self) != false
    }
}
