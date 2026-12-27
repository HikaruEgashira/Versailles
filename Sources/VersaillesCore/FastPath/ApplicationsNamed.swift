import Foundation

public extension FastPathEngine {
    /// The installed applications that a name a model sends to be opened is for, by the rule of "abre X": one, those that
    /// answer to it equally well, or none. Never one that only sounds like it.
    func applications(named name: String) -> [FastPathApplication] {
        guard let appResolver else { return [] }
        let words = TextNormalizer.words(TextNormalizer.normalize(name))
        // "Aplicativo X" is X, unless some application is really called so.
        var asked = [(name: name, plain: words.joined(separator: " "))]
        if let bare = CommandGrammar.withoutApplicationNoun(words)?.joined(separator: " ") { asked.append((bare, bare)) }
        if let named = grammar.namedAfterApplicationOf(words) {
            if CommandGrammar.isOwned(named) { return grammar.applicationOwned(named).map { [$0] } ?? [] }
            asked = [(named.joined(separator: " "), named.joined(separator: " "))]
        }
        // A whole name first: "app Do Zero" is the Do Zero, whatever the two words together resemble.
        for (_, plain) in asked { if let app = appResolver.application(wholeNamed: plain) { return [app] } }
        for (name, plain) in asked {
            if CommandGrammar.isCommonWord(plain) {
                if let app = appResolver.application(wholeNamed: plain) { return [app] }
                continue
            }
            if let app = appResolver.resolveApplication(named: name) { return [app] }
            if appResolver.hasApplicationAlias(plain) { continue }
            let tied = appResolver.tiedApplications(for: name)
            if tied.count > 1 { return tied }
            if let alias = grammar.effectiveAppAliases[plain], let app = appResolver.resolveApplication(named: alias) { return [app] }
        }
        return []
    }

    /// `name` without the "app do" before it, as it was written: what is said when no application answers to it.
    func withoutApplicationOf(_ name: String) -> String {
        guard grammar.namedAfterApplicationOf(TextNormalizer.words(TextNormalizer.normalize(name))) != nil else { return name }
        return name.split(whereSeparator: \.isWhitespace).dropFirst(2).joined(separator: " ")
    }
}

extension CommandGrammar {
    /// The ones that may follow the name: "the Photoshop app".
    static let trailingApplicationNouns: Set<String> = ["app", "application", "program"]

    private static let leadingApplicationNouns = trailingApplicationNouns.union(["aplicativo", "aplicacao", "programa"])

    private static let prepositions: Set<String> = ["de", "do", "da", "dos", "das"]

    /// The X of "app de X", "programa do X": the preposition says which application, and is no part of the name. Nil for
    /// any other words.
    static func afterApplicationOf(_ words: [String]) -> [String]? {
        guard words.count > 2, leadingApplicationNouns.contains(words[0]), prepositions.contains(words[1]) else { return nil }
        return Array(words.dropFirst(2))
    }

    /// `afterApplicationOf`, unless an installed application is called so in whole (an "App da Lousa", a "Do Zero").
    func namedAfterApplicationOf(_ words: [String]) -> [String]? {
        guard let named = Self.afterApplicationOf(words),
              ![words, Array(words.dropFirst())].contains(where: {
                  appResolver?.application(wholeNamed: $0.joined(separator: " ")) != nil
              }) else { return nil }
        return named
    }

    private static let possessives: Set<String> = [
        "meu", "minha", "meus", "minhas", "seu", "sua", "seus", "suas", "nosso", "nossa", "nossos", "nossas",
        "teu", "tua", "teus", "tuas", "my", "your", "our", "his", "their",
    ]

    /// "Meu", "my app": whose it is and nothing else, which names no application.
    static func isOnlyWhose(_ words: [String]) -> Bool {
        guard let first = words.first, possessives.contains(first), words.count <= 2 else { return false }
        return words.dropFirst().allSatisfy(leadingApplicationNouns.contains)
    }

    /// "meu banco" after "app do": it says whose application it is, which is no name of one.
    static func isOwned(_ named: [String]) -> Bool { named.first.map(possessives.contains) ?? false }

    /// The application really called so, with the possessive or without it; never one that only resembles the words.
    func applicationOwned(_ named: [String]) -> FastPathApplication? {
        appResolver?.application(wholeNamed: named.joined(separator: " "))
            ?? appResolver?.application(wholeNamed: named.dropFirst().joined(separator: " "))
    }

    /// `words` without the one that says they name an application, before the name or after it; nil when none does.
    static func withoutApplicationNoun(_ words: [String]) -> [String]? {
        // The "app" of "whats app" is part of the name.
        guard words.count > 1, words.suffix(2) != ["whats", "app"] else { return nil }
        if leadingApplicationNouns.contains(words[0]) { return Array(words.dropFirst()) }
        if trailingApplicationNouns.contains(words[words.count - 1]) { return Array(words.dropLast()) }
        return nil
    }
}
