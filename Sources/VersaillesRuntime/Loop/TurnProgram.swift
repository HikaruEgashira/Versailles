import VersaillesCore

/// Tracks whether every completed action of a turn happened in one application without opening or creating
/// anything inside it, so "fecha ele" said next only quits the program when the person meant the program.
struct TurnProgram: Sendable {
    private var app: AppRef?
    private var mixed = false
    private var closed = false
    private var openedSomethingInside = false

    private static let openingRoles: Set<ElementRole> = [.link, .row, .cell, .tab, .menuItem, .menu, .popUpButton]
    private static let openingRawRoles: Set<String> = ["AXLink", "AXRow", "AXCell", "AXTab", "AXMenuItem", "AXMenu", "AXDockItem", "AXPopUpButton"]
    private static let openingButtonWords: Set<String> = [
        "novo", "nova", "abrir", "criar", "adicionar", "escrever", "compor", "ver",
        "new", "open", "create", "add", "compose", "view",
    ]
    private static let finderFolderKeys: Set<String> = ["a", "c", "d", "f", "g", "h", "i", "k", "l", "o", "r", "s", "u"]
    private static let tabWords: Set<String> = ["aba", "abas", "guia", "guias", "tab", "tabs"]

    static func isTabCloseRequest(_ request: String?) -> Bool {
        guard let request, ConfirmationCategoryPolicy.asksToCloseOrQuit(in: request) else { return false }
        return !tabWords.isDisjoint(with: PlainForm.words(request))
    }

    private static func isTextInput(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        return [.textField, .textArea, .comboBox].contains(element.role)
    }

    mutating func record(
        _ action: Action,
        resultApp: AppRef?,
        front: AppRef?,
        element: ScreenElement? = nil,
        system: HostSystem = .current,
        closesTab: Bool = false
    ) {
        let isBrowser = KnownApplications.isBrowser(front?.bundleID)
        switch action {
        case .wait:
            return
        case .openURL:
            openedSomethingInside = true
            return
        case let .openApplication(name):
            if name.lowercased().hasPrefix("shell:") || FastPathConfig.windowsSystemFolders.values.contains(name) {
                openedSomethingInside = true
                return
            }
            guard let opened = resultApp else { mixed = true; return }
            note(opened)
            return
        case let .activate(activated):
            note(activated)
            return
        case let .press(combo):
            if combo.isQuitCommand || closesTab {
                closed = true
                return
            }
            var context = TargetContext(app: front, element: element)
            context.system = system
            let meaning = combo.meaning(at: context)
            if combo.windowsCommand == nil && meaning.modifiers == [.command] && meaning.key == "w" && isBrowser {
                closed = true
                return
            }
            if meaning.key == "return" && (isBrowser || !Self.isTextInput(element)) {
                openedSomethingInside = true
                return
            }
            if meaning.modifiers.contains(.command) && ["t", "n", "o"].contains(meaning.key)
                || KnownApplications.isFileManager(front?.bundleID) && Self.opensFolderOrItem(meaning) {
                openedSomethingInside = true
                return
            }
        case .click, .performElementAction:
            if closesTab {
                closed = true
                return
            }
            if case let .click(_, _, count) = action, count >= 2 {
                openedSomethingInside = true
                return
            }
            guard let element,
                  !Self.openingRoles.contains(element.role),
                  !Self.openingRawRoles.contains(element.rawRole) else {
                openedSomethingInside = true
                return
            }
            let words = [element.title, element.label].compactMap { $0 }.flatMap(PlainForm.words)
            if words.isEmpty {
                openedSomethingInside = true
                return
            }
            if [.button, .image].contains(element.role) || ["AXButton", "AXImage"].contains(element.rawRole),
               !Self.openingButtonWords.isDisjoint(with: words) {
                openedSomethingInside = true
                return
            }
        case let .typeText(text, _), let .setValue(_, text):
            if text.contains(where: { $0.isNewline || $0 == "\u{0003}" }) && (isBrowser || !Self.isTextInput(element)) {
                openedSomethingInside = true
                return
            }
        case .moveMouse, .drag, .scroll:
            break
        }
        guard let target = resultApp ?? front else { mixed = true; return }
        note(target)
    }

    private static func opensFolderOrItem(_ combo: KeyCombo) -> Bool {
        if combo.modifiers == [.command] && combo.key == "down" { return true }
        if combo.modifiers == [.command, .option] && combo.key == "l" { return true }
        return combo.modifiers == [.command, .shift] && finderFolderKeys.contains(combo.key)
    }

    mutating func recordPlacement(in front: AppRef?) {
        guard let front else { mixed = true; return }
        note(front)
    }

    var single: AppRef? { mixed || closed || openedSomethingInside ? nil : app }

    private mutating func note(_ candidate: AppRef) {
        if let app {
            if !SessionCoordinator.sameApplication(app, candidate) { mixed = true }
        } else {
            app = candidate
        }
    }
}
