import Foundation

/// What is said right after an opening that already ran, and takes it back: "abre o Notas… não, o Safari", "… deixa pra lá".
///
/// Only another app in its place, or nothing at all, does: "não fecha o Mail" and "aliás, cria uma nota" are about what comes next.
public enum OpeningTakenBack: Hashable, Sendable {
    case dropped
    /// Nothing in its place, and another request after that: "deixa pra lá e abre o Mail".
    case goneOn(to: String)
    /// The request without what was taken back.
    case replaced(by: String)

    /// What is left to do.
    public var request: String? {
        switch self {
        case .dropped: nil
        case let .goneOn(request), let .replaced(request): request
        }
    }

    /// Whether the person wants what was in front before it.
    public var goesBack: Bool { if case .replaced = self { false } else { true } }

    /// `text`: what was said after `opened` came, or the request from that opening on.
    public init?(_ text: String, opened: AppRef, locale: String, fastPath: FastPathEngine) {
        let said = LiveSpeechTokens(SpokenImperatives.canonical(text)), words = said.words
        let isEnglish = locale.hasPrefix("en")

        func application(in clause: String) -> FastPathApplication? { Self.application(in: clause, locale, fastPath) }
        /// How many words from `index` on correct what was said before them.
        func correction(at index: Int) -> Int {
            // "Abre o Notas no Safari" corrects nothing. "No o Safari" is how Apple's recognizer writes some "não, o Safari".
            if words[index] == "no", !isEnglish { return index + 1 < words.count && ["o", "a"].contains(words[index + 1]) ? 1 : 0 }
            if LiveSpeechCoordinator.correctionWords.contains(words[index]) { return 1 }
            return Self.corrections.contains { words[index...].starts(with: $0) } ? 2 : 0
        }
        func isTheOpened(_ application: FastPathApplication) -> Bool {
            application.bundleID == opened.bundleID || TextNormalizer.normalize(application.displayName) == TextNormalizer.normalize(opened.name)
        }
        func asksForTheSite(_ index: Int) -> Bool { Self.asksForTheSite(said, from: index, isOver: true, isEnglish: isEnglish) }
        func isDropped(_ text: String) -> Bool { RequestRefusal.takesBackWhatRan(text, isEnglish: isEnglish) }
        func isDropped(from index: Int) -> Bool { isDropped(said.text(from: index)) }
        /// "Não, deixa pra lá e escreve bom dia". "Não, abre o Safari" is no such thing: the Safari comes in its place.
        func goneOn(from start: Int) -> String? {
            guard let verb = words.indices.dropFirst(start + 1).first(where: {
                LiveSpeechSegmenter.actionVerbs.contains(words[$0])
                    && (LiveSpeechSegmenter.connectors.contains(words[$0 - 1]) || said.tokens[$0 - 1].punctuationAfter)
            }), let last = words[start..<verb].lastIndex(where: { !LiveSpeechSegmenter.connectors.contains($0) }),
                last < verb - 1 || !words[start...last].allSatisfy({ LiveSpeechCoordinator.correctionWords.contains($0) || RequestRefusal.waiting.contains($0) }),
                isDropped(said.text(of: start..<(last + 1))) else { return nil }
            return said.text(from: verb)
        }

        var start = words.firstIndex { !LiveSpeechSegmenter.connectors.contains($0) } ?? words.count
        guard start < words.count else { return nil }
        if Self.opens(words[start]) {
            guard let cut = (start + 1..<words.count).first(where: { correction(at: $0) > 0 || isEnglish && words[$0] == "not" || asksForTheSite($0) || isDropped(from: $0) || goneOn(from: $0) != nil }),
                  let first = application(in: said.text(of: start..<cut).trimmingConnectors()), isTheOpened(first) else { return nil }
            start = cut
        }
        if let request = Self.site(in: said, from: start, for: opened.name, isOver: true, locale: locale, fastPath: fastPath) {
            self = .replaced(by: request)
            return
        }
        if isDropped(from: start) {
            self = .dropped
            return
        }
        if let request = goneOn(from: start) {
            self = .goneOn(to: request)
            return
        }
        var next = start
        while next < words.count, case let length = correction(at: next), length > 0 { next += length }
        guard next > start, next < words.count else { return nil }
        // "Abre o Notas e não o Safari", "abre o Notas, não o Safari": the Notas it is.
        if next == start + 1, start > 0, !said.tokens[start].punctuationAfter, ["nao", "no"].contains(words[start]),
           ["e", "and"].contains(words[start - 1]) || words[start] == "nao" && said.tokens[start - 1].punctuationAfter { return nil }
        // "Não, pera, o Safari", and "ou melhor, o Safari" written as "ou melhor ou Safari".
        while next < words.count, RequestRefusal.waiting.contains(words[next]) || ["ou", "or"].contains(words[next]) {
            // "Não, para a música" is no app called Música.
            if StopPhrases.stopVerbs.contains(words[next]),
               !said.tokens[next].punctuationAfter || LiveSpeechSegmenter.startsStopClause(words, at: next) && words[next] == "para" { return nil }
            next += 1
        }
        guard next < words.count else { return nil }
        let hasVerb = Self.opens(words[next])
        // "Não abre o Safari" denies the next one, and "não, abre o Safari" takes back the one before.
        if hasVerb, ["nao", "no"].contains(words[next - 1]), !said.tokens[next - 1].punctuationAfter {
            // "Não, não abre": this one.
            guard words[(next + 1)...].allSatisfy(LiveSpeechCoordinator.softWords.contains) else { return nil }
            self = .dropped
            return
        }
        let verb = hasVerb ? "" : isEnglish ? "open " : "abre "
        let clause = said.text(of: next..<LiveSpeechSegmenter.clauseEnd(in: said, from: next))
        // With no verb only a whole name is one: "abre sim" would be read as the Mail.
        guard hasVerb || Self.isWholeName(clause, fastPath), let other = application(in: verb + clause), !isTheOpened(other) else { return nil }
        self = .replaced(by: verb + said.text(from: next))
    }

