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

    /// Whether `request` begins by placing a window it does not name: "ele na direita e o Mail na esquerda". Read from those words alone: what
    /// follows is read by who knows the open applications, and the wait for the one opened before does not hang on that.
    static func placesUnnamedFirst(_ request: String, on system: HostSystem) -> Bool {
        Reader(request, system, nil).startsUnnamed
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

        /// Skips the courtesy at the start and says whether any was there and whether one of `words` was among them ("agora", "now").
        private mutating func skipCourtesy(seeing words: Set<String>) -> (any: Bool, saw: Bool) {
            let from = start
            var saw = false
            while start < plain.count, courtesy.contains(plain[start]) {
                if words.contains(plain[start]) { saw = true }
                start += 1
            }
            return (start > from, saw)
        }

        /// The order of a verb heard as the first person ("coloco", "boto"), next to a place of the window.
        private static let misheardPlacing: [String: String] = [
            "coloco": "coloca", "boto": "bota", "jogo": "joga", "deixo": "deixa", "movo": "move",
            "mando": "manda", "encosto": "encosta", "levo": "leva", "passo": "passa", "arrasto": "arrasta", "ponho": "poe",
        ]

        /// The placing verb as said, or as it was heard as a first person when a place comes after it.
        private func placingVerb(_ at: Int) -> String? {
            if placing.contains(plain[at]) { return plain[at] }
            guard let verb = Self.misheardPlacing[plain[at]] else { return nil }
            guard let said = WindowPlace.said(in: plain, from: at + 1), said.isLed, !said.mayBeOverTheRest else { return nil }
            return verb
        }

        /// A word that moves a window, as said or as heard as a first person.
        private func moves(_ word: String) -> Bool { moving.contains(word) || Self.misheardPlacing[word].map(moving.contains) ?? false }

        /// "o Safari", "essa janela", "a janela do Notas": all that is left before `end`. Nil when it is neither an
        /// application nor a window. `isPlacing`: a verb that places the window of what is named, which may name an open app by a piece of its name.
        private mutating func subject(upTo end: Int, _ applications: CitedApplicationFinder, isPlacing: Bool = false, openedWith verb: String? = nil) -> Subject? {
            defer { start = end }
            // All that was said of it: "o app do meu Ventan" does not open what "Ventan" opens.
            let object = written[start..<end].joined(separator: " ")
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
            let asWritten = written[start..<nameEnd].joined(separator: " ")
            return (applications.application(named: asWritten, isAskedToOpen: verb != nil)
                ?? (isPlacing ? applications.openApplication(named: name) : nil)
                ?? verb.flatMap { applications.application(openedBy: $0 + " " + object, on: system) }).map(Subject.application)
        }

        /// "Agora põe na esquerda.", "joga pra esquerda": a word that says just now makes an order on the window in front, and so does throwing it to a side.
        private static let throwing: Set<String> = ["joga", "jogue", "jogar", "throw"]
        /// A word before the verb that says now: "agora põe na esquerda", "now put it on the left".
        private static let timeLed: Set<String> = ["agora", "now", "ja", "ai", "entao"]

        /// From here to `end` no name is said: nothing after a verb that drags, or "ele" and "it" after one that moves, and a side for a verb of
        /// moving said after a time word or a throw. "Coloca na direita" alone may be about something else on the screen.
        private func isUnnamed(upTo end: Int, isTimeLed: Bool = false, isASide: Bool = false) -> Bool {
            switch end - start {
            case 0:
                if dragging.contains(plain[start - 1]), saysWhereTo(end) { return true }
                return isASide && moves(plain[start - 1]) && (isTimeLed || Self.throwing.contains(plain[start - 1]))
            case 1: return moves(plain[start - 1]) && itAgain.contains(plain[start])
            default: return false
            }
        }

        /// "Para a direita", "to the right": where it is dragged to. "O da direita" is the thing, and "da esquerda" where it comes from.
        private func saysWhereTo(_ index: Int) -> Bool {
            ["para", "pra", "pro"].contains(plain[index]) || written[index].lowercased() == "à" || plain[index...].starts(with: ["to", "the"])
        }

        var startsUnnamed: Bool {
            var rest = self
            let wasTimeLed = rest.skipCourtesy(seeing: Self.timeLed).saw
            guard rest.skipPlacing(), let said = WindowPlace.said(in: plain, from: rest.start) else { return false }
            return said.isLed && !said.mayBeOverTheRest
                && rest.isUnnamed(upTo: said.words.lowerBound, isTimeLed: wasTimeLed, isASide: [.left, .right].contains(said.place))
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
            // `opens`: the verb, as written, when it is one that opens.
            var rest = self, orders: [Order] = [], opens: String?, keeps = false
            // "Safari embaixo?" asks about what somebody sees. "Põe o Safari embaixo?" is an order said with the voice going up.
            var isOrder = !isAskedBack
            var isTimeLed = rest.skipCourtesy(seeing: Self.timeLed).saw
            while rest.start < plain.count {
                let hasVerb = rest.skipPlacing()
                if hasVerb {
                    isOrder = true
                    opens = opening.contains(plain[rest.start - 1]) ? written[rest.start - 1] : nil
                    keeps = keeping.contains(plain[rest.start - 1])
                }
                guard let said = WindowPlace.said(in: plain, from: rest.start), let keys = said.place.keys(on: system) else { return nil }
                var end = said.words.lowerBound
                if opens != nil, said.isLed, let second = rest.secondOrder(endingAt: end) {
                    (end, keeps) = (second.afterTheName, keeping.contains(second.verb))
                }
                // "Coloca ele na direita", "arrasta pra esquerda", "agora põe na esquerda": the window in front. "Put it at the top" may be a line of a list.
                let isFront = hasVerb && said.isLed && !said.mayBeOverTheRest
                    && rest.isUnnamed(upTo: end, isTimeLed: isTimeLed, isASide: [.left, .right].contains(said.place))
                // "Snap Safari left", but not "Safari left", which may be news. "Keep the window on the top" is over all others.
                guard isOrder || [.left, .right].contains(said.place), said.isLed || hasVerb, isFront || end > rest.start, !(keeps && said.mayBeOverTheRest),
                      isFront || opens != nil || [.left, .right].contains(said.place) || !namesThings(rest.start..<end),
                      let subject = isFront ? .front : rest.subject(upTo: end, applications, isPlacing: hasVerb && opens == nil, openedWith: opens) else { return nil }
                orders.append(Order(application: subject.application, keys: keys))
                guard rest.goPast(said) else { return nil }
                while isOrder, let isDenied = rest.takesBack() {
                    rest.skipPlacing()
                    guard let other = WindowPlace.said(in: plain, from: rest.start), other.words.lowerBound == rest.start,
                          let keys = other.place.keys(on: system), rest.goPast(other) else { return nil }
                    if !isDenied { orders[orders.count - 1].keys = keys }
                }
                let courtesyThen = rest.skipCourtesy(seeing: Self.timeLed)
                guard courtesyThen.any || rest.start == plain.count || isOrder && isMarked[rest.start - 1] else { return nil }
                isTimeLed = courtesyThen.saw
            }
            return orders.isEmpty ? nil : orders
        }

        /// Skips the placing verb, as said or as heard as a first person next to a place.
        @discardableResult
        private mutating func skipPlacing() -> Bool {
            guard start < plain.count, placingVerb(start) != nil else { return false }
            start += 1
            return true
        }

        /// "Abre o Notas e põe na direita", "open Notes and then put it on the right": the second order before the place, which names
        /// nothing that was not opened. Nil when what is before `end` is anything else.
        private func secondOrder(endingAt end: Int) -> (afterTheName: Int, verb: String)? {
            var at = end - 1
            while at > start, itAgain.contains(plain[at]) || windows.contains(plain[at]) || articles.contains(plain[at]) { at -= 1 }
            guard at > start, let verb = placingVerb(at) else { return nil }
            at -= 1
            if at > start, ["depois", "then"].contains(plain[at]) { at -= 1 }
            guard at > start, ["e", "and"].contains(plain[at]) else { return nil }
            return (at, verb)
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
        "arraste", "arrastar", "abre", "abra", "abrir", "put", "place", "snap", "send", "tile", "drag", "open", "keep", "set", "throw",
    ]
    private static let opening: Set<String> = ["abre", "abra", "abrir", "open"]
    private static let dragging: Set<String> = ["arrasta", "arraste", "arrastar", "drag"]
    /// The ones that only move a window, said of "ele": "abre ele" and "passa ele" may be of something on the screen.
    private static let moving: Set<String> = dragging.union([
        "coloca", "coloque", "colocar", "poe", "ponha", "por", "bota", "bote", "botar", "joga", "jogue", "jogar", "deixa", "deixe", "deixar",
        "manda", "mande", "mandar", "move", "mova", "mover", "put", "throw",
    ])
    private static let itAgain: Set<String> = ["ele", "ela", "it"]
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
    public static let menuTitles = ["Move & Resize", "Mover e Redimensionar"]
    public var itemTitles: [String] {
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
    /// window, and moving it does not. False when both failed, and nil when the person took the window on its way: it is left to them, and nothing was done.
    /// With a question of the system in front no menu is pressed (`mayPlaceWindow`), and whether the window may still be moved is for `moveWindow` to say.
    /// A menu bar is read item by item and no key follows it, so it may take longer than a command that has one.
    func place(_ app: AppRef, by menu: any MenuCommandPressing) async throws -> Bool? {
        let mayPress = await menu.mayPlaceWindow(of: app), movesFirst = await menu.movesWindowsFirst(of: app)
        if movesFirst {
            guard let isThere = await menu.moveWindow(of: app, to: self) else { return nil }
            if isThere {
                if !Task.isCancelled { _ = await menu.keepWindow(of: app, at: self, isThere: true) }
                return true
            }
        }
        guard !Task.isCancelled, mayPress || movesFirst else { return false }
        if mayPress, try await press(app, by: menu) {
            await menu.watchWindow(of: app, goingTo: self)
            return true
        }
        if mayPress, await menu.lastPlacementFailure() == .taken { return nil }
        guard let isThere = movesFirst || Task.isCancelled ? false : await menu.moveWindow(of: app, to: self) else { return nil }
        guard !Task.isCancelled else { return isThere }
        let isKept = await menu.keepWindow(of: app, at: self, isThere: isThere)
        return isThere || isKept
    }

    /// On Linux the shell moves the window with no key, and it alone knows of it from the first moment: the program takes from tenths of a second
    /// to a whole one to tell a reader of its window, its focus and its page, which none of that touches, and the person sees the window stand where
    /// it opened meanwhile.
    public static func isMovedByTheSystem(_ action: Action, on system: HostSystem = .current) -> Bool {
        if system == .linux, case let .press(combo) = action { WindowPlace(combo) != nil } else { false }
    }

    /// The item of the Window menu for this place. False when nothing was pressed.
    public func press(_ app: AppRef, by menu: any MenuCommandPressing) async throws -> Bool {
        try await menu.pressMenuItem(titledAnyOf: itemTitles, inSubmenuTitledAnyOf: Self.menuTitles, in: app, timeout: .milliseconds(800)) != .notPressed
    }

    /// An item that was pressed may do nothing, and a window may stop on its way: one that is not there is moved by itself. False when that failed too, and nil
    /// when nobody can tell or the person took it: that is not to have got there, and nothing more is done to it.
    public func check(_ app: AppRef, by menu: any MenuCommandPressing) async -> Bool? {
        let rests = await menu.windowRests(at: self, of: app)
        guard rests == false else { return rests }
        return Task.isCancelled ? nil : await menu.moveWindow(of: app, to: self)
    }
}
