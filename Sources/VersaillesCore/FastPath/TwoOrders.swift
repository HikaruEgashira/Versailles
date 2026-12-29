import Foundation

/// Two orders said in one breath: "próxima aba e rola pra baixo", "fecha a aba, dá play".
///
/// Each reading of the grammar looks for its own words, and some find them in a longer sentence: the scroll at its end, the name of
/// a tab in all that follows "a aba". Whatever read the sentence, the order it leaves out would be lost with nobody told. So this
/// is asked once, of what the whole sentence was already decided to do: talk that was ignored and an order that was denied stay so.
extension FastPathEngine {
    /// Beyond these, the sentence is left as the grammar read it: this runs at each partial, and each piece takes a reading.
    static let mostJoints = 3, mostWords = 28

    /// What the sentence asks for, where `decision` leaves some of it out.
    enum LeftOut: Equatable {
        /// Every order is a scroll or a key, which need no new look at the screen: all of them, in the order said.
        case doHere([Action])
        case forTheModel
    }

    /// Nil unless `decision` does one of the orders of the sentence, or none, where it has more. `read`: what the grammar makes of a
    /// piece of it alone. Each piece is read once.
    func leftOut(
        of decision: FastPathDecision, in transcript: Transcript, on snapshot: AccessibilitySnapshot?, reading read: (Transcript) -> FastPathDecision
    ) -> LeftOut? {
        guard decision.route == .local, !decision.stop else { return nil }
        let stripped = Addressing.stripWake(normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config)
        let said = LiveSpeechTokens(stripped.hasWakeWord ? stripped.originalRemainder ?? "" : transcript.text)
        // A button clicked by its whole name: the "e" of "Salvar e voltar" joins nothing, one said outside of the name still does.
        let protected = RequestSpans(words: said.words, original: said.text, apps: appResolver, titles: Self.clickedNames(decision, on: snapshot))
        let joints = Self.joints(of: said, protected: protected)
        guard !joints.isEmpty, joints.count <= Self.mostJoints, said.tokens.count <= Self.mostWords, !isMadeOfTheirWords(decision, in: stripped.words, on: snapshot) else { return nil }
        if case .volume = decision.intent, MediaCommands.lowersVolumeUrgently(stripped.words) { return nil }
        let isCalled = transcript.isDeliberate || stripped.hasWakeWord
        var orders = 0, isOneLeft = false
        // Nil once an order is one that cannot be done here after another.
        var here: [Action]? = []
        for (start, end) in zip([0] + joints.map(\.next), joints.map(\.end) + [said.tokens.count]) {
            var piece = transcript
            piece.text = said.text(of: start..<end)
            let order = read(piece), words = Array(said.words[start..<end])
            // "… e minimiza a", "… e manda um e": a partial cut mid-order. It is no second order yet: handed to the model,
            // the final would be handed to it again.
            if end == said.tokens.count, words.last.map({ LiveSpeechSegmenter.nounMarkers.contains($0) || Self.joining.contains($0) }) == true {
                continue
            }
            let isDone: Bool
            if Self.isWholeOrder(order) {
                isDone = order.actions.allSatisfy(decision.actions.contains) && (order.intent == nil || order.intent == decision.intent)
                here = here.flatMap { needsNoNewLook(order) ? $0 + order.actions : nil }
            } else if Self.pauses.contains(words) || isCalled && Self.asksForSomething(words) {
                isDone = false
                here = nil
            } else {
                continue
            }
            orders += 1
            isOneLeft = isOneLeft || !isDone
        }
        guard orders > 1, isOneLeft else { return nil }
        return here.map(LeftOut.doHere) ?? .forTheModel
    }

    /// A scroll, a change of tab, a key that only moves around and minimizing the window: each is what it is whatever the one
    /// before it left on the screen, and none deletes, sends or confirms.
    private func needsNoNewLook(_ order: FastPathDecision) -> Bool {
        guard order.intent == nil, order.textPlacement == nil, order.actionItemKinds.isEmpty, !order.actions.isEmpty else { return false }
        let minimize = CommonCommand.minimizeWindow.keys(on: system)
        let tabs = TabCommands.actions(offset: 1) + TabCommands.actions(offset: -1)
        return order.actions.allSatisfy { action in
            switch action {
            case .scroll: true
            case let .press(combo):
                tabs.contains(action) || minimize.contains(combo) || combo.modifiers.isEmpty && LiveSpeechCoordinator.navigationKeys.contains(combo.key)
            default: false
            }
        }
    }

