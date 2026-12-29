import Foundation

/// Word ranges owned by a name or literal, in the coordinates of the reader's normalized words.
/// A boundary at the end of a range is free. A verb or a connector inside it never starts an order.
package struct RequestSpans: Sendable {
    let words: [String]
    private var ranges: [Range<Int>] = []
    private(set) var application: Range<Int>?
    private(set) var waitsForMore = false
    private(set) var keyVerb: Int?
    private let apps: (any FastPathApplicationResolving)?
    private let isStillSaid: Bool

    package func contains(_ word: Int) -> Bool { holds(word) || partsAName(word) }

    /// Inside a quote, a title, a dictation or the name an opening asks for. Cheap: it reads no catalog.
    func holds(_ word: Int) -> Bool { ranges.contains { $0.contains(word) } }

    /// "Mostra o Dr. | Play Studio": whether word `word` goes on an installed application's name, wherever it is said.
    /// Ask it only where a cut is about to be made, since each asking reads the catalog.
    private func partsAName(_ word: Int) -> Bool {
        guard let apps, word > 0, word < words.count else { return false }
        // Neither is a name parted from the "o aplicativo" that announces it.
        let last = Self.markers.contains(words[word - 1]) ? word : word - 1
        for start in 0...last {
            let minimum = max(2, word - start + 1), available = words.count - start
            let lengths = apps.applicationNameLengths(startingWith: words[start])
            if let lengths, !lengths.contains(where: { $0 >= minimum }) { continue }
            if isStillSaid, lengths?.contains(where: { $0 > available }) != false,
               apps.isApplicationNameContinued(words[start...].joined(separator: " ")) == true { return true }
            guard minimum <= available else { continue }
            for length in minimum...available where lengths?.contains(length) != false {
                if apps.application(wholeNamed: words[start..<(start + length)].joined(separator: " ")) != nil { return true }
            }
        }
        return false
    }

    static let pairs: [Character: Character] = ["\"": "\"", "“": "”", "‘": "’", "'": "'", "«": "»", "‹": "›", "„": "“", "「": "」", "『": "』", "`": "`"]
    static let quotes = Set(pairs.keys).union(pairs.values)
    private static let articles = ["o", "a", "the", "pro", "para", "to", "no", "na"]
    private static let markers = ["aplicativo", "app", "application"]
    private static let closing = ["fecha", "feche", "fechar", "close", "quit", "encerra", "encerre", "launch"]
    /// The verbs that open one thing of a list by its title: "volta" and "go" move what is already playing.
    private static let choosing = ["abre", "abra", "abrir", "open"]

    package init(words: [String], original: String?, apps: (any FastPathApplicationResolving)? = nil,
                 titles: [[String]] = [], partial: Bool = false) {
        self.words = words
        self.apps = apps
        isStillSaid = partial
        guard let first = words.first else { return }
        if let original, original.contains(where: Self.quotes.contains) {
            markQuotes(in: original, partial: partial)
        }
        for name in titles where name.count > 1 && name.count <= words.count {
            for start in words.indices where words[start...].starts(with: name) {
                ranges.append(start..<(start + name.count))
            }
        }
        if partial, DeniedOrder.isUnfinished(words) { waitsForMore = true }
        if let apps, words.count > 2 || partial, CompoundRequest.openingVerbs.contains(first) || Self.closing.contains(first) {
            var start = 1
            while start < words.count, Self.articles.contains(words[start]) || Self.markers.contains(words[start]) {
                start += 1
            }
            if start < words.count {
                if partial, apps.isApplicationNameContinued(words[start...].joined(separator: " ")) == true {
                    waitsForMore = true
                    ranges.append(start..<words.count)
                }
                for end in stride(from: words.count, through: start + 1, by: -1) {
                    guard end == words.count || CompoundRequest.connectors.contains(words[end])
                            || CompoundRequest.opensAnOrder(words, at: end) else { continue }
                    if apps.application(wholeNamed: words[start..<end].joined(separator: " ")) != nil {
                        application = start..<end
                        ranges.append(start..<end)
                        break
                    }
                }
            }
        }
        // Only the final turn can see the list and tell a title from an order after it. A stop waits for nothing.
        if partial, Self.choosing.contains(first), words.prefix(4).contains("video"),
           !words.suffix(3).contains(where: CompoundRequest.takingBack.contains) { waitsForMore = true }
        for marker in words.indices.dropFirst() where ["arquivo", "file"].contains(words[marker]) && !holds(marker) {
            // The file an opening asks for, wherever that opening is said in the sentence.
            guard let verb = words[..<marker].lastIndex(where: { !Self.articles.contains($0) }),
                  CompoundRequest.openingVerbs.contains(words[verb]) else { continue }
            let start = marker + 1
            let end = ranges.first(where: { $0.lowerBound == start })?.upperBound ?? words.indices.dropFirst(start + 1).first {
                CompoundRequest.connectors.contains(words[$0]) && CompoundRequest.opensAnOrder(words, at: $0)
            } ?? words.count
            ranges.append(start..<end)
            if partial && end == words.count { waitsForMore = true }
        }
        if FieldTypingRequest.typingVerbs.contains(first) {
            // A colon announces the literal text, including any sentence that looks like an order.
            if original?.split(whereSeparator: \.isWhitespace).first?.hasSuffix(":") == true {
                ranges.append(1..<words.count)
                return
            }
            // A sentence followed by a key ends a dictation. A comma belongs to the text.
            if let original, let verb = words.lastIndex(where: ["aperta", "aperte", "pressiona", "pressione", "press"].contains),
               verb > 1, !holds(verb) {
                let tokens = LiveSpeechTokens(original).tokens
                let i = tokens.count - words.count + verb
                if i > 0, i < tokens.count {
                    let gap = original[tokens[i - 1].range.upperBound..<tokens[i].range.lowerBound]
                    if gap.contains(where: ".!?…".contains), gap.last?.isWhitespace == true { keyVerb = verb }
                }
            }
            // "Digita ls e dá Enter": a connector and the verb of the key end the dictation, and the key is the last thing said (before
            // any courtesy).
            if keyVerb == nil, let original, let verb = self.keyVerbAfterConnector(words, original: original) {
                keyVerb = verb
            }
            // "Write hello and save": a separate imperative can follow the text, outside quotes.
            let next = words.indices.dropFirst(2).first { index in
                guard CompoundRequest.connectors.contains(words[index]), !holds(index) else { return false }
                let rest = words[(index + 1)...].drop(while: CompoundRequest.connectors.contains)
                guard let verb = rest.first, !holds(rest.startIndex) else { return false }
                return CalledByName.isVerbOfAnOrder(verb) || DirectWriteRequest.followUpWords.contains(verb)
            }
            ranges.append(1..<(next ?? keyVerb ?? words.count))
        }
    }

    /// Where the verb of a key said right after the dictation with a connector begins: "Digita ls e dá Enter", "digita ls e aperta enter",
    /// "type ls and press enter". Only when the key is the last thing said, before any courtesy: "digita ls e dá para todos" is text.
    private func keyVerbAfterConnector(_ words: [String], original: String) -> Int? {
        let said = Courtesy.without(original, isWhole: true).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = LiveSpeechTokens(said), heard = tokens.words
        guard heard.count > 2, heard.count == words.count else { return nil }
        // Between quotes what looks like a key is the text.
        guard !holds(heard.count - 1), !holds(heard.count - 2) else { return nil }
        // The key is the last word before the courtesy: "e dá enter", "e aperta o enter", "and press the enter key".
        var at = heard.count - 1
        if ["key", "tecla"].contains(heard[at]) { at -= 1 }
        guard at > 0, Self.keyNames.contains(heard[at]), let verbIndex = heard.lastIndex(where: Self.keyVerbs.contains),
              verbIndex > 1, verbIndex < at else { return nil }
        // Between the verb and the key only its article: "dá o enter", "aperta um enter".
        guard heard[(verbIndex + 1)..<at].allSatisfy({ ["o", "a", "um", "uma", "the", "key", "tecla"].contains($0) }),
              CompoundRequest.connectors.contains(heard[verbIndex - 1]), !holds(verbIndex) else { return nil }
        // The same words, in the same order, at the end of what was said.
        guard words.count - verbIndex <= 3 else { return nil }
        return verbIndex
    }

    /// Whether `words` end with a key joined to what comes before by a connector: "digita ls e aperta enter", "type ls and press enter".
    static func keyAfterConnector(_ words: [String]) -> Bool {
        guard words.count > 3, let at = keyNameIndex(in: words) else { return false }
        // The key is the last word, or the last before "key"/"tecla"; the verb before it is one of the key's, and before that a connector.
        let verb = keyVerbIndex(in: words, before: at)
        return verb.map { $0 > 1 && CompoundRequest.connectors.contains(words[$0 - 1]) } == true
    }
    private static let keyVerbs: Set<String> = ["da", "de", "aperta", "aperte", "pressiona", "pressione", "press", "hit", "tecla"]
    private static let keyNames: Set<String> = ["enter", "return", "tab", "esc", "escape"]

    private static func keyNameIndex(in words: [String]) -> Int? {
        var at = words.count - 1
        if ["key", "tecla"].contains(words[at]) { at -= 1 }
        guard at > 0, keyNames.contains(words[at]) else { return nil }
        return at
    }

    /// Where the verb before the key is, with only the key's article between them: "aperta enter", "dá o enter", "press the enter".
    private static func keyVerbIndex(in words: [String], before at: Int) -> Int? {
        let articles: Set<String> = ["o", "a", "um", "uma", "the"]
        var index = at - 1
        while index > 0, articles.contains(words[index]) { index -= 1 }
        return keyVerbs.contains(words[index]) ? index : nil
    }

    /// Pair delimiters before marking anything. A contraction such as "don't" neither opens nor closes a pair.
    private mutating func markQuotes(in text: String, partial: Bool) {
        let tokens = LiveSpeechTokens(text).tokens
        var word = 0, stack: [(close: Character, start: Int)] = []
        let dropped = tokens.count - words.count
        for i in text.indices where Self.quotes.contains(text[i]) {
            let mark = text[i], next = text.index(after: i)
            // "don't", "the Johns' folder": after a letter it opens nothing, and it closes only what was opened.
            if "'’".contains(mark), i > text.startIndex, text[text.index(before: i)].isLetter,
               next < text.endIndex && text[next].isLetter || stack.last?.close != mark { continue }
            while word < tokens.count, tokens[word].range.lowerBound < i { word += 1 }
            let at = max(0, word - dropped)
            if let open = stack.last, open.close == mark {
                ranges.append(open.start..<at)
                stack.removeLast()
            } else if let close = Self.pairs[mark] {
                stack.append((close, at))
            }
        }
        if partial, let open = stack.first {
            ranges.append(open.start..<words.count)
            waitsForMore = true
        }
    }
}
