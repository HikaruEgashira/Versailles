import Foundation

/// Two orders said in one breath: "próxima aba e rola pra baixo", "fecha a aba, dá play".
///
/// Each reading of the grammar looks for its own words, and some find them in a longer sentence: the scroll at its end, the name of
/// a tab in all that follows "a aba". Whatever read the sentence, the order it leaves out would be lost with nobody told. So this
/// is asked of every order the grammar closes, and not of each kind of order.
extension FastPathEngine {
    /// Whether `decision` does one side of a joint of the sentence, or neither, where both sides are orders. `read`: what the
    /// grammar makes of a piece of it alone.
    func leavesAnOrderOut(_ decision: FastPathDecision, of transcript: Transcript, reading read: (Transcript) -> FastPathDecision) -> Bool {
        // What was read as compound took the two sides already, and what is written, or looked for, is whatever the person said.
        guard decision.route == .local, !decision.stop, decision.reason != .compositeCommand, !isMadeOfTheirWords(decision, in: transcript) else { return false }
        let stripped = Addressing.stripWake(normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config)
        let isCalled = transcript.isDeliberate || stripped.hasWakeWord
        return hasAJoint(LiveSpeechTokens(stripped.hasWakeWord ? stripped.originalRemainder ?? "" : transcript.text)) { text, words in
            var piece = transcript
            (piece.text, piece.origin, piece.isFinal) = (text, .shortcut, true)
            let order = read(piece)
            if order.stop { return Self.pauses.contains(words) ? false : nil }
            if Self.isWholeOrder(order) {
                // "Vai para 1 hora e 20 minutos": the rest of the same time.
                guard MediaCommands.length(words) == nil else { return nil }
                return order.actions.allSatisfy(decision.actions.contains) && (order.intent == nil || order.intent == decision.intent)
            }
            // In a room, only what this Mac does by itself is surely for it.
            return isCalled && Self.asksForSomething(words) ? false : nil
        }
    }

    /// Whether a sentence that was taken for talk of the room is two orders, each of which would be done if it were said alone.
    func isTwoOrders(_ transcript: Transcript, reading read: (Transcript) -> FastPathDecision) -> Bool {
        hasAJoint(LiveSpeechTokens(transcript.text)) { text, _ in
            var piece = transcript
            piece.text = text
            let order = read(piece)
            return !order.stop && Self.isWholeOrder(order) ? false : nil
        }
    }

    /// Whether an order ends and another begins at a joint of `said`, and one of the two is not done. `isDone`: nil for words that
    /// are no order.
    private func hasAJoint(_ said: LiveSpeechTokens, isDone: (_ text: String, _ words: [String]) -> Bool?) -> Bool {
        let joints = Self.joints(of: said), count = said.tokens.count
        func side(from start: Int, to end: Int) -> Bool? {
            start < end ? isDone(said.text(of: start..<end), Array(said.words[start..<end])) : nil
        }
        return joints.indices.contains { index in
            // Up to the joint and from it on, and only the clauses next to it: there may be a third.
            let starts = Set([0, index > 0 ? joints[index - 1].next : 0]), ends = Set([count, index + 1 < joints.count ? joints[index + 1].end : count])
            let before = starts.compactMap { side(from: $0, to: joints[index].end) }
            guard !before.isEmpty else { return false }
            let after = ends.compactMap { side(from: joints[index].next, to: $0) }
            return !after.isEmpty && !(before.contains(true) && after.contains(true))
        }
    }

    /// A text to write or to look for, or the whole name of an app or of a button: a joint inside of it joins nothing.
    private func isMadeOfTheirWords(_ decision: FastPathDecision, in transcript: Transcript) -> Bool {
        if decision.holdsTheirWords { return true }
        return decision.actions.contains { action in
            switch action {
            case .click: true
            // Some sites have what was searched in the path: "/fone-de-ouvido".
            case let .openURL(url): url.query != nil || hasSearched(TextNormalizer.words(TextNormalizer.normalize(url.lastPathComponent)), in: transcript)
            case .openApplication: grammar.wholeNameOpening(Array(body(of: transcript).words.dropFirst())) != nil
            default: false
            }
        }
    }

    private func hasSearched(_ page: [String], in transcript: Transcript) -> Bool {
        let said = LiveSpeechTokens(transcript.text).words
        return !page.isEmpty && said.indices.contains { said[$0...].starts(with: page) }
    }

    /// Where a clause ends and the next one begins: at a joining word, or after a comma or a stop.
    private static func joints(of said: LiveSpeechTokens) -> [(end: Int, next: Int)] {
        let tokens = said.tokens
        var joints: [(end: Int, next: Int)] = [], index = 1
        while index < tokens.count {
            // The dot of an address has no space after it.
            let isBroken = tokens[index - 1].punctuationAfter
                && said.text[tokens[index - 1].range.upperBound..<tokens[index].range.lowerBound].contains(where: \.isWhitespace)
            var next = index
            // Not the "e" of "e-mail", nor of the same word heard as two.
            while next + 1 < tokens.count, joining.contains(tokens[next].word), tokens[next + 1].word != "mail" { next += 1 }
            if isBroken || next > index, next < tokens.count { joints.append((index, next)) }
            index = max(next, index) + 1
        }
        return joints
    }

    /// An order that only the model can do: a verb and what it is about. "Olha só", "deixa eu ver" and "faz favor" only lead to one.
    private static func asksForSomething(_ words: [String]) -> Bool {
        let words = TextNormalizer.words(stripRequestLeadIns(words.joined(separator: " "))).drop { ["me", "nos", "tambem", "also"].contains($0) }
        guard words.count > 1, let verb = words.first, verb != "para", CalledByName.imperatives.contains(verb) else { return false }
        return !(calling.contains(verb) && words.dropFirst().allSatisfy(empty.contains))
    }

    private static let joining: Set<String> = ["e", "and", "depois", "then", "ai", "entao"]
    /// Alone they stop the assistant; after another order they are said of what plays.
    private static let pauses: Set<[String]> = [["pausa"], ["pause"]]
    private static let calling: Set<String> = [
        "olha", "olhe", "ve", "veja", "ver", "vai", "va", "deixa", "deixe", "escuta", "escute", "ouve", "faz", "faca", "ajuda", "ajude", "diz", "tenta",
        "look", "let", "listen", "do", "go", "try", "help", "keep", "watch", "say", "check",
    ]
    private static let empty: Set<String> = [
        "so", "eu", "ver", "aqui", "ai", "la", "favor", "um", "uma", "1", "o", "a", "seguinte", "me", "isso", "bem", "coisa", "nisso", "que", "se", "voce",
        "see", "here", "this", "it", "that", "on", "ahead", "the", "following", "again", "going",
    ]
}
