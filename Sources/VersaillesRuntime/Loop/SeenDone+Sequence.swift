import Foundation
import VersaillesCore

extension SeenDone {
    /// What a `setValue` or toggle request leaves a single control at, read back from the next screen.
    enum SettingTarget: Equatable, Sendable {
        case number(Double)
        case toggle(Bool)
    }

    enum NewItemShortcut: Sendable {
        case note, tab
    }

    static func newItemShortcut(_ action: Action) -> NewItemShortcut? {
        guard case let .press(combo) = action,
              combo.modifiers == [.command] || combo.modifiers == [.control] else { return nil }
        switch combo.key {
        case "n": return .note
        case "t": return .tab
        default: return nil
        }
    }

    /// Accepts `.openApplication`, `.openURL`, or a new-item shortcut following an `.openApplication`.
    static func isAllowedOpeningBatch(_ actions: [Action], after existing: [Action]) -> Bool {
        var hasApp = existing.contains { if case .openApplication = $0 { true } else { false } }
        for action in actions {
            switch action {
            case .openApplication:
                hasApp = true
            case .openURL:
                continue
            default:
                guard hasApp, newItemShortcut(action) != nil else { return false }
            }
        }
        return true
    }

    static func fullScreenGoal(of read: FastPathDecision) -> Bool? {
        guard case let .fullScreen(enter)? = read.intent else { return nil }
        return enter
    }

    static func isFullScreenDone(
        enter: Bool, act: RepeatedStepGuard.Worked, on before: AccessibilitySnapshot, leaving now: AccessibilitySnapshot
    ) -> Bool {
        isFullScreenAction(act, on: before, enter: enter)
            && now.elements.contains { VideosOnScreen.does($0, enter ? .leavingFullScreen : .fullScreen) }
    }

    static func isFullScreenAction(_ act: RepeatedStepGuard.Worked, on before: AccessibilitySnapshot, enter: Bool) -> Bool {
        guard act.byModel, !act.scene.isInDialog else { return false }
        let wanted: VideosOnScreen.Control = enter ? .fullScreen : .leavingFullScreen
        switch act.action {
        case let .click(.element(id), _, _), let .performElementAction(id, _):
            return before.elements.first { $0.id == id }.map { VideosOnScreen.does($0, wanted) } == true
        case let .press(combo):
            let isShortcut = combo.key == "f" && (combo.modifiers.isEmpty || combo.modifiers == [.command, .control])
            return isShortcut && before.elements.contains { VideosOnScreen.does($0, wanted) }
        default:
            return false
        }
    }

