/// The words that say where a window goes, in Portuguese and in English. The one list of them: `WindowRequest` reads a whole request with it, and
/// `SpokenWindow` a sentence still being said.
extension WindowPlace {
    package struct Said: Equatable {
        package var place: WindowPlace
        /// Its first word ("na", "no canto", "at the") and the one after its last.
        package var words: Range<Int>
        /// "On the left", "em cima": said as a place. "Left", "top right": only the name of one.
        package var isLed: Bool
        /// "Em cima" and "no topo" may be of something ("do Notas"), and the words after them tell. A side and a corner are said whole.
        package var mayBeOfSomething: Bool
        /// "Deixa a janela em cima" and "keep it on the top" are said of a window over all others too.
        package var mayBeOverTheRest: Bool
    }

    /// The first place in `words`, normalized, from `start` on.
    package static func said(in words: [String], from start: Int = 0) -> Said? {
        guard start < words.count else { return nil }
        return (start..<words.count).lazy.compactMap { said(in: words, at: $0) }.first
    }

    /// Whether any word of `words` may be about a place.
    package static func mayBeSaid(in words: [String]) -> Bool { words.contains { across[$0] != nil || down[$0] != nil } }

    /// Whether `words` are the beginning of a place, or one: "na", "no canto", "in the top". "No meio" may go on as one.
    package static func mayBegin(with words: some Sequence<String>) -> Bool {
        words.allSatisfy { leading.contains($0) || down[$0] != nil || ["corner", "meio"].contains($0) }
    }

    private static func said(in words: [String], at start: Int) -> Said? {
        // "No canto direito" is not "direito" either.
        guard start == 0 || words[start - 1] != corner, let core = words[start...].firstIndex(where: { !leading.contains($0) }) else { return nil }
        let lead = words[start..<core], isCorner = lead.contains(corner)
        func next(_ index: Int, _ options: [[String]]) -> Int? { options.first { words[index...].starts(with: $0) }.map { index + $0.count } }

        if let isLeft = across[words[core]] {
            // "No canto direito de cima", "na direita embaixo".
            if let (isTop, end) = afterASide.lazy.compactMap({ option in next(core + 1, [option.words]).map { (option.isTop, $0) } }).first {
                return Said(place: WindowPlace(isLeft: isLeft, isTop: isTop), words: start..<(next(end, Self.corners) ?? end), isLed: !lead.isEmpty,
                            mayBeOfSomething: false, mayBeOverTheRest: false)
            }
            // One of two corners: which is for whoever asks to tell.
            guard !isCorner, next(core + 1, Self.corners) == nil else { return nil }
            return Said(place: isLeft ? .left : .right, words: start..<(core + 1), isLed: !lead.isEmpty, mayBeOfSomething: false, mayBeOverTheRest: false)
        }

        guard let isTop = down[words[core]] else { return nil }
        // "Embaixo" is "em baixo" in one word.
        let word = words[core], before = lead.last, isLed = !lead.isEmpty || word == "embaixo", isOfAPart = !parts.isDisjoint(with: lead)
        // "O link de cima", "o botão de baixo" and "lá em cima" are no place of a window.
        let isAdverb = ["cima", "baixo"].contains(word)
        if isAdverb, before != "em", !(before == "de" && (isCorner || isOfAPart)) { return nil }

        var side = core + 1
        while side < words.count, side - core <= 4, joining.contains(words[side]) { side += 1 }
        if side < words.count, let isLeft = across[words[side]] {
            return Said(place: WindowPlace(isLeft: isLeft, isTop: isTop), words: start..<(next(side + 1, Self.corners) ?? side + 1),
                        isLed: isLed, mayBeOfSomething: false, mayBeOverTheRest: false)
        }
        guard !isCorner else { return nil }
        let half = next(core + 1, Self.halves)
        let isPlace = switch word {
        case "cima", "baixo", "embaixo": true
        case "superior", "inferior": isOfAPart
        case "topo": ["no", "ao"].contains(before)
        // "On top" is over the others, and "the upper one" is something on the screen.
        case "top", "bottom": half != nil || before == "the" && lead.count > 1
        default: half != nil
        }
        guard isPlace else { return nil }
        let end = half ?? core + 1, isWhole = half != nil || isOfAPart || !screens.isDisjoint(with: words[end...].prefix(3))
        return Said(place: isTop ? .top : .bottom, words: start..<end, isLed: isLed,
                    mayBeOfSomething: true, mayBeOverTheRest: isTop && !isWhole)
    }

    /// How a step says it, read back by `WindowRequest`.
    package func said(english: Bool) -> String {
        switch self {
        case .left: english ? "on the left" : "na esquerda"
        case .right: english ? "on the right" : "na direita"
        case .top: english ? "at the top" : "em cima"
        case .bottom: english ? "at the bottom" : "embaixo"
        case .topLeft: english ? "in the top left corner" : "no canto superior esquerdo"
        case .topRight: english ? "in the top right corner" : "no canto superior direito"
        case .bottomLeft: english ? "in the bottom left corner" : "no canto inferior esquerdo"
        case .bottomRight: english ? "in the bottom right corner" : "no canto inferior direito"
        }
    }

    /// True on the left.
    private static let across = ["esquerda": true, "esquerdo": true, "left": true, "direita": false, "direito": false, "right": false]
    /// True at the top.
    private static let down = [
        "cima": true, "topo": true, "superior": true, "top": true, "upper": true,
        "baixo": false, "embaixo": false, "inferior": false, "bottom": false, "lower": false,
    ]
    private static let corner = "canto"
    private static let parts: Set<String> = ["metade", "parte", "lado"]
    private static let leading: Set<String> = Set([
        "na", "no", "a", "ao", "pra", "pro", "para", "da", "do", "de", "em", "o", "on", "to", "onto", "at", "in", "the", "side", "half", corner,
    ]).union(parts)
    /// Between "em cima" and "à direita".
    private static let joining: Set<String> = ["a", "ao", "na", "no", "da", "do", "de", "lado", "pra", "para", "on", "at", "to", "the"]
    private static let afterASide: [(words: [String], isTop: Bool)] = [
        (["superior"], true), (["em", "cima"], true), (["de", "cima"], true), (["no", "topo"], true), (["top"], true), (["at", "the", "top"], true),
        (["inferior"], false), (["embaixo"], false), (["em", "baixo"], false), (["de", "baixo"], false), (["bottom"], false), (["at", "the", "bottom"], false),
    ]
    private static let corners = [["corner"], ["quarter"]]
    private static let halves = [["half"], ["part"], ["side"]]
    private static let screens: Set<String> = ["tela", "monitor", "screen"]
}
