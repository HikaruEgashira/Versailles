import Foundation

/// The assistant's own name as people say it, where that is far from how it is written. It is read by its sound, piece by
/// piece: "v", a vowel, "r", maybe a vowel, "s", and then one of two endings.
///
/// - "ver-SIGH", in French and in English, with no "l" and no "s" at the end. A recognizer that does not know the name
///   writes "Versai", "Varasai", "Vereci", "There's I" or "First eye". Many say it so in Portuguese: "Versay", "Rsay", "Vê sai".
/// - "ver-SA-lhes", in Portuguese, when the first or the last sound is heard as its neighbor: "Berçalhes", "Dersalles", "Versage".
///
/// "Versão", "versa", "verso", "várias", "verse" and "version" begin alike and end in neither. A first sound other than "v"
/// is taken only with the Portuguese ending: "Bercy", "Barsi" and "Warsi" are people and places. In two or three words, only
/// what recognizers wrote for real voices: "bars I go to" and "theirs I close" have the sound too. What people do say before
/// an order is not here, however close it sounds: "First I open the door", "For sales, call Ana", "Vê se sai".
public enum SpokenName {
    /// How it is written. What is here is about this name and no other: a phrase with another name has its own sounds.
    public static let written = "versailles"

    public enum Likeness: Hashable, Sendable {
        /// The whole sound, in letters that make no word: it is the name.
        case whole
        /// What could be something else: it is the name before a clear order.
        case loose
        /// Ends in "I", and a verb right after it may be what "I" does: "There's I close last".
        case subject
        /// Ends in a thing, and the order may be about it: "First eye, close it slowly".
        case thing
    }

    /// Whether one word, normalized, is the name as it is said.
    public static func likeness(of word: String) -> Likeness? {
        if let ending = ending(of: word, onset: "v") {
            if diphthongs.contains(ending) || isPortuguese(ending) { return .whole }
            return ["i", "y", "ie", "ey", "ei", "age", "ages", "agem", "ares"].contains(ending) || isClipped(ending) ? .loose : nil
        }
        if word.hasPrefix("be"), let ending = ending(of: word, onset: "b") {
            return isPortuguese(ending) ? .whole : isClipped(ending) ? .loose : nil
        }
        if let onset = ["d", "m"].first(where: { word.hasPrefix($0 + "e") }), let ending = ending(of: word, onset: onset) {
            return isPortuguese(ending) || isClipped(ending) ? .loose : nil
        }
        // Only a consonant was left of the first syllable, which makes no word: "Rsay", "Msay".
        guard let first = word.first, ["m", "r", "v"].contains(first), word.dropFirst().first == "s" else { return nil }
        let ending = String(word.dropFirst(2))
        return diphthongs.contains(ending) || isPortuguese(ending) ? .loose : nil
    }

    /// Whether one word, normalized, is the Portuguese name with only its "l" lost: "versais".
    static func isClippedName(_ word: String) -> Bool { ending(of: word, onset: "v").map(isClipped) == true }

    /// Whether two or three words in a row, normalized, are the name as recognizers split it: "there's I", "ver sai".
    public static func likeness(ofSplit words: [String]) -> Likeness? {
        guard words.count > 1, let last = words.last, let endings = split[words.dropLast().joined(separator: " ").filter { $0 != "'" }] else { return nil }
        return endings[last]
    }

    /// Whether `words`, all that was heard so far, may still become one of those.
    public static func maySplit(_ words: [String]) -> Bool {
        let heard = words.joined(separator: " ").filter { $0 != "'" }
        return split.keys.contains { $0 == heard || $0.hasPrefix(heard + " ") } || heard == "there"
    }

    /// The last word says "ai". "Vê sai" and "ver sai" with no pause are no sentence; "vê se sai" is, and "first I" too.
    private static let split: [String: [String: Likeness]] = [
        "theres": ["i": .subject], "there is": ["i": .subject],
        "vers": verse, "verse": verse, "first": ["eye": .thing, "sigh": .thing],
        "ver": ["sai": .loose, "sigh": .loose], "ve": ["sai": .loose], "v": ["sai": .loose],
    ]
    private static let verse: [String: Likeness] = [
        "i": .subject, "eye": .thing, "side": .thing, "sight": .thing, "sign": .thing, "si": .thing,
    ]

    /// "-alhes", "-alles", "-iles", "-ildes": an open vowel, an "l" of some kind, and the plural.
    private static func isPortuguese(_ ending: String) -> Bool {
        guard let vowel = ending.first, ["a", "i"].contains(vowel), ending.hasSuffix("es") else { return false }
        return ["l", "ll", "lh", "ld", "il", "ill"].contains(String(ending.dropFirst().dropLast(2)))
    }

    /// The same with the "l" lost.
    private static func isClipped(_ ending: String) -> Bool { ["ais", "ides", "ide", "eides"].contains(ending) }

