import Foundation

/// How a brightness request changes the screen.
public enum BrightnessChange: Sendable, Equatable {
    case up, down
    /// From 0 to 100.
    case percent(Int)
}

/// What of the computer an app can change by itself: what it has a control for.
public enum SystemSettingKind: CaseIterable, Sendable, Hashable, Codable {
    case volume, brightness, darkMode, wifi
}

/// Named system commands, like WindowsCommand. Only a whole local request may execute one.
package enum SystemSetting: Sendable, Equatable {
    case volume(Int)
    case brightness(BrightnessChange)
    case darkMode(Bool)
    case wifi(Bool)

    var kind: SystemSettingKind {
        switch self {
        case .volume: .volume
        case .brightness: .brightness
        case .darkMode: .darkMode
        case .wifi: .wifi
        }
    }

    var key: String {
        switch self {
        case let .volume(value): "volume-\(value)"
        case .brightness(.up): "brightness-up"
        case .brightness(.down): "brightness-down"
        case let .brightness(.percent(value)): "brightness-\(value)"
        case let .wifi(on): on ? "wifi-on" : "wifi-off"
        case let .darkMode(on): on ? "dark-mode-on" : "dark-mode-off"
        }
    }

    init?(key: String) {
        let named: [Self] = [.brightness(.up), .brightness(.down), .darkMode(true), .darkMode(false), .wifi(true), .wifi(false)]
        if let setting = named.first(where: { $0.key == key }) {
            self = setting
            return
        }
        guard let dash = key.lastIndex(of: "-"), let value = Int(key[key.index(after: dash)...]),
              (0...100).contains(value) else { return nil }
        switch key {
        case "volume-\(value)": self = .volume(value)
        case "brightness-\(value)": self = .brightness(.percent(value))
        default: return nil
        }
    }

    static func request(_ words: [String], original: String) -> Self? {
        // Normalization removes quotation marks and question marks.
        guard !original.contains(where: "?‘’'".contains) else { return nil }
        var rest = words[...]
        if rest.suffix(2) == ["por", "favor"] { rest = rest.dropLast(2) }
        if rest.last == "please" { rest = rest.dropLast() }
        return toggle(rest) ?? level(rest, original: original)
    }

    // MARK: - On and off

    private static let onVerbs = [["liga"], ["ligue"], ["ativa"], ["ative"], ["turn", "on"], ["switch", "on"], ["enable"], ["activate"]]
    private static let offVerbs = [["desliga"], ["desligue"], ["desativa"], ["desative"], ["turn", "off"], ["switch", "off"],
                                   ["disable"], ["deactivate"]]
    /// Verbs that only choose an appearance: nothing is "put to" a Wi-Fi.
    private static let chooseVerbs = [["coloca"], ["coloque"], ["poe"], ["ponha"], ["bota"], ["bote"], ["muda"], ["mude"], ["switch"], ["change"],
                                      ["set"], ["put"]]
    /// "Tira o modo escuro": said of an appearance, not of a Wi-Fi.
    private static let removeVerbs = [["tira"], ["tire"]]
    private static let wifiNames = [["wi", "fi"], ["wifi"]]
    private static let darkNames = [["modo", "escuro"], ["tema", "escuro"], ["dark", "mode"], ["dark", "theme"]]
    private static let lightNames = [["modo", "claro"], ["tema", "claro"], ["light", "mode"], ["light", "theme"]]
    /// What may follow without changing whose setting it is.
    private static let ofThisComputer: [[String]] = ["mac", "computador", "sistema", "windows", "pc"].flatMap { [["do", $0], ["no", $0]] }
        + ["mac", "computer", "system", "windows", "pc"].flatMap { [["on", $0], ["on", "my", $0], ["on", "the", $0]] }

    private static func toggle(_ words: ArraySlice<String>) -> Self? {
        // "turn the Wi-Fi off" is "turn off the Wi-Fi".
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
        for (verbs, on) in [(onVerbs, true), (offVerbs, false)] {
            if let rest = object(after: verbs), isNamed(rest, wifiNames) { return .wifi(on) }
        }
        for (verbs, on) in [(onVerbs, true), (offVerbs, false), (removeVerbs, false), (chooseVerbs, true)] {
            guard let rest = object(after: verbs) else { continue }
            if isNamed(rest, darkNames) { return .darkMode(on) }
            if isNamed(rest, lightNames) { return .darkMode(!on) }
        }
        return nil
    }

    // MARK: - Volume and brightness

    private static let sounds = ["volume", "som", "sound"]
    private static let lights = ["brilho", "brightness"]
    private static let setVerbs = ["coloca", "coloque", "poe", "ponha", "bota", "bote", "deixa", "ajusta", "ajuste", "muda", "set", "change", "put"]
    /// Verbs of more or less: after one, "para" says where to stop.
    private static let raiseVerbs = [["aumenta"], ["aumente"], ["sobe"], ["suba"], ["increase"], ["raise"], ["turn", "up"]]
    private static let lowerVerbs = [["diminui"], ["diminua"], ["abaixa"], ["abaixe"], ["baixa"], ["baixe"], ["reduz"], ["reduza"],
                                     ["decrease"], ["lower"], ["reduce"], ["turn", "down"]]

    private static func level(_ words: ArraySlice<String>, original: String) -> Self? {
        guard words.contains(where: { sounds.contains($0) || lights.contains($0) }) else { return nil }
        // Normalization drops the minus of a number. The hyphen of "Wi-Fi" never gets here.
        guard !original.contains(where: "-−".contains) else { return nil }
        func setting(_ thing: String, _ value: Int) -> Self { lights.contains(thing) ? .brightness(.percent(value)) : .volume(value) }
        // "volume 50", and nothing before it.
        if let thing = words.first, sounds.contains(thing) || lights.contains(thing),
           words.dropFirst().first.flatMap({ Int($0) }) != nil {
            return percentage(words.dropFirst()).map { setting(thing, $0) }
        }
        // "turn the volume up to 80" is "turn up the volume to 80".
        var rest = words
        if rest.first == "turn", let at = rest.firstIndex(where: { $0 == "up" || $0 == "down" }), at > rest.startIndex + 1 {
            rest = ["turn", rest[at]] + rest[(rest.startIndex + 1)..<at] + rest[(at + 1)...]
        }
        let raise = raiseVerbs.first { rest.starts(with: $0) }, lower = lowerVerbs.first { rest.starts(with: $0) }
        let move = raise ?? lower
        if let move {
            rest = rest.dropFirst(move.count)
        } else if setVerbs.contains(rest.first ?? "") {
            rest = rest.dropFirst()
        }
        if ["o", "the"].contains(rest.first) { rest = rest.dropFirst() }
        let isScreen = rest.first == "screen"
        if isScreen { rest = rest.dropFirst() }
        guard let thing = rest.first else { return nil }
        rest = rest.dropFirst()
        let isBrightness = lights.contains(thing)
        guard isBrightness || !isScreen && sounds.contains(thing) else { return nil }
        if isBrightness, rest.starts(with: ["da", "tela"]) || rest.starts(with: ["do", "monitor"]) { rest = rest.dropFirst(2) }
        if isBrightness, move != nil, rest.isEmpty || ofThisComputer.contains(Array(rest)) {
            return .brightness(raise != nil ? .up : .down)
        }
        // After "aumenta", "em 10" is how much more, not where to stop.
        let places = move != nil ? ["para", "pra", "to"] : ["em", "no", "na", "para", "pra", "to", "at"]
        guard let place = rest.first, places.contains(place), let value = percentage(rest.dropFirst()) else { return nil }
        return setting(thing, value)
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
