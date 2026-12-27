import Foundation

/// Only the leading placements in a sentence. The session reads each one as an ordinary WindowRequest.
struct SpokenWindow {
    let segment: LiveSpeechSegment
    let application: FastPathApplication
    let start: Int
    /// Where the name of the application ends, and the place begins.
    let nameEnd: Int
    let end: Int
    /// Nil: only the beginning of a place was said ("abre o Notas na…"), enough to open the application.
    let place: WindowPlace?

    var isBegun: Bool { place == nil }
    /// Where the words that `segment` acts on end.
    var actedEnd: Int { isBegun ? nameEnd : end }

    /// For an application that this sentence opened already: only its place is left to do.
    func placing(from read: Int, in tokens: LiveSpeechTokens, isEnglish: Bool) -> LiveSpeechSegment? {
        place.map { LiveSpeechSegment(text: Self.order(placing: application, at: $0, isEnglish: isEnglish), words: Array(tokens.words[read..<end])) }
    }

    static func order(placing application: FastPathApplication, at place: WindowPlace, isEnglish: Bool) -> String {
        "\(isEnglish ? "put" : "põe") \(application.displayName) \(place.said(english: isEnglish))"
    }

    /// `isOver`: the person paused, or there is no more of it. Before that "em cima" waits, because "do Notas" may come after it.
    static func prefix(of text: String, using fastPath: FastPathEngine, isOver: Bool = false) -> [Self] {
        let tokens = LiveSpeechTokens(text), words = tokens.words
        guard let resolver = fastPath.appResolver, let first = words.first, opening.contains(first) else { return [] }
        var start = 0, result: [Self] = []
        while start < words.count {
            var name = start
            if opening.contains(words[name]) { name += 1 }
            while name < words.count, articles.contains(words[name]) { name += 1 }
            let said = WindowPlace.said(in: words, from: name), end = said?.words.upperBound ?? words.count
            // "Embaixo à…" may still be a corner.
            guard let said, isOver || !said.mayBeOfSomething || !WindowPlace.mayBegin(with: words[end...]) else {
                if let begun = begun(in: tokens, from: start, name: name, isEnglish: first == "open", resolver) { result.append(begun) }
                break
            }
            guard end == words.count || LiveSpeechSegmenter.connectors.contains(words[end]) || tokens.tokens[end - 1].punctuationAfter else { break }
            let nameEnd = said.words.lowerBound
            guard said.isLed, nameEnd > name, let (app, order) = named(name..<nameEnd, in: tokens, from: start, resolver) else { break }
            result.append(Self(segment: LiveSpeechSegment(text: order + " " + tokens.text(of: nameEnd..<end)), application: app,
                               start: start, nameEnd: nameEnd, end: end, place: said.place))
            start = end
            while start < words.count, LiveSpeechSegmenter.connectors.contains(words[start]) { start += 1 }
        }
        return result
    }

    /// The stop that ends `text` right after its windows ("abre o Terminal na direita, para"): it is about them, and none is placed.
    /// Recognizers often leave the comma out, and "para" with nothing after it places nothing either way. "Pausa" names a player.
    static func stop(after text: String, using fastPath: FastPathEngine) -> LiveSpeechSegment? {
        let tokens = LiveSpeechTokens(text), words = tokens.words
        for start in words.indices.dropFirst().suffix(longestStop) where pauses.isDisjoint(with: words[start...]) && StopPhrases.onlyStops(tokens.text(from: start)) {
            var end = start
            while end > 0, LiveSpeechSegmenter.connectors.contains(words[end - 1]) { end -= 1 }
            guard end > 0, let last = prefix(of: tokens.text(of: 0..<end), using: fastPath, isOver: true).last, !last.isBegun, last.end == end else { continue }
            return LiveSpeechSegment(text: tokens.text(from: start), words: Array(words[start...]))
        }
        return nil
    }
    private static let pauses: Set = ["pausa", "pausar", "pause"]
    /// In words: "por favor, pode parar agora".
    private static let longestStop = 6

