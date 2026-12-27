import Foundation

/// What of the computer an app can change by itself: what it has a control for.
public enum SystemSettingKind: CaseIterable, Sendable, Hashable, Codable {
    case volume, darkMode
}

/// Named system commands, like WindowsCommand. Only a whole local request may execute one.
package enum SystemSetting: Sendable, Equatable {
    case volume(Int)
    case darkMode(Bool)

    var kind: SystemSettingKind {
        switch self {
        case .volume: .volume
        case .darkMode: .darkMode
        }
    }

    var key: String {
        switch self {
        case let .volume(value): "volume-\(value)"
        case let .darkMode(on): on ? "dark-mode-on" : "dark-mode-off"
        }
    }

    init?(key: String) {
        if let setting = [Self.darkMode(true), .darkMode(false)].first(where: { $0.key == key }) {
            self = setting
            return
        }
        guard key.hasPrefix("volume-"), let value = Int(key.dropFirst(7)), (0...100).contains(value),
              key == "volume-\(value)" else { return nil }
        self = .volume(value)
    }

    private static let things = ["volume", "som", "sound"]
    private static let setVerbs = ["coloca", "coloque", "poe", "ponha", "bota", "bote", "deixa", "ajusta", "ajuste", "muda", "set", "change", "put"]
    /// Verbs of more or less: after one, "para" says where to stop.
    private static let moveVerbs = [["aumenta"], ["aumente"], ["sobe"], ["suba"], ["increase"], ["raise"], ["turn", "up"], ["diminui"], ["diminua"],
                                    ["abaixa"], ["abaixe"], ["baixa"], ["baixe"], ["reduz"], ["reduza"], ["decrease"], ["lower"], ["reduce"],
                                    ["turn", "down"]]

    static func request(_ words: [String], original: String) -> Self? {
        // Normalization removes quotation marks and question marks.
        guard !original.contains(where: "?‘’'".contains) else { return nil }
        var rest = words[...]
        if rest.suffix(2) == ["por", "favor"] { rest = rest.dropLast(2) }
        if rest.last == "please" { rest = rest.dropLast() }
        return appearance(rest) ?? volume(rest, original: original)
    }

    // MARK: - Light and dark

    private static let onVerbs = [["liga"], ["ligue"], ["ativa"], ["ative"], ["turn", "on"], ["switch", "on"], ["enable"], ["activate"]]
    private static let offVerbs = [["desliga"], ["desligue"], ["desativa"], ["desative"], ["turn", "off"], ["switch", "off"],
                                   ["disable"], ["deactivate"]]
    private static let chooseVerbs = [["coloca"], ["coloque"], ["poe"], ["ponha"], ["bota"], ["bote"], ["muda"], ["mude"], ["switch"], ["change"],
                                      ["set"], ["put"]]
    private static let removeVerbs = [["tira"], ["tire"]]
    private static let darkNames = [["modo", "escuro"], ["tema", "escuro"], ["dark", "mode"], ["dark", "theme"]]
    private static let lightNames = [["modo", "claro"], ["tema", "claro"], ["light", "mode"], ["light", "theme"]]
    /// What may follow without changing whose setting it is.
    private static let ofThisComputer: [[String]] = ["mac", "computador", "sistema", "windows", "pc"].flatMap { [["do", $0], ["no", $0]] }
        + ["mac", "computer", "system", "windows", "pc"].flatMap { [["on", $0], ["on", "my", $0], ["on", "the", $0]] }

    private static func appearance(_ words: ArraySlice<String>) -> Self? {
        // "turn dark mode off" is "turn off dark mode".
        var words = words
        if ["turn", "switch"].contains(words.first), let way = words.last, ["on", "off"].contains(way), words.count > 2 {
            words = [words[words.startIndex], way] + words.dropFirst().dropLast()
        }
        func object(after verbs: [[String]]) -> ArraySlice<String>? {
            guard let verb = verbs.first(where: { words.starts(with: $0) }) else { return nil }
            var rest = words.dropFirst(verb.count)
            while ["o", "the", "no", "do", "para", "pro", "to"].contains(rest.first) { rest = rest.dropFirst() }
            return rest
        }
        func isNamed(_ rest: ArraySlice<String>, _ names: [[String]]) -> Bool {
            names.contains { name in
                rest.starts(with: name) && (rest.count == name.count || ofThisComputer.contains(Array(rest.dropFirst(name.count))))
            }
        }
        for (verbs, on) in [(onVerbs, true), (offVerbs, false), (removeVerbs, false), (chooseVerbs, true)] {
            guard let rest = object(after: verbs) else { continue }
            if isNamed(rest, darkNames) { return .darkMode(on) }
            if isNamed(rest, lightNames) { return .darkMode(!on) }
        }
        return nil
    }

    // MARK: - Volume

    private static func volume(_ words: ArraySlice<String>, original: String) -> Self? {
        guard words.contains(where: things.contains) else { return nil }
        // Normalization drops the minus of a number.
        guard !original.contains(where: "-−".contains) else { return nil }
        var rest = words
        // "volume 50", and nothing before it.
        if things.contains(rest.first ?? ""), rest.dropFirst().first.flatMap({ Int($0) }) != nil {
            return percentage(rest.dropFirst()).map { .volume($0) }
        }
        // "turn the volume up to 80" is "turn up the volume to 80".
        if rest.first == "turn", let at = rest.firstIndex(where: { $0 == "up" || $0 == "down" }), at > rest.startIndex + 1 {
            rest = ["turn", rest[at]] + rest[(rest.startIndex + 1)..<at] + rest[(at + 1)...]
        }
        let move = moveVerbs.first { rest.starts(with: $0) }
        if let move {
            rest = rest.dropFirst(move.count)
        } else if setVerbs.contains(rest.first ?? "") {
            rest = rest.dropFirst()
        }
        if ["o", "the"].contains(rest.first) { rest = rest.dropFirst() }
        guard things.contains(rest.first ?? "") else { return nil }
        rest = rest.dropFirst()
        // After "aumenta", "em 10" is how much more, not where to stop.
        let places = move != nil ? ["para", "pra", "to"] : ["em", "no", "na", "para", "pra", "to", "at"]
        guard let place = rest.first, places.contains(place), let value = percentage(rest.dropFirst()) else { return nil }
        return .volume(value)
    }

    private static func percentage(_ amount: ArraySlice<String>) -> Int? {
        guard let first = amount.first else { return nil }
        if amount.count == 1 {
            if ["metade", "half"].contains(first) { return 50 }
            if ["maximo", "maximum", "max"].contains(first) { return 100 }
        }
        let unit = amount.dropFirst()
        guard unit.isEmpty || unit == ["por", "cento"] || unit == ["percent"],
              let value = Int(first), (0...100).contains(value) else { return nil }
        return value
    }
}