    /// A text to write or to look for, or the whole name of a tab on screen: a joint inside of it joins nothing.
    private func isMadeOfTheirWords(_ decision: FastPathDecision, in words: [String], on snapshot: AccessibilitySnapshot?) -> Bool {
        if decision.holdsTheirWords { return true }
        switch decision.intent {
        case let .tab(.named(name, _)), let .closeTab(name): if isShown(TextNormalizer.words(name), on: snapshot) { return true }
        default: break
        }
        return decision.actions.contains { action in
            switch action {
            // Some sites have what was searched in the path: "/fone-de-ouvido".
            case let .openURL(url): url.query != nil || Self.holds(TextNormalizer.words(TextNormalizer.normalize(url.lastPathComponent)), in: words)
            default: false
            }
        }
    }

    /// The names, as words, of the elements the decision clicks.
    private static func clickedNames(_ decision: FastPathDecision, on snapshot: AccessibilitySnapshot?) -> [[String]] {
        decision.actions.flatMap { action -> [[String]] in
            guard case let .click(.element(id), _, _) = action, let element = snapshot?.elements.first(where: { $0.id == id }) else { return [] }
            return [element.title, element.label].compactMap { $0.map { LiveSpeechTokens($0).words } }.filter { !$0.isEmpty }
        }
    }

    private func isShown(_ words: [String], on snapshot: AccessibilitySnapshot?) -> Bool {
        snapshot?.elements.contains { element in
            [element.title, element.label].contains { $0.map { Self.holds(words, in: LiveSpeechTokens($0).words) } == true }
        } == true
    }

    private static func holds(_ words: [String], in all: [String]) -> Bool {
        all.indices.contains { all[$0...].starts(with: words) }
    }

    /// Where a clause ends and the next one begins: at a joining word, or after a comma or a stop, and never between quotes.
    static func joints(of said: LiveSpeechTokens, protected: RequestSpans) -> [(end: Int, next: Int)] {
        let tokens = said.tokens
        var joints: [(end: Int, next: Int)] = [], index = 1
        while index < tokens.count {
            let between = said.text[tokens[index - 1].range.upperBound..<tokens[index].range.lowerBound]
            // The dot of an address has no space after it.
            let isBroken = tokens[index - 1].punctuationAfter && between.contains(where: \.isWhitespace)
            var next = index
            // Not the "e" of "e-mail", nor of the same word heard as two.
            while next + 1 < tokens.count, joining.contains(tokens[next].word), tokens[next + 1].word != "mail" { next += 1 }
            if isBroken || next > index, !protected.contains(index), !protected.contains(next) { joints.append((index, next)) }
            index = max(next, index) + 1
        }
        return joints
    }

    /// An order that only the model can do: a verb and what it is about. "Olha só", "deixa eu ver" and "faz favor" only lead to one.
    private static func asksForSomething(_ words: [String]) -> Bool {
        let words = TextNormalizer.words(stripRequestLeadIns(words.joined(separator: " "))).drop { ["me", "nos", "tambem", "also"].contains($0) }
        // "Para mim", "para eu ver", and to stop what moves is no order after one.
        guard words.count > 1, let verb = words.first, verb != "para", CalledByName.imperatives.contains(verb) else { return false }
        // "Deixa eu ler", "let me read", "deixa ver": said of what the person is about to do, whatever the verb.
        if ["deixa", "deixe", "let"].contains(verb), ["eu", "me", "ver"].contains(words.dropFirst().first) { return false }
        return !(calling.contains(verb) && words.dropFirst().allSatisfy(empty.contains))
    }

    private static let joining: Set<String> = ["e", "and", "depois", "then", "ai", "entao"]
    /// Alone they stop the assistant; after another order they are said of what plays.
    private static let pauses: Set<[String]> = [["pausa"], ["pause"]]
    private static let calling: Set<String> = [
        "olha", "olhe", "ve", "veja", "ver", "vai", "va", "deixa", "deixe", "escuta", "escute", "ouve", "faz", "faca", "ajuda", "ajude", "diz", "tenta",
        "look", "let", "listen", "go", "try", "help", "keep", "watch", "say", "check",
    ]
    private static let empty: Set<String> = [
        "so", "eu", "ver", "aqui", "ai", "la", "favor", "um", "uma", "1", "o", "a", "seguinte", "me", "isso", "bem", "coisa", "nisso", "que", "se", "voce",
        "see", "here", "this", "it", "that", "on", "ahead", "the", "following", "again", "going",
    ]
}
