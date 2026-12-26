import Foundation
import Testing
import VersaillesPlatform
@testable import VersaillesCore
@testable import VersaillesRuntime

/// A sentence whose beginning ran at a pause must end as the same sentence said in one breath.
@Suite("A sentence read in pieces asks for the same as whole")
struct ReadInPiecesTests {
    struct Installed: FastPathApplicationResolving {
        static let names = ["Notas", "Mail", "Safari", "Calculadora", "Música", "GitHub", "YouTube", "Terminal", "Mapas", "Google Chrome", "Calendário", "Calculator", "Notes"]
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
                .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
        }
    }

    /// What the person is left with. `asked`: what this Mac does not do alone, in the words the model gets.
    struct Outcome: Hashable, CustomStringConvertible {
        var open: [String] = [], done: [String] = [], asked: [String] = []
        var description: String { "open \(open) done \(done) asked \(asked)" }
    }

    private static let engine = FastPathEngine(appResolver: Installed())

    /// Each text as a request of its own, in the order they come, as the session reads them.
    static func outcome(of texts: [String], locale: String) -> Outcome {
        var outcome = Outcome(), last: AppRef?
        for text in texts {
            var text = text
            // The whole sentence from its opening on: what it opens is the same app, already there.
            if let opened = last, let taken = OpeningTakenBack(text, opened: opened, locale: locale, fastPath: engine) {
                outcome.open.removeAll { $0 == opened.name }
                last = nil
                guard let request = taken.request else { continue }
                text = request
            }
            read(text, locale: locale, into: &outcome, last: &last)
        }
        return outcome
    }

    private static func read(_ text: String, locale: String, into outcome: inout Outcome, last: inout AppRef?) {
        let now = Date()
        let order = engine.asAnOrder(Transcript(id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now, updatedAt: now,
                                                providerID: "test", origin: .shortcut))
        func act(_ actions: [Action]) {
            for action in actions {
                if case let .openApplication(name) = action {
                    if !outcome.open.contains(name) { outcome.open.append(name) }
                    last = AppRef(bundleID: "com.example.\(name)", name: name, pid: 1)
                } else {
                    outcome.done.append("\((try? action.line) ?? "?") in \(last?.name ?? "front")")
                }
            }
        }
        if let windows = WindowRequest.actions(for: order.text, front: nil, applications: CitedApplicationFinder(applications: Installed(), openBundleIDs: { [] }), on: .mac) {
            return act(windows)
        }
        let decision = engine.evaluate(transcript: order, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        act(decision.actions)
        if let intent = decision.intent { outcome.done.append("\(intent)") }
        // The model gets it, after the first step. Most are orders of their own.
        if let rest = decision.remainder { return read(rest, locale: locale, into: &outcome, last: &last) }
        if decision.route != .local || decision.clarification != nil { outcome.asked.append(LiveSpeechTokens(order.text).words.joined(separator: " ")) }
    }

    private static func speech(_ text: String, isFinal: Bool = false, locale: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: isFinal, locale: locale, startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut)
    }

    /// With the shortcut held: the person paused after each of `cuts`.
    static func held(_ sentence: String, cuts: [String], locale: String) -> [String] {
        var live = LiveSpeechCoordinator(fastPath: engine, applicationNames: { Installed.names })
        var requests = cuts.flatMap { live.atThePause(speech($0, locale: locale)) }
        requests += live.ingest(speech(sentence, isFinal: true, locale: locale))
        return requests.compactMap {
            switch $0.kind {
            case let .immediate(order), let .clauseTurn(order), let .finalTurn(order), let .stop(order): order.text
            case let .corrected(_, final): "CORRECTED \(final)"
            case .deferred, .finalHandled: nil
            }
        }
    }

    /// Called by name: at the pause after `cut`, then the rest.
    static func called(_ sentence: String, cut: String, locale: String) -> [String]? {
        let rules = RequestAtAPause(fastPath: engine, applicationNames: { Installed.names }, locale: locale)
        guard rules.mayRun(cut) else { return nil }
        guard case let .request(rest, _) = rules.rest(of: cut, in: sentence) else { return [cut] }
        return [cut, rest]
    }

    /// Called by name, with no pause: each order runs as soon as it is over.
    static func whileSaid(_ sentence: String, pieces: [String], locale: String) -> [String] {
        let rules = RequestAtAPause(fastPath: engine, applicationNames: { Installed.names }, locale: locale)
        var ran: [String] = []
        for piece in pieces + [sentence] {
            while let order = rules.mayRunAlready(in: piece, after: ran) { ran.append(order) }
        }
        guard !ran.isEmpty else { return [sentence] }
        guard case let .request(rest, _) = rules.rest(of: ran.joined(separator: ", "), in: sentence) else { return ran }
        return ran + [rest]
    }

    /// The beginnings of `sentence`, after each word.
    static func pieces(of sentence: String) -> [String] {
        let said = LiveSpeechTokens(sentence)
        return said.words.indices.dropLast().map { said.text(of: 0..<($0 + 1)) }
    }

    static func readings(of sentence: String, locale: String) -> [(how: String, texts: [String])] {
        let pieces = pieces(of: sentence)
        var all: [(String, [String])] = [("while said", whileSaid(sentence, pieces: pieces, locale: locale)),
                                         ("held, at every word", held(sentence, cuts: pieces, locale: locale))]
        for (index, piece) in pieces.enumerated() {
            all.append(("held | \(piece) |", held(sentence, cuts: [piece], locale: locale)))
            for second in pieces[(index + 1)...] { all.append(("held | \(piece) | \(second) |", held(sentence, cuts: [piece, second], locale: locale))) }
            if let texts = called(sentence, cut: piece, locale: locale) { all.append(("called | \(piece) |", texts)) }
        }
        return all
    }

    /// What `sentence` means, whoever does it. Its beginning, up to where the model takes over, is as good: nothing of it was lost.
    private func check(_ sentence: String, _ locale: String, _ expected: Outcome) {
        let words = LiveSpeechTokens(sentence).words.joined(separator: " ")
        for (how, texts) in [("whole", [sentence])] + Self.readings(of: sentence, locale: locale) {
            let outcome = Self.outcome(of: texts, locale: locale)
            let isWhole = !outcome.asked.isEmpty && outcome.asked.allSatisfy { words.hasPrefix($0) }
            #expect(isWhole || outcome == expected, "\(how) \(texts)")
        }
    }

    @Test("another app in its place, or not", arguments: [
        ("abre o Notas, não o Safari", ["Notas"]), ("abre o Notas, não, o Safari", ["Safari"]), ("abre o Notas não o Safari", ["Safari"]),
        ("abre o Notas, na verdade o Safari", ["Safari"]), ("abre o Notas, não, o Safari e abre o Mail", ["Safari", "Mail"]),
        ("abre o Notas, não, abre o Safari e abre o Mail", ["Safari", "Mail"]), ("abre o Notas e abre o Mail, não, o Safari", ["Notas", "Safari"]),
        ("abre o Notas, não, deixa pra lá e abre o Mail", ["Mail"]), ("abre o Notas, deixa pra lá, abre o Mail", ["Mail"]),
        ("abre o Safari, não, não abre", []), ("abre o Notas, por favor", ["Notas"]),
        ("open Safari, not Mail", ["Safari"]), ("open Safari not Mail", ["Safari"]), ("open Safari, no, Mail", ["Mail"]),
        ("open Safari, no, Mail and open Notes", ["Mail", "Notes"]),
    ])
    func apps(sentence: String, open: [String]) {
        check(sentence, sentence.hasPrefix("open") ? "en-US" : "pt-BR", Outcome(open: open))
    }

    @Test("the side was not all", arguments: [
        "abre o Safari na direita do Notas", "abre o Safari na esquerda e o Notas na direita do Mail",
        "abre o Notas, não, na direita do Safari", "open Safari on the right of Mail",
    ])
    func besideAnother(sentence: String) {
        let locale = sentence.hasPrefix("open") ? "en-US" : "pt-BR", words = LiveSpeechTokens(sentence).words.joined(separator: " ")
        for (how, texts) in Self.readings(of: sentence, locale: locale) {
            #expect(Self.outcome(of: texts, locale: locale).asked == [words], "\(how) \(texts)")
        }
    }

    /// By then the window may be in the first place, or on its way there.
    @Test("another side in its place: the window ends there", arguments: [
        ("abre o Safari na direita, não, na esquerda", "Safari", "ctrl+fn+left"), ("abre o Safari na direita, aliás, em cima", "Safari", "window-top"),
        ("abre o Notas na esquerda e o Safari na direita, não, embaixo", "Safari", "window-bottom"),
        ("open Safari on the right, no, on the left", "Safari", "ctrl+fn+left"), ("abre o Safari na direita, não na esquerda", "Safari", "ctrl+fn+right"),
    ])
    func anotherSide(sentence: String, app: String, keys: String) {
        let locale = sentence.hasPrefix("open") ? "en-US" : "pt-BR"
        for (how, texts) in [("whole", [sentence])] + Self.readings(of: sentence, locale: locale) {
            let outcome = Self.outcome(of: texts, locale: locale)
            #expect(outcome.asked.isEmpty && outcome.done.last == "press \(keys) in \(app)", "\(how) \(texts) \(outcome)")
        }
    }

    @Test("New window orders run only once, at the end of the sentence", arguments: [
        "minimiza o Safari", "minimize the Safari window", "maximiza o Safari",
        "coloca a janela em tela cheia", "põe o Safari em tela cheia",
        "divide a tela entre o Safari e o Notas", "Safari de um lado e Notas do outro",
        "abre o Safari na esquerda e o Notas na direita",
    ])
    func windowOrdersAreNotDoneTwice(_ sentence: String) {
        let locale = sentence.hasPrefix("minimize") ? "en-US" : "pt-BR"
        let whole = Self.outcome(of: [sentence], locale: locale)
        let words = LiveSpeechTokens(sentence).words.joined(separator: " ")
        for (how, texts) in Self.readings(of: sentence, locale: locale) {
            let outcome = Self.outcome(of: texts, locale: locale)
            let isWhole = !outcome.asked.isEmpty && outcome.asked.allSatisfy { words.hasPrefix($0) }
            #expect(isWhole || outcome == whole, "\(how) \(texts): \(outcome) vs \(whole)")
        }
    }

    /// "O app do X" is X, and what comes after the place is asked for once, with the window already there.
    @Test("a place with the other ways to open and to go on", arguments: [
        ("abre o app do Safari na direita", Outcome(open: ["Safari"], done: ["press ctrl+fn+right in Safari"])),
        ("abre o aplicativo do Safari na esquerda e o Notas na direita",
         Outcome(open: ["Safari", "Notas"], done: ["press ctrl+fn+left in Safari", "press ctrl+fn+right in Notas"])),
    ])
    func placeAfterTheAppOf(sentence: String, expected: Outcome) {
        #expect(Self.outcome(of: [sentence], locale: "pt-BR") == expected)
        for (how, texts) in Self.readings(of: sentence, locale: "pt-BR") {
            let outcome = Self.outcome(of: texts, locale: "pt-BR")
            #expect(outcome == expected, "\(how) \(texts) \(outcome)")
        }
    }

    @Test("a place, then something else to do", arguments: [
        ("abre o Safari na direita e pesquisa gatos", "gatos"), ("abre o Notas na direita e escreve comprar pão", "comprar"), ("abre o Safari na esquerda e entra no gmail", "gmail"),
    ])
    func placeThenAnotherOrder(sentence: String, rest: String) {
        for (how, texts) in Self.readings(of: sentence, locale: "pt-BR") {
            let outcome = Self.outcome(of: texts, locale: "pt-BR")
            #expect(outcome.done.count(where: { $0.hasPrefix("press") }) <= 1 && outcome.open.count <= 1, "\(how) \(texts) \(outcome)")
            #expect((outcome.done + outcome.asked).count(where: { $0.contains(rest) }) == 1, "\(how) \(texts) \(outcome)")
        }
    }

    @Test func eachWindowInItsPlace() {
        check("abre o Safari na esquerda e o Notas na direita", "pt-BR",
              Outcome(open: ["Safari", "Notas"], done: ["press ctrl+fn+left in Safari", "press ctrl+fn+right in Notas"]))
    }

    /// Its side came after it was opened, or never: whatever takes its place finds it the same.
    @Test("the mind changes with the place half said", arguments: [
        ("abre o Notas na não o Safari", ["Safari"]), ("abre o Notas na, na verdade o Safari", ["Safari"]), ("abre o Notas na, deixa pra lá", []),
        ("abre o Notas no o Safari", ["Safari"]), ("open Safari on the, no, Mail", ["Mail"]),
    ])
    func halfAPlace(sentence: String, open: [String]) {
        check(sentence, sentence.hasPrefix("open") ? "en-US" : "pt-BR", Outcome(open: open))
    }

    @Test func aWindowTakenBack() {
        let sentence = "abre o Safari na esquerda, não, o Notas"
        for (how, texts) in Self.readings(of: sentence, locale: "pt-BR") {
            let outcome = Self.outcome(of: texts, locale: "pt-BR")
            #expect(outcome.open == ["Notas"] && outcome.asked.isEmpty, "\(how) \(texts)")
        }
    }

    @Test("the site or the app", arguments: [
        ("abre o GitHub, não o site", ["GitHub"], false), ("abre o GitHub no app, não o site", ["GitHub"], false),
        ("abre o GitHub e não o site", ["GitHub"], false), ("open GitHub, not the website", ["GitHub"], false),
        ("abre o GitHub, não o app, o site", [], true), ("abre o GitHub não o site", [], true), ("abre o GitHub no app o site", [], true),
    ])
    func sites(sentence: String, open: [String], site: Bool) {
        check(sentence, sentence.hasPrefix("open") ? "en-US" : "pt-BR", Outcome(open: open, done: site ? ["open-url https://github.com in front"] : []))
    }

    /// Both stay: the model gets the whole of it, with the app open.
    @Test func theAppAndTheSite() {
        let sentence = "abre o GitHub no app e no site"
        for (how, texts) in Self.readings(of: sentence, locale: "pt-BR") {
            let outcome = Self.outcome(of: texts, locale: "pt-BR")
            #expect(outcome.done.isEmpty && outcome.asked == ["abre o github no app e no site"], "\(how) \(texts)")
            #expect(texts.count == 1 || outcome.open == ["GitHub"], "\(how) \(texts)")
        }
    }

    @Test func whatIsAskedAfterItWasLeftIsForWhatWasThereBefore() {
        check("abre o Notas, não, deixa pra lá e escreve bom dia", "pt-BR", Outcome(done: ["type \"bom dia\" in front"]))
    }
}