    /// The request for the site of the app `name`, when that is all that is said from `start` on: "não o app, o site", which Apple writes
    /// "no app o site" or "na o app o site". "Não, o site do banco" names something else. `isOver`: nothing may still come after it.
    static func site(
        in said: LiveSpeechTokens, from start: Int, for name: String, of: String = "do", isOver: Bool, locale: String, fastPath: FastPathEngine
    ) -> String? {
        let isEnglish = locale.hasPrefix("en")
        guard asksForTheSite(said, from: start, isOver: isOver, isEnglish: isEnglish),
              let url = fastPath.grammar.tabSite(TextNormalizer.words(TextNormalizer.normalize(name))),
              ["https", "http"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
        let request = isEnglish ? "open the website of \(name)" : "abre o site \(of) \(name)"
        let decision = fastPath.evaluate(transcript: heard(request, locale), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard decision.route == .local, decision.actions == [.openURL(url)], decision.clarification == nil else { return nil }
        return request
    }

    /// "Abre o Notas, não o Safari": what is said in `rest`, right after the opening, would put another in its place without the comma before it.
    /// `opening`: how it was said.
    static func onlyDeniesAnother(_ said: LiveSpeechTokens, _ rest: Range<Int>, opening: String?, opened: AppRef, locale: String, fastPath: FastPathEngine) -> Bool {
        guard rest.lowerBound > 0, let first = said.words[rest].firstIndex(where: { !LiveSpeechSegmenter.connectors.contains($0) }) else { return false }
        let between = said.text[said.tokens[rest.lowerBound - 1].range.upperBound..<said.tokens[rest.lowerBound].range.lowerBound]
        // "Not Mail" alone is read as "no, Mail" would be.
        let isNot = said.words[first] == "not" && first + 1 < rest.upperBound
        let alone = isNot ? "no " + said.text(of: (first + 1)..<rest.upperBound) : said.text(of: first..<rest.upperBound)
        return Self((opening ?? (locale.hasPrefix("en") ? "open " : "abre ") + opened.name) + between + said.text(of: rest), opened: opened, locale: locale, fastPath: fastPath) == nil
            && Self(alone, opened: opened, locale: locale, fastPath: fastPath) != nil
    }

    /// "Abre o GitHub, não o app, o site", "abre o Notas, não, o Safari", said in one breath: what is left to ask, as if the opening had run
    /// at a pause.
    public static func request(inWhole text: String, locale: String, fastPath: FastPathEngine) -> String? {
        let said = LiveSpeechTokens(SpokenImperatives.canonical(text)), words = said.words
        guard let start = words.firstIndex(where: { !LiveSpeechSegmenter.connectors.contains($0) }), opens(words[start]),
              RequestAtAPause.held(said.text, locale: locale) || !sites.isDisjoint(with: words) else { return nil }
        for cut in words.indices.dropFirst(start + 2) {
            let opening = said.text(of: start..<cut)
            guard let app = application(in: opening, locale, fastPath) else { continue }
            let opened = AppRef(bundleID: app.bundleID, name: app.displayName, pid: 0)
            if let taken = Self(said.text(from: start), opened: opened, locale: locale, fastPath: fastPath) { return taken.request }
            if LiveSpeechSegmenter.clauseEnd(in: said, from: cut) == words.count,
               onlyDeniesAnother(said, cut..<words.count, opening: opening, opened: opened, locale: locale, fastPath: fastPath) { return opening }
        }
        return saidAgain(said, from: start, locale: locale, fastPath: fastPath)
    }

    /// "Abre a Wikipédia, não, o site", "… não, o app", "… não, o Safari", with no program of the first name: nothing ran to be undone, so
    /// what is meant is asked at once. The first name is one short name, never a clause: "abre o Notas e escreve que não, o site caiu".
    private static func saidAgain(_ said: LiveSpeechTokens, from start: Int, locale: String, fastPath: FastPathEngine) -> String? {
        let words = said.words, isEnglish = locale.hasPrefix("en"), denials = isEnglish ? ["no", "not"] : ["nao", "no", "na"]
        guard let cut = words.indices.dropFirst(start + 2).first(where: { denials.contains(words[$0]) }) else { return nil }
        let article = ["o", "a", "os", "as", "the"].contains(words[start + 1]) ? words[start + 1] : nil
        let first = start + (article == nil ? 1 : 2)
        guard first < cut, cut - first <= 3, words[first..<cut].allSatisfy({ !notInAName.contains($0) }) else { return nil }
        let name = said.text(of: first..<cut).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        let of = article.map { $0.hasPrefix("a") ? "da" : "do" } ?? "de"
        if let request = site(in: said, from: cut, for: name, of: of, isOver: true, locale: locale, fastPath: fastPath) { return request }
        // "Abre a Wikipédia, não o Safari": the Wikipedia it is.
        guard words[cut] == (isEnglish ? "no" : "nao"), !said.tokens[cut - 1].punctuationAfter || said.tokens[cut].punctuationAfter else { return nil }
        var next = cut + 1
        while next < words.count, isEnglish ? ["it", "s", "its"].contains(words[next]) : said.written(next) == "é" { next += 1 }
        guard next < words.count else { return nil }
        let noun = ["o", "a", "the"].contains(words[next]) ? next + 1 : next
        if noun < words.count, apps.union(["programa", "program"]).contains(words[noun]),
           words[(noun + 1)...].allSatisfy(LiveSpeechCoordinator.softWords.contains) {
            return isEnglish ? "open the \(name) app" : "abre o app \(name)"
        }
        let verb = opens(words[next]) ? "" : isEnglish ? "open " : "abre "
        let clause = said.text(of: next..<LiveSpeechSegmenter.clauseEnd(in: said, from: next))
        // With no verb only a whole name is one; with it, "não abre o Safari" denies and "não, abre o Safari" asks.
        guard verb.isEmpty ? said.tokens[next - 1].punctuationAfter : isWholeName(clause, fastPath),
              application(in: verb + clause, locale, fastPath) != nil else { return nil }
        return verb + said.text(from: next)
    }

    private static let notInAName = LiveSpeechSegmenter.connectors.union(["nao", "no", "not", "que", "that"])

    private static func asksForTheSite(_ said: LiveSpeechTokens, from start: Int, isOver: Bool, isEnglish: Bool) -> Bool {
        let words = said.words
        guard let first = words[start...].firstIndex(where: { !LiveSpeechSegmenter.connectors.contains($0) }),
              let last = words.lastIndex(where: { !LiveSpeechCoordinator.softWords.contains($0) }), first < last, sites.contains(words[last]) else { return false }
        let before = words[first..<last], denials = isEnglish ? ["not"] : ["nao"]
        guard (denials + (isEnglish ? ["no"] : ["no", "na"])).contains(words[first]), before.allSatisfy((isEnglish ? englishWords : portugueseWords).contains) else { return false }
        // "No app, não o site": the app it is.
        // "No app e no site": both. "Não é o app, é o site" has no "and", whatever it looks like without the accent.
        if let app = before.lastIndex(where: apps.contains) {
            return !before[app...].contains(where: denials.contains)
                && (denials.contains(words[first]) || !(app..<last).contains { said.written($0) == "e" })
        }
        if isEnglish { return words[first] == "no" && !before.contains("not") }
        guard words[first] != "na" else { return false }
        // "Abre o YouTube no site" may still go on: "… do banco".
        if words[first] == "no" { return isOver && before.count == 1 }
        // "Abre o GitHub, não o site": the app it is, as with another app.
        // "É" is no "e": "não, é o site".
        return !(first..<last).contains { said.written($0) == "e" } && (first == 0 || said.tokens[first].punctuationAfter
            || words[first - 1] != "e" && !said.tokens[first - 1].punctuationAfter)
    }

    private static let sites: Set<String> = ["site", "website", "pagina"]
    /// "Ab": how Apple writes some "app".
    private static let apps: Set<String> = ["app", "aplicativo", "aplicacao", "application", "ab"]
    private static let portugueseWords = apps.union(["nao", "no", "o", "a", "na", "e", "em", "mas", "sim"])
    private static let englishWords = apps.union(["no", "not", "the", "but", "it", "is", "s", "i", "mean", "meant", "on", "in"])

    private static func heard(_ text: String, _ locale: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now, updatedAt: now,
                          providerID: LiveSpeechCoordinator.clauseProviderID, origin: .shortcut)
    }

    static func application(in clause: String, _ locale: String, _ fastPath: FastPathEngine) -> FastPathApplication? {
        if let window = SpokenWindow.prefix(of: clause, using: fastPath, isOver: true).first,
           window.end == LiveSpeechTokens(clause).words.count { return window.application }
        let decision = fastPath.evaluate(transcript: heard(clause, locale), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard decision.route == .local, decision.intent == nil, decision.actions.count == 1,
              case let .openApplication(name) = decision.actions[0] else { return nil }
        return fastPath.appResolver?.resolveExactApplication(named: name)
    }

    private static func isWholeName(_ clause: String, _ fastPath: FastPathEngine) -> Bool {
        let said = LiveSpeechTokens(clause)
        let start = said.words.firstIndex { !["o", "a", "os", "as", "um", "uma", "the"].contains($0) } ?? said.words.count
        let end = said.words.lastIndex { !LiveSpeechCoordinator.softWords.contains($0) }.map { $0 + 1 } ?? 0
        guard start < end else { return false }
        let name = said.text(of: start..<end).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        return fastPath.appResolver?.application(wholeNamed: name) != nil
    }

    private static func opens(_ word: String) -> Bool { ["abre", "abra", "abrir", "open"].contains(word) }

    /// Two words each.
    package static let corrections = [["quer", "dizer"], ["ou", "melhor"], ["na", "verdade"], ["i", "mean"], ["or", "rather"]]
}

private extension String {
    /// "Abre o Notas e… não, o Safari": without the "e".
    func trimmingConnectors() -> String {
        let said = LiveSpeechTokens(self)
        let end = said.words.lastIndex { !LiveSpeechSegmenter.connectors.contains($0) }.map { $0 + 1 } ?? 0
        return said.text(of: 0..<end)
    }
}