    /// Reads a single numeric slider order ("coloca o brilho em 80") or toggle order ("ativa o modo escuro").
    static func settingGoal(of request: Transcript) -> (name: [String], target: SettingTarget)? {
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: "?-−,;".contains) else { return nil }
        let raw = TextNormalizer.words(TextNormalizer.normalize(text))
        guard raw.count >= 3, raw.count <= 10, !["e", "and", "depois", "then"].contains(where: raw.contains) else { return nil }
        let verb = raw[0]
        let rest = Array(raw.dropFirst())
        if let parsed = numericSetting(verb: verb, rest: rest) { return parsed }
        return toggleSetting(verb: verb, rest: rest)
    }

    private static func numericSetting(verb: String, rest: [String]) -> (name: [String], target: SettingTarget)? {
        let setVerbs: Set<String> = [
            "coloca", "coloque", "colocar", "poe", "ponha", "bota", "bote", "muda", "mude",
            "ajusta", "ajuste", "deixa", "deixe", "define", "defina", "set", "change", "put", "adjust",
        ]
        let separators: Set<String> = ["em", "para", "pra", "no", "na", "to", "at"]
        guard setVerbs.contains(verb), let sep = rest.lastIndex(where: separators.contains), sep > 0, sep + 1 < rest.count else {
            return nil
        }
        let valueTokens = Array(rest[(sep + 1)...])
        guard let number = parseNumber(valueTokens) else { return nil }
        let name = rest[..<sep].filter { !settingFillers.contains($0) }
        guard !name.isEmpty else { return nil }
        return (name, .number(number))
    }

    private static func toggleSetting(verb: String, rest: [String]) -> (name: [String], target: SettingTarget)? {
        let onVerbs: Set<String> = ["ativa", "ative", "liga", "ligue", "marca", "marque", "habilita", "habilite", "enable", "check"]
        let offVerbs: Set<String> = ["desativa", "desative", "desliga", "desligue", "desmarca", "desmarque", "desabilita", "desabilite", "disable", "uncheck"]
        var on: Bool?
        var object = rest[...]
        if onVerbs.contains(verb) {
            on = true
        } else if offVerbs.contains(verb) {
            on = false
        } else if verb == "turn", let first = rest.first, ["on", "off"].contains(first) {
            on = first == "on"
            object = rest.dropFirst()
        }
        guard let on else { return nil }
        let name = object.filter { !settingFillers.contains($0) }
        guard !name.isEmpty else { return nil }
        return (name, .toggle(on))
    }

    private static func parseNumber(_ tokens: [String]) -> Double? {
        if tokens.count == 1 {
            if ["metade", "half"].contains(tokens[0]) { return 50 }
            if ["maximo", "max", "maximum"].contains(tokens[0]) { return 100 }
            return Double(tokens[0])
        }
        if tokens == ["por", "cento"] { return nil }
        if tokens.count == 2, ["percent", "cento"].contains(tokens[1]) { return Double(tokens[0]) }
        if tokens.count == 3, tokens[1] == "por", tokens[2] == "cento" { return Double(tokens[0]) }
        return nil
    }

    static func isSettingAction(
        _ act: RepeatedStepGuard.Worked, on before: AccessibilitySnapshot, name: [String], target: SettingTarget
    ) -> Bool {
        guard act.byModel, !act.scene.isInDialog else { return false }
        switch (target, act.action) {
        case let (.number(wanted), .setValue(id, raw)):
            guard let element = before.elements.first(where: { $0.id == id }),
                  element.role == .slider, matchesSetting(element, name: name),
                  let asked = Double(raw), abs(asked - wanted) <= 0.5 else { return false }
            return true
        case let (.toggle(wanted), .setValue(id, raw)):
            guard let element = before.elements.first(where: { $0.id == id }),
                  [.checkbox, .radio].contains(element.role), matchesSetting(element, name: name) else { return false }
            return parseToggle(raw) == wanted
        case let (.toggle, .click(.element(id), _, _)), let (.toggle, .performElementAction(id, _)):
            guard let element = before.elements.first(where: { $0.id == id }),
                  [.checkbox, .radio].contains(element.role), matchesSetting(element, name: name) else { return false }
            return true
        default:
            return false
        }
    }

    static func isSettingDone(
        name: [String], target: SettingTarget, act: RepeatedStepGuard.Worked,
        on before: AccessibilitySnapshot, leaving now: AccessibilitySnapshot
    ) -> Bool {
        guard isSettingAction(act, on: before, name: name, target: target) else { return false }
        let matches = now.elements.filter { element in
            let roleMatches = switch target {
            case .number: element.role == .slider
            case .toggle: [.checkbox, .radio].contains(element.role)
            }
            return roleMatches && matchesSetting(element, name: name)
        }
        guard matches.count == 1 else { return false }
        switch target {
        case let .number(wanted):
            guard let actual = matches[0].value.flatMap(Double.init) else { return false }
            return abs(actual - wanted) <= 0.5
        case let .toggle(wanted):
            let actual = matches[0].isSelected || parseToggle(matches[0].value ?? "") == true
            return actual == wanted
        }
    }

    private static func matchesSetting(_ element: ScreenElement, name: [String]) -> Bool {
        let words = [element.label, element.title].compactMap { $0 }
            .flatMap { TextNormalizer.words(TextNormalizer.normalize($0)) }
        return !name.isEmpty && Set(words).isSuperset(of: name)
    }

    private static func parseToggle(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "on", "yes": true
        case "0", "false", "off", "no": false
        default: nil
        }
    }

    private static let settingFillers: Set<String> = ["o", "a", "os", "as", "do", "da", "dos", "das", "the", "of"]
}
