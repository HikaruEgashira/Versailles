import Foundation

/// What only the pause runs, never the middle of a sentence: known folders, pages of the settings, the sound and the tab beside this one.
extension RequestAtAPause {
    /// What this computer does for some words, with no model and no screen.
    struct Order: Hashable {
        var actions: [Action]
        var intent: ScreenIntent?
    }

    /// Whether `request` is one of those, and nothing goes on from its words: no longer name, no number, no amount. All of them have a sure way
    /// back, kept before they run (`WaysBack`), since what is said next may still make them wrong.
    func isWholeOrder(_ request: String) -> Bool {
        if opensTheSettings(request) { return true }
        guard !SpokenSentence.stopsInTheMiddle(request), let order = reading(request) else { return false }
        let words = TextNormalizer.words(TextNormalizer.normalize(request))
        return switch order.intent {
        case nil: opensAPlace(order.actions) ? !isContinued(words) : order.actions.count == 1 && TabCommands.isSwitchLine(try? order.actions[0].line)
        case .volume?, .mute?: words.count > 1 && !words.contains { Int($0) != nil }
        default: false
        }
    }

    /// "Os ajustes" alone may be the ones of any application, and "open System" half a name.
    private func opensTheSettings(_ request: String) -> Bool {
        let words = LiveSpeechTokens(request).words
        return words.count > 2 && words.contains { ["sistema", "system"].contains($0) } && opensOrMoves(request, opensSystemTools: true)
            // Where its window was is not kept.
            && SpokenWindow.prefix(of: SpokenImperatives.canonical(request), using: fastPath).isEmpty
    }

    /// A page of the settings, or a folder this computer knows by name.
    private func opensAPlace(_ actions: [Action]) -> Bool {
        let folders = fastPath.config.systemFolders.values
        switch actions.first {
        case let .openURL(url)?: return actions.count == 1 && (url.scheme == "x-apple.systempreferences" || folders.contains(url.absoluteString))
        case let .openApplication(name)?:
            if fastPath.system == .windows {
                return actions.count == 1 && (folders.contains(name) || FastPathConfig.windowsSystemFolders.values.contains(name)
                    || FastPathConfig.windowsSettingsPage(named: name) != nil)
            }
            // Its identifier, and not its name, is what a folder opens it by.
            return actions.count == 2 && name == CommandGrammar.fileManagerBundleID
        default: return false
        }
    }

    /// An installed application may have a longer name that begins so.
    private func isContinued(_ words: [String]) -> Bool {
        fastPath.isApplicationNameContinued(TextNormalizer.stripLeadingArticle(words.dropFirst().joined(separator: " "))) == true
    }

    /// What `text` alone does, all of it. Nil when a model or the screen has a part in it.
    func reading(_ text: String) -> Order? {
        let now = Date()
        // As overheard speech, for the same reason as `LiveSpeechCoordinator`: half a sentence is no request then.
        let decision = fastPath.evaluate(transcript: Transcript(id: UUID(), text: SpokenImperatives.canonical(text), isFinal: true, locale: locale, startedAt: now,
                                                                updatedAt: now, providerID: LiveSpeechCoordinator.clauseProviderID, origin: .openMicrophone),
                                         sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard decision.route == .local, !decision.stop, decision.clarification == nil, decision.remainder == nil,
              !decision.actions.isEmpty || decision.intent != nil, decision.actions.isEmpty || decision.intent == nil else { return nil }
        return Order(actions: decision.actions, intent: decision.intent)
    }

    /// The request said after `done`, one of those, in `sentence`. What follows may as well be a name, an amount, a condition or a denial:
    /// anything that is not surely a request of its own takes back what ran. The recognizer writes a comma at a pause, so a comma tells nothing.
    func rest(after done: String, in sentence: String, opened: Bool) -> Rest {
        let known = LiveSpeechTokens(done).words, order = reading(done), whole = reading(sentence)
        // A cough, and less of it was written this time.
        if known.starts(with: LiveSpeechTokens(sentence).words) || order != nil && whole == order { return .nothing }
        // What was to be done there must not land in another window.
        if !opened, order.map(isAnOpening) != false { return .request(sentence, continues: false) }
        let said = LiveSpeechTokens(sentence), words = said.words
        // "… um pouco" is one step of the sound, and two ran.
        if whole == nil, words.starts(with: known), words.dropFirst(known.count).allSatisfy(LiveSpeechCoordinator.softWords.contains) { return .nothing }
        // From the longest: "por favor" goes with what ran.
        for end in words.indices.dropFirst().reversed() where !LiveSpeechSegmenter.connectors.contains(words[end - 1]) {
            guard words[..<end].elementsEqual(known) || order != nil && reading(said.text(of: 0..<end)) == order else { continue }
            guard let next = words[end...].firstIndex(where: { !LiveSpeechSegmenter.connectors.contains($0) }) else { continue }
            if isARequest(said.text(from: next), isJoined: next > end) { return .request(said.text(from: end), continues: false) }
        }
        return .instead(sentence)
    }

    private func isAnOpening(_ order: Order) -> Bool {
        switch order.actions.first {
        case .openApplication?, .openURL?: true
        default: false
        }
    }

    /// `isJoined`: "e", "depois" or the like came before it.
    private func isARequest(_ text: String, isJoined: Bool) -> Bool {
        let hasVerb = LiveSpeechTokens(text).words.first.map(LiveSpeechSegmenter.actionVerbs.contains) == true
        if isJoined, hasVerb { return true }
        // "Documentos" alone opens the folder, and here it may be the end of a name.
        guard let order = reading(text) else { return false }
        return hasVerb || !isAnOpening(order)
    }
}