    private static let diphthongs: Set<String> = ["ai", "aie", "ay", "aye", "igh", "ighe", "eye", "ail", "aille"]
    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]

    /// What follows the onset, a vowel, "r", maybe a vowel, and "s" in `word`; nil when it does not begin so.
    private static func ending(of word: String, onset: String) -> String? {
        guard word.hasPrefix(onset) else { return nil }
        var rest = word.dropFirst(onset.count)
        func take(_ letters: Set<Character>, upTo most: Int) -> Int {
            let taken = rest.prefix(while: letters.contains).prefix(most).count
            rest = rest.dropFirst(taken)
            return taken
        }
        guard take(vowels, upTo: 2) > 0, take(["r"], upTo: 2) > 0 else { return nil }
        let isOpen = take(vowels, upTo: 2) > 0
        if take(["s", "z"], upTo: 2) == 0 {
            // "Vereci": a "c" is this sound before these; "Vercy" is a place. Before an "a" it was a "ç", as in "Berçalhes".
            guard rest.first == "c", let next = rest.dropFirst().first,
                  isOpen && ["e", "i", "y"].contains(next) || next == "a" && isPortuguese(String(rest.dropFirst())) else { return nil }
            rest = rest.dropFirst()
        }
        return String(rest)
    }
}

/// "Claude", which recognizers write as words that sound the same ("cloud", "Claudy"). Put right only where the request
/// makes no sense without it: the whole of it opens or runs it, or types it in a terminal. What is dictated into a note or a
/// message begins otherwise, and is left as it is.
public enum ClaudeName {
    private static let name = #"(?<name>cloud|claudy|claud|claudê)(?<code>\s+code)?"#
    private static let terminal = #"(?<terminal>(?:(?:vai|vá|entra|entre)\s+(?:no|ao|para\s+o|pro)|abre\s+o|abra\s+o|no)\s+terminal\s*,?\s*(?:e\s+)?)?"#
    private static let start = #"^\s*(?:(?:agora|então|e)\s+)?"# + terminal
    private static let end = #"(?:\s+(?:no\s+terminal|na\s+direita|na\s+esquerda|em\s+tela\s+cheia|aqui|pra\s+mim|por\s+favor))*\s*[.!?]?\s*$"#
    private static let opening = start + #"(?:abre|abra|abrir|roda|rode|rodar|inicia|inicie|iniciar|chama|chame|chamar)\s+(?:o\s+)?"# + name
    /// "Fecha o Cloud", "close cloud": the program that is running, closed as the opening would open it.
    private static let closing = start + #"(?:fecha|feche|fechar|encerra|encerre|encerrar|close|quit|exit)\s+(?:o\s+|the\s+)?"# + name
    /// "Cloud Code" alone is its name too.
    private static let withCode = start + #"(?:(?:fecha|feche|mostra|mostre|vai\s+(?:pro|para\s+o)|volta\s+(?:pro|para\s+o))\s+(?:o\s+)?)?"#
        + #"(?<name>cloud|claudy|claud|claudê)(?<code>\s+code)"#
    private static let typing = start + #"(?:digita|digite|digitar|escreve|escreva)\s+"# + name
        + #"(?:\s*,?\s+e\s+(?:dá|aperta|aperte)\s+(?:o\s+)?enter)?"#

    /// Whether `text` has the shape of a request that could name Claude at all. Only then is it worth looking for a program
    /// called Claude: a request that cannot say it needs no list of the programs open.
    public static func mayName(in text: String) -> Bool {
        [opening, closing, withCode, typing].contains { match($0 + end, in: text) != nil }
    }

    /// `terminalInFront`: typing it means the program only there.
    public static func restored(in text: String, terminalInFront: Bool) -> String {
        for (pattern, isTyping) in [(opening, false), (closing, false), (withCode, false), (typing, true)] {
            guard let match = match(pattern + end, in: text),
                  !isTyping || terminalInFront || match.range(withName: "terminal").location != NSNotFound,
                  let name = Range(match.range(withName: "name"), in: text) else { continue }
            var written = text
            if let code = Range(match.range(withName: "code"), in: text) {
                written.replaceSubrange(code, with: text[code].replacingOccurrences(of: "code", with: "Code"))
            }
            written.replaceSubrange(name, with: "Claude")
            return written
        }
        return text
    }

    private static func match(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))?
            .firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }
}

/// "Enter" written as "Ender": the key, where the request is to press it.
public enum EnterKey {
    private static let pattern = #"^\s*(?:(?:agora\s+)?|(?:digita|digite|escreve|escreva)\s+.+?[\s,]+e\s+)"#
        + #"(?<verb>dá|da|dê|aperta|aperte|pressiona|pressione)\s+(?:(?:o|um)\s+)?(?<key>ender)\s*[.!]?\s*$"#

    public static func restored(in text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let verb = Range(match.range(withName: "verb"), in: text), let key = Range(match.range(withName: "key"), in: text)
        else { return text }
        var written = text
        written.replaceSubrange(key, with: "Enter")
        if text[verb].lowercased() == "da" { written.replaceSubrange(verb, with: text[verb].first == "D" ? "Dá" : "dá") }
        return written
    }
}