    /// "Abriu terminal na direita", said to the assistant on purpose: when the whole sentence is only applications and the places of their
    /// windows, the verb was "abre". Never for a sentence still being said: "abriu o Notas na direita, eu pedi na esquerda" complains.
    static func withTheVerbHeardWrong(_ sentence: String, using fastPath: FastPathEngine) -> String {
        let tokens = LiveSpeechTokens(sentence)
        // "Abreu, o terminal na direita" calls somebody.
        guard let verb = tokens.tokens.first, ["abriu", "abreu", "abri"].contains(verb.word), !verb.punctuationAfter, !sentence.contains("?") else { return sentence }
        let asked = sentence.replacingCharacters(in: verb.range, with: sentence[verb.range].first?.isUppercase == true ? "Abre" : "abre")
        let end = (tokens.words.lastIndex { !["por", "favor", "please", "ta"].contains($0) } ?? 0) + 1
        let windows = prefix(of: LiveSpeechTokens(asked).text(of: 0..<end), using: fastPath, isOver: true)
        return windows.last?.end == end && windows.allSatisfy { !$0.isBegun } ? asked : sentence
    }

    /// The application called by the words in `range`, and the order that begins at `start` up to its name.
    private static func named(_ range: Range<Int>, in tokens: LiveSpeechTokens, from start: Int,
                              _ resolver: any FastPathApplicationResolving) -> (application: FastPathApplication, order: String)? {
        let name = range.lowerBound, last = range.upperBound - 1
        let end = !range.isEmpty && tokens.words[last] == "app" ? last : range.upperBound
        guard end > name else { return nil }
        let subject = tokens.text(of: name..<end), before = start < name ? tokens.text(of: start..<name) + " " : ""
        let after = end < range.upperBound ? " " + tokens.text(of: end..<range.upperBound) : ""
        if CommandGrammar.browserObjects.contains(TextNormalizer.normalize(subject)), resolver.application(wholeNamed: subject) == nil {
            // "Abre o navegador" opens the one of the system, and with another in front it is that one that goes to its place: the request says so whole.
            guard CommandGrammar.defaultBrowserObjects.contains(TextNormalizer.normalize(subject)) || resolver.isBrowserInFront() == false, let browser = resolver.defaultBrowser() else { return nil }
            return (browser, before + subject + after)
        }
        guard let app = resolver.application(wholeNamed: subject), resolver.tiedApplications(for: subject).isEmpty else { return nil }
        // Recognizers write "terminal": the session is told that it is a name.
        return (app, before + subject.prefix(1).uppercased() + subject.dropFirst() + after)
    }

    /// "Abre o app calculadora na": the name is whole, and only its place is still to come. "Abre o app calendário na" waits
    /// when another application is called so.
    private static func begun(in tokens: LiveSpeechTokens, from start: Int, name: Int, isEnglish: Bool,
                              _ resolver: any FastPathApplicationResolving) -> Self? {
        let words = tokens.words
        guard let place = words.indices.dropFirst(name + 1).first(where: { beginsAPlace(tokens, at: $0) }),
              WindowPlace.mayBegin(with: words[place...]),
              resolver.isApplicationNameContinued(tokens.text(of: name..<words.count)) != true,
              let (app, order) = named(name..<place, in: tokens, from: start, resolver) else { return nil }
        // Alone, "a calculadora" is no order, and "abre o meu terminal" is one that only a window request reads.
        let isRead = opening.contains(words[start]) && possessives.isDisjoint(with: words[start..<name])
        let text = isRead ? order : (isEnglish ? "open " : "abre ") + app.displayName
        return Self(segment: LiveSpeechSegment(text: text, words: Array(words[start..<place])), application: app,
                    start: start, nameEnd: place, end: words.count, place: nil)
    }

    private static func beginsAPlace(_ tokens: LiveSpeechTokens, at index: Int) -> Bool {
        let word = tokens.words[index]
        let next = index + 1 < tokens.words.count ? tokens.words[index + 1] : ""
        // "Abre o WhatsApp no…" may go on with the browser, work or a phone, and it is not that application then.
        return ["na", "embaixo"].contains(word) || tokens.written(index) == "à" || word == "no" && ["lado", "canto", "meio", "topo"].contains(next)
            || word == "em" && ["cima", "baixo"].contains(next) || ["on", "to", "at", "in"].contains(word) && next == "the"
    }

    /// Words said of a place before the side is. "Para" after an opening is the stop.
    static func onlyBeginsAPlace(_ words: [String]) -> Bool { words.first != "para" && WindowPlace.mayBegin(with: words) }

    private static let opening = ["abre", "abra", "abrir", "open"]
    private static let possessives: Set = ["meu", "minha", "my"]
    private static let articles = ["o", "a", "os", "as", "um", "uma", "do", "da", "the", "app", "aplicativo"] + possessives
}
