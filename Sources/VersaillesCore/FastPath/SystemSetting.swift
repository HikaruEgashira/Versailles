import Foundation

/// What of the computer an app can change by itself: what it has a control for.
public enum SystemSettingKind: CaseIterable, Sendable, Hashable, Codable {
    case volume
}

/// Named system commands, like WindowsCommand. Only a whole local request may execute one.
package enum SystemSetting: Sendable, Equatable {
    case volume(Int)

    var kind: SystemSettingKind {
        switch self {
        case .volume: .volume
        }
    }

    var key: String {
        switch self {
        case let .volume(value): "volume-\(value)"
        }
    }

    init?(key: String) {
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
        guard words.contains(where: things.contains) else { return nil }
        // Normalization removes signs, quotation marks and question marks.
        guard !original.contains(where: "−-?‘’'".contains) else { return nil }
        var rest = words[...]
        if rest.suffix(2) == ["por", "favor"] { rest = rest.dropLast(2) }
        if rest.last == "please" { rest = rest.dropLast() }
        // "volume 50", and nothing before it.
        if things.contains(rest.first ?? ""), rest.dropFirst().first.flatMap({ Int($0) }) != nil {
            return percentage(rest.dropFirst()).map(Self.volume)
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
