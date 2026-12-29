import Foundation

/// Commands whose target is not on the screen: closing and quitting, going back to an app, and the ends of a page.
/// Their words name the target, so the choice of a screen item never sees them.
extension CommandGrammar {

    // MARK: - top and bottom

    private static let pageMoveVerbs: Set<String> = [
        "vai", "va", "volta", "volte", "voltar", "go", "desce", "desca", "sobe", "suba", "rola", "role", "scroll",
    ]
    private static let topWords: Set<String> = ["topo", "comeco", "inicio", "top", "beginning", "start"]
    private static let bottomWords: Set<String> = ["fim", "final", "rodape", "bottom", "end"]
    private static let pageWords: Set<String> = [
        "pagina", "tela", "documento", "lista", "conversa", "texto", "page", "screen", "document", "list",
        "conversation",
    ]

    /// "vai para o fim da página", "volta para o topo", "desce até o fim", "go to the bottom": Cmd and an arrow, or
    /// Home and End where that would open something (`pageEnd`). Nil for anything longer, so "vai para o fim da
    /// fila" is not one.
    func pageEndAction(words: [String], front: AppRef?) -> Action? {
        var rest = ArraySlice(Self.withoutCourtesy(words))
        guard let verb = rest.popFirst(), Self.pageMoveVerbs.contains(verb) else { return nil }
        if verb == "go", rest.first == "back" { rest = rest.dropFirst() }
        if rest.starts(with: ["all", "the", "way"]) { rest = rest.dropFirst(3) }
        guard let way = rest.popFirst(), ["para", "pra", "pro", "ate", "to"].contains(way) else { return nil }
        if way != "to", rest.first == "o" || rest.first == "ao" { rest = rest.dropFirst() }
        if rest.first == "the" { rest = rest.dropFirst() }
        guard let end = rest.popFirst(), Self.topWords.contains(end) || Self.bottomWords.contains(end) else { return nil }
        if let of = rest.first, ["da", "do", "of"].contains(of) {
            rest = rest.dropFirst()
            if let article = rest.first, ["a", "o", "the", "this"].contains(article) { rest = rest.dropFirst() }
            guard let place = rest.popFirst(), Self.pageWords.contains(place) else { return nil }
        }
        guard rest.isEmpty else { return nil }
        return Self.pageEnd(top: Self.topWords.contains(end), front: front)
    }

    /// In the file manager Cmd+Down opens the selected item and Cmd+Up leaves the folder: Home and End only scroll,
    /// and leave the selection alone. They also go when the app in front is unknown, because they open nothing.
    private static func pageEnd(top: Bool, front: AppRef?) -> Action? {
        let onlyScrolls = front.map { KnownApplications.isFileManager($0.bundleID) } ?? true
        let combo = onlyScrolls
            ? try? KeyCombo(key: top ? "home" : "end")
            : try? KeyCombo(key: top ? "up" : "down", modifiers: [.command])
        return combo.map(Action.press)
    }

    /// A page end repeated ("de novo") after another app took the front: the keys of the app in front now.
    static func repeated(_ action: Action, front: AppRef?) -> Action {
        guard KnownApplications.isFileManager(front?.bundleID), case let .press(combo) = action, combo.modifiers == [.command],
              ["up", "down"].contains(combo.key) else { return action }
        return pageEnd(top: combo.key == "up", front: front) ?? action
    }

    // MARK: - close and quit

    private static let closeVerbs: Set<String> = ["fecha", "feche", "fechar", "close"]
    private static let quitVerbs: Set<String> = ["encerra", "encerre", "encerrar", "quit"]
    /// Quit only with "do"/"da" after them ("sai do Safari").
    private static let leaveVerbs: Set<String> = ["sai", "saia", "sair"]
    private static let determiners: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "esse", "essa", "este", "esta", "the", "this", "that",
    ]
    private static let tabWords: Set<String> = ["aba", "guia", "tab"]
    private static let windowWords: Set<String> = ["janela", "window"]
    private static let appWords: Set<String> = ["app", "aplicativo", "programa", "application", "program"]

    private var closeWindowAction: Action? {
        (system == .mac ? try? KeyCombo(key: "w", modifiers: [.command]) : KeyCombo(.closeWindow)).map(Action.press)
    }

    private var quitAppAction: Action? {
        (system == .mac ? try? KeyCombo(key: "q", modifiers: [.command]) : KeyCombo(.quitApp)).map(Action.press)
    }

    private func isFront(_ app: FastPathApplication, snapshot: AccessibilitySnapshot?) -> Bool {
        guard let front = snapshot?.app.bundleID else { return false }
        return front.caseInsensitiveCompare(app.bundleID) == .orderedSame
    }

    private static func windowOfTarget(_ rest: [String]) -> [String]? {
        var target: [String]
        if rest.count >= 3, rest[0] == "janela", ["do", "da", "de"].contains(rest[1]) {
            target = Array(rest.dropFirst(2))
        } else if rest.count >= 3, rest[0] == "window", rest[1] == "of" {
            target = Array(rest.dropFirst(2))
        } else if rest.count >= 2, rest.last == "window" {
            target = Array(rest.dropLast())
        } else {
            return nil
        }
        while let first = target.first, determiners.contains(first), target.count > 1 { target.removeFirst() }
        if let first = target.first, appWords.contains(first), target.count > 1 { target.removeFirst() }
        if let last = target.last, appWords.contains(last), target.count > 1 { target.removeLast() }
        return target.isEmpty ? nil : target
    }
    /// Things of the screen a person closes. With one of them first, the request is about the screen, never an app.
    private static let screenThings: Set<String> = [
        "aviso", "avisos", "alerta", "alertas", "mensagem", "menu", "janela", "janelas", "aba", "abas", "guia",
        "guias", "painel", "popup", "pop", "dialogo", "caixa", "banner", "notificacao", "notificacoes", "anuncio",
        "propaganda", "modal", "barra", "busca", "pesquisa", "isso", "isto", "aquilo", "tudo", "message", "notice",
        "warning", "alert", "dialog", "box", "notification", "ad", "ads", "panel", "sidebar", "popover",
        "overlay", "search", "it", "all", "everything", "tab", "tabs", "window", "windows", "this", "that", "esse",
        "essa", "este", "esta",
    ]

    /// The one installed application that closing `name` means, by the rule of `closeCommand`. Nil when none, or more than one, answers to it.
    /// By ear too, whatever the verb: the caller takes it only for the program in front. Of two that sound alike, neither is sure.
    package func applicationSaidToClose(_ name: String) -> FastPathApplication? {
        // What `closeCommand` takes for a thing of the screen is no application here either.
        guard let head = name.split(separator: " ").first.map(String.init),
              !Self.screenThings.contains(head), !Self.tabWords.contains(head), !Self.windowWords.contains(head) else { return nil }
        // A word that also names a thing in sight ("a foto", "o mapa") is the program only by its whole name, as said.
        if RequestIntent.surfaceWords.contains(name) || Self.ordinaryWords.contains(name) || OpenMicrophoneFilter.screenThings.contains(name) {
            return appResolver?.application(wholeNamed: name)
        }
        if case let .one(app) = namedApplication(name, byEar: false) { return app }
        guard appResolver?.similarApplications(to: name).count == 1, case let .one(app) = namedApplication(name, byEar: true) else { return nil }
        return app
    }

    /// "fecha a calculadora", "sai do Safari", "quit X": the app comes to the front and gets Cmd+Q; one that is
    /// not running is only reported, never opened. "fecha a janela" and "fecha essa aba" are Cmd+W. Nil when the
    /// words are none of these, and the request goes on as before.
    func closeCommand(words: [String], original: String? = nil, snapshot: AccessibilitySnapshot? = nil) -> CommandMatch? {
        var rest = Self.withoutCourtesy(words)
        guard rest.count >= 2 else { return nil }
        let verb = rest.removeFirst()
        let closes = Self.closeVerbs.contains(verb)
        let quits: Bool
        if Self.leaveVerbs.contains(verb) {
            guard ["do", "da", "de"].contains(rest[0]) else { return nil }
            rest.removeFirst()
            quits = true
        } else {
            quits = Self.quitVerbs.contains(verb)
        }
        guard closes || quits else { return nil }
        rest = Self.strippingThisComputer(rest)
        while let first = rest.first, Self.determiners.contains(first), rest.count > 1 { rest.removeFirst() }
        if closes, rest.count == 1, Self.tabWords.contains(rest[0]),
           let combo = try? KeyCombo(key: "w", modifiers: [.command]) {
            return .local([.press(combo)])
        }
        if closes, rest.count == 1, Self.windowWords.contains(rest[0]), let close = closeWindowAction {
            return .local([close])
        }
        if rest.count == 1, Self.appWords.contains(rest[0]) {
            let frontBundle = snapshot?.app.bundleID ?? appResolver?.frontBundleID()
            let action = KnownApplications.isFileManager(frontBundle) ? closeWindowAction : quitAppAction
            return action.map { .local([$0]) }
        }
        if closes, let target = Self.windowOfTarget(rest) {
            switch namedApplication(target.joined(separator: " "), byEar: false) {
            case let .one(app):
                guard let close = closeWindowAction else { return nil }
                switch appResolver?.isApplicationRunning(bundleID: app.bundleID) {
                case true?:
                    return .local(isFront(app, snapshot: snapshot) ? [close] : [.openApplication(name: app.displayName), close])
                case false?:
                    return .clarify(.applicationNotRunning(name: app.displayName))
                case nil:
                    return nil
                }
            case let .several(heard, apps):
                return .clarify(.chooseApplication(heard: heard, apps))
            case .none:
                break
            }
        }
        if let first = rest.first, ["app", "aplicativo", "programa"].contains(first), rest.count > 1 {
            rest.removeFirst()
        }
        if rest.count > 1, Self.appWords.contains(rest.last ?? "") { rest.removeLast() }
        // "fecha o site do X": the site by its name.
        if closes, rest.count > 2, ["site", "website", "pagina"].contains(rest[0]), ["do", "da", "de"].contains(rest[1]) {
            rest.removeFirst(2)
        }
        guard let head = rest.first else { return nil }
        if Self.screenThings.contains(head) {
            return closes ? .decision(.unresolvedTarget) : nil
        }

        // "fecha" also closes things on the screen, so a name that only sounds like an app's is taken for one only
        // with a verb that quits.
        let named = namedApplication(rest.joined(separator: " "), byEar: quits)
        if closes {
            var application: FastPathApplication?
            if case let .one(app) = named { application = app }
            var isTied = false
            if case .several = named { isTied = tabSite(rest) == nil }
            if !isTied, let close = namedClose(rest, application: application, original: original, snapshot: snapshot) {
                return .intent(.close(close))
            }
        }
        switch named {
        case let .one(app):
            switch appResolver?.isApplicationRunning(bundleID: app.bundleID) {
            case true?:
                let isFiles = KnownApplications.isFileManager(app.bundleID)
                guard let action = isFiles ? closeWindowAction : quitAppAction else { return nil }
                return .local(isFront(app, snapshot: snapshot) ? [action] : [.openApplication(name: app.displayName), action])
            case false?:
                return .clarify(.applicationNotRunning(name: app.displayName))
            case nil:
                return nil
            }
        case let .several(heard, apps):
            return .clarify(.chooseApplication(heard: heard, apps))
        case .none:
            return namesSeveral(rest) ? .noMatch(.openEndedTask) : nil
        }
    }

    // MARK: - hide, minimize, full screen

    /// What the keys of the system do to a window, by the verb that asks for it.
    private static let windowVerbs: [String: CommonCommand] = {
        var verbs: [String: CommonCommand] = [:]
        for verb in ["esconde", "esconda", "esconder", "oculta", "oculte", "ocultar", "hide"] { verbs[verb] = .hideApp }
        for verb in ["minimiza", "minimizar", "minimize", "minimise"] { verbs[verb] = .minimizeWindow }
        for verb in ["maximiza", "maximizar", "maximize", "maximise"] { verbs[verb] = .maximizeWindow }
        return verbs
    }()

    /// "Esconde o Safari", "minimiza o Safari", "põe o Safari em tela cheia": that app comes to the front, and the keys of the system do the rest.
    /// Only a running app by its whole name; the rest ("esconde as fotos", "hide the comments", "maximiza o gráfico") is the model's, which sees
    /// the screen. So is a name that the window of another app shows too: in an editor "esconde o terminal" is its panel. Nil then.
    ///
    /// "Minimiza a tela", "põe a janela em tela cheia": the window in front.
    func windowCommand(words: [String], snapshot: AccessibilitySnapshot? = nil) -> CommandMatch? {
        guard let asked = Self.askedOfAWindow(words), let combo = asked.command.keys(on: system).first,
              asked.command == .hideApp || !isAskedBack else { return nil }
        // On the Mac this key takes a window out of full screen too: only the menu says which one it would do (`fillsTheScreen`).
        if asked.command == .maximizeWindow, system == .mac { return nil }
        if asked.isTheOneInFront { return .local([.press(combo)]) }
        guard let app = appResolver?.application(wholeNamed: asked.name.joined(separator: " ")),
              appResolver?.isApplicationRunning(bundleID: app.bundleID) == true else { return nil }
        if !asked.isSaidToBeAnApp, let snapshot, snapshot.app.bundleID != app.bundleID,
           Self.showsAPart(named: asked.name, of: snapshot) { return nil }
        return .local([.openApplication(name: app.displayName), .press(combo)])
    }

    fileprivate struct AskedOfAWindow {
        var command: CommonCommand
        var name: [String]
        var isSaidToBeAnApp = false
        /// "A janela do terminal": an app has one, and so does a panel for whoever says it.
        var isSaidToBeAWindow = false
        var isTheOneInFront = false
    }

    /// What "esconde o Safari", "hide the Safari app" and "put this window in full screen" are about, and whether they say that it is an app.
    fileprivate static func askedOfAWindow(_ words: [String]) -> AskedOfAWindow? {
        let said = strippingThisComputer(withoutCourtesy(words))
        var rest = said, command = rest.first.flatMap { windowVerbs[$0] }
        if command == nil, let object = filledUp(rest) { (rest, command) = (object, .maximizeWindow) } else if !rest.isEmpty { rest.removeFirst() }
        // "Minimize a janela" is the formal order of "minimiza", read elsewhere (`FormalOrder`), and never over sound.
        guard let command, let object = rest.first, !["minimize", "maximize"].contains(said.first) || !portuguese.contains(object) else { return nil }
        if command != .hideApp, namesTheWindowInFront(rest) { return AskedOfAWindow(command: command, name: [], isTheOneInFront: true) }
        var article: String?
        if let first = rest.first, ["o", "a", "os", "as", "the"].contains(first), rest.count > 1 { article = rest.removeFirst() }
        var asked = AskedOfAWindow(command: command, name: rest)
        func dropsFirst(_ said: Set<String>) { if asked.name.count > 1, said.contains(asked.name[0]) { asked.name.removeFirst(); asked.isSaidToBeAnApp = true } }
        func dropsLast(_ said: Set<String>) { if asked.name.count > 1, said.contains(asked.name[asked.name.count - 1]) { asked.name.removeLast(); asked.isSaidToBeAnApp = true } }
        dropsFirst(["app", "aplicativo", "programa"])
        dropsLast(["app", "application", "program"])
        // "A janela do Safari", "the Safari window".
        if command != .hideApp {
            if asked.name.count > 2, asked.name[0] == "janela", ["do", "da", "de"].contains(asked.name[1]) { asked.name.removeFirst(2); asked.isSaidToBeAWindow = true }
            if asked.name.count > 1, asked.name.last == "window" { asked.name.removeLast(); asked.isSaidToBeAWindow = true }
        }
        // "As fotos" and "the photos" are things shown, unless they are said to be an app.
        if !asked.isSaidToBeAnApp, !asked.isSaidToBeAWindow, let article, article != "o", article != "a" { return nil }
        return asked
    }

    private static let portuguese: Set<String> = [
        "o", "a", "os", "as", "esse", "essa", "este", "esta", "meu", "minha", "janela", "tela", "aplicativo", "programa",
    ]

    /// "Coloca essa janela em tela cheia", "make Safari full screen": what is to fill the screen.
    private static func filledUp(_ words: [String]) -> [String]? {
        var rest = MediaCommands.expandingFullScreen(words)
        guard let verb = rest.first, MediaCommands.putVerbs.contains(verb) || ["put", "make"].contains(verb) else { return nil }
        if ["mode", "modo"].contains(rest.last) { rest.removeLast() }
        guard let end = MediaCommands.wholeScreen.first(where: { rest.count > $0.count && rest.suffix($0.count).elementsEqual($0) }) else { return nil }
        rest.removeLast(end.count)
        while let last = rest.last, ["em", "na", "no", "modo", "in", "on", "to", "into", "the"].contains(last) { rest.removeLast() }
        rest.removeFirst()
        return rest
    }

    /// "A janela", "essa tela", "this window", "o aplicativo".
    private static func namesTheWindowInFront(_ words: [String]) -> Bool {
        var words = words[...]
        if words.count > 1, ["aqui", "here"].contains(words.last) { words.removeLast() }
        if words.count > 1, ["o", "a", "esse", "essa", "este", "esta", "meu", "minha", "the", "this", "my"].contains(words.first) { words.removeFirst() }
        return words.count == 1 && words.first.map(["janela", "tela", "window", "screen", "app", "aplicativo", "programa"].contains) == true
    }

    /// Whether the person sees in this window a tab, a panel or the title of a section with this whole name. A file in a
    /// list, a button, a link and a menu are something else.
    private static func showsAPart(named name: [String], of screen: AccessibilitySnapshot) -> Bool {
        let window = VisibleWindow(screen)
        return window.elements.contains { element in
            var names = [element.title, element.label]
            if element.role == .staticText { names.append(element.value) }
            guard names.contains(where: { $0.map { isPart($0, named: name) } == true }), window.shows(element) else { return false }
            let holders = window.holders(of: element).map(\.rawRole)
            guard !holders.contains(where: partOfSomethingElse.contains) else { return false }
            switch element.role {
            case .tab: return true
            case .radio: return holders.first == "AXTabGroup"
            // In a page only a heading is a title: a loose word of a text is a text of its own there.
            case .staticText: return !holders.contains("AXWebArea")
            case .group, .list, .scrollArea, .other: return !["AXWebArea", "AXWindow"].contains(element.rawRole)
            default: return false
            }
        }
    }

    /// "Terminal", "Terminal (⌃`)", "Painel do Terminal", "Terminal Panel".
    private static func isPart(_ written: String, named name: [String]) -> Bool {
        guard written.count <= 80 else { return false }
        var words = ArraySlice(TextNormalizer.words(TextNormalizer.normalize(ShortcutHint.removed(from: written))))
        if words.count > name.count, words.first.map(partWords.contains) == true {
            words = words.dropFirst().drop { ["de", "do", "da"].contains($0) }
        } else if words.count > name.count, words.last.map(partWords.contains) == true {
            words = words.dropLast()
        }
        return Array(words) == name
    }

    private static let partWords: Set<String> = ["aba", "guia", "painel", "secao", "tab", "panel", "pane", "section"]
    private static let partOfSomethingElse: Set<String> = [
        "AXRow", "AXCell", "AXButton", "AXLink", "AXMenu", "AXMenuBar", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton",
        "AXCheckBox", "AXTextField", "AXTextArea", "AXComboBox",
    ]

    // MARK: - folders

    /// The system's file manager, by the identifier that does not change with the language.
    public static let fileManagerBundleID = "com.apple.finder"

    /// The folders the file manager opens by a shortcut of its own (its Go menu). Pictures, Music and Movies have none, and
    /// open by their address (`FastPathConfig.macSystemFolders`).
    private static let folderShortcuts: [(names: Set<String>, key: String, modifiers: Set<Modifier>)] = [
        (["downloads", "download"], "l", [.command, .option]),
        (["documentos", "documents"], "o", [.command, .shift]),
        (["mesa", "area de trabalho", "desktop"], "d", [.command, .shift]),
        (["aplicativos", "aplicacoes", "apps", "applications"], "a", [.command, .shift]),
    ]

    /// "abre a pasta X", "open the X folder": a system folder opens in the file manager with its shortcut. Another
    /// folder is the planner's, which sees the screen; it is never an app of that name nor the choice of an item.
    /// Nil when no folder was asked for. On Windows the file manager has no such shortcuts: the folder itself opens,
    /// said with "pasta" or by its own name alone ("abre a lixeira", "open my videos").
    func folderNamed(rest: [String]) -> CommandMatch? {
        var name: ArraySlice<String>?
        if rest.count >= 2, rest[0] == "pasta" || rest[0] == "folder" {
            var taken = rest.dropFirst()
            if let of = taken.first, ["de", "da", "do", "das", "dos"].contains(of), taken.count > 1 {
                taken = taken.dropFirst()
            }
            name = taken
        } else if rest.count >= 2, rest.last == "folder" {
            name = rest.dropLast()
        }
        if system == .windows {
            if let opened = windowsFolder(name.map(Array.init) ?? rest, isBare: name == nil) {
                return .local([.openApplication(name: opened)])
            }
            return name == nil ? nil : .noMatch(.openEndedTask)
        }
        guard let name else { return nil }
        let spoken = Self.withoutPossessive(Array(name)).joined(separator: " ")
        // The file manager of Linux has no such shortcuts: the folder itself is what opens, by its name.
        if system == .linux {
            return isAskedBack ? .noMatch(.openEndedTask) : config.systemFolders[spoken].map { .local([.openApplication(name: $0)]) } ?? .noMatch(.openEndedTask)
        }
        if !isAskedBack, let address = config.systemFolders[spoken].flatMap(URL.init(string:)) { return .local([.openURL(address)]) }
        guard let folder = Self.folderShortcuts.first(where: { $0.names.contains(spoken) }),
              let combo = try? KeyCombo(key: folder.key, modifiers: folder.modifiers) else {
            return .noMatch(.openEndedTask)
        }
        return .local([.openApplication(name: Self.fileManagerBundleID), .press(combo)])
    }

    /// What the Windows folder `words` names opens, by its shell name; a leading possessive ("meus vídeos", "my
    /// music") is the person's own folder too. Said bare, the names of applications stay applications: "a música"
    /// is the Media Player and "as fotos" are Photos, and only "a pasta Música"/"a pasta Fotos" are folders.
    private func windowsFolder(_ words: [String], isBare: Bool) -> String? {
        let spoken = Self.withoutPossessive(words).joined(separator: " ")
        if isBare, Self.windowsBareFolderExclusions.contains(spoken) { return nil }
        return config.systemFolders[spoken] ?? FastPathConfig.windowsSystemFolders[spoken]
    }

    private static func withoutPossessive(_ words: [String]) -> [String] {
        words.count > 1 && ["meu", "minha", "meus", "minhas", "my"].contains(words[0]) ? Array(words.dropFirst()) : words
    }

    private static let windowsBareFolderExclusions: Set<String> = [
        "musica", "musicas", "music", "fotos", "imagens", "pictures", "images",
    ]

    // MARK: - settings

    /// The page of the settings of this system that `words` are the whole name of.
    func settingsPage(_ words: [String]) -> String? {
        system == .windows ? FastPathConfig.windowsSettingsPage(named: words.joined(separator: " "))
            : FastPathConfig.settingsSubject(of: words).flatMap { FastPathConfig.macSettingsPages[$0.joined(separator: " ")] }
    }

    /// What "as configurações de X" opens on the Mac: a page of the System Settings, or the settings window of an application,
    /// which there has the same key in all of them. Windows has no such key, and that request goes on to the model. So does one
    /// for a thing of that very name in the window in front ("Privacy settings" at the foot of a site): it may be the one meant.
    func macSettings(_ words: [String], on snapshot: AccessibilitySnapshot?) -> CommandMatch? {
        guard let subject = FastPathConfig.settingsSubject(of: words) else { return nil }
        let opened: [Action]
        if let page = settingsPage(words) {
            guard let address = URL(string: FastPathConfig.macSettingsScheme + page) else { return nil }
            opened = [.openURL(address)]
        } else if let application = appResolver?.application(wholeNamed: subject.joined(separator: " ")),
                  let key = try? KeyCombo(key: "comma", modifiers: [.command]) {
            opened = [.openApplication(name: application.displayName), .press(key)]
        } else {
            return nil
        }
        guard !isAskedBack else { return .noMatch(.openEndedTask) }
        let isInFront = snapshot?.elements.contains { element in
            [element.title, element.label, element.value].contains { name in
                name.flatMap { FastPathConfig.settingsSubject(of: TextNormalizer.words(TextNormalizer.normalize($0))) } == subject
            }
        }
        return isInFront == true ? .decision(.unresolvedTarget) : .local(opened)
    }

    // MARK: - back to an app

    private static let switchVerbs: Set<String> = [
        "volta", "volte", "voltar", "vai", "va", "muda", "mude", "mudar", "troca", "troque", "trocar", "retorna",
    ]

    /// "Voltar para casa", "vai pra casa": where people live, not the app called so, which takes an article.
    static func goesHome(_ words: [String]) -> Bool {
        words.count >= 3 && switchVerbs.contains(words[0]) && ["para", "pra"].contains(words[1]) && words[2] == "casa"
    }

    /// "volta para o X", "muda pro X", "switch to X", "go back to X": the app comes to the front. Followed by
    /// something else ("volta pro X e pausa a música") it is a compound request, split like "abre X e …". Nil
    /// when X is no app, and the words are read as before.
    func switchCommand(words: [String]) -> CommandMatch? {
        if Self.goesHome(words) { return .noMatch(.noMatch) }
        var rest = ArraySlice(words)
        var asOpening = false
        guard let verb = rest.popFirst() else { return nil }
        if verb == "switch" || verb == "go" {
            if rest.first == "back" || rest.first == "over" { rest = rest.dropFirst() } else if verb == "go" { return nil }
            guard rest.popFirst() == "to" else { return nil }
            if rest.first == "the" { rest = rest.dropFirst() }
        } else {
            guard Self.switchVerbs.contains(verb), let to = rest.popFirst(),
                  ["para", "pra", "pro", "ao"].contains(to) else { return nil }
            // "vai para o X" alone already opens as "abre X" does.
            asOpening = verb == "vai" && to == "para"
            if to == "para" || to == "pra", let article = rest.first, ["o", "a", "os", "as"].contains(article) {
                rest = rest.dropFirst()
            } else if to == "pro" || to == "ao", rest.first == "os" || rest.first == "as" {
                rest = rest.dropFirst()
            }
        }
        let object = Self.strippingThisComputer(Self.withoutCourtesy(Array(rest)))
        guard !object.isEmpty else { return nil }
        if let end = object.firstIndex(where: CompoundRequest.connectors.contains), end > object.startIndex {
            // "vai" and "go" keep their other reading when the first part is no app.
            switch namedApplication(object[..<end].joined(separator: " "), byEar: false) {
            case .one: return .noMatch(.compositeCommand)
            case .several, .none: break
            }
        }
        if asOpening { return nil }
        switch namedApplication(object.joined(separator: " "), byEar: true) {
        case let .one(app): return .local([.openApplication(name: app.displayName)])
        case let .several(heard, apps): return .clarify(.chooseApplication(heard: heard, apps))
        case .none: return nil
        }
    }

    // MARK: - pieces

    private enum NamedApplication {
        case one(FastPathApplication)
        case several(heard: String, [FastPathApplication])
        case none
    }

    /// The installed app `object` names, by the rule of "abre X". By ear (`byEar`) only an app that is running.
    private func namedApplication(_ object: String, byEar: Bool) -> NamedApplication {
        guard let appResolver, !Self.positionWords.contains(object) else { return .none }
        if Self.ordinaryWords.contains(object) { return applicationCalled(object).map(NamedApplication.one) ?? .none }
        if Self.isCommonWord(object) || SearchSites.service(named: object.split(separator: " ").map(String.init)) != nil {
            return appResolver.application(wholeNamed: object).map(NamedApplication.one) ?? .none
        }
        if let app = application(said: object) { return .one(app) }
        if appResolver.hasApplicationAlias(object) { return .none }
        let tied = appResolver.tiedApplications(for: object)
        if tied.count > 1 { return .several(heard: object, tied) }
        if let canonical = effectiveAppAliases[object], let app = appResolver.resolveApplication(named: canonical) {
            return .one(app)
        }
        if byEar, !isByNameOnly, let app = appResolver.similarApplications(to: object).first,
           appResolver.isApplicationRunning(bundleID: app.bundleID) == true {
            return .one(app)
        }
        return .none
    }

    /// "o Safari e o Notas": more than one app, which the planner can do and a screen item cannot.
    private func namesSeveral(_ words: [String]) -> Bool {
        guard let end = words.firstIndex(where: CompoundRequest.connectors.contains), end > 0 else { return false }
        if case .one = namedApplication(words[..<end].joined(separator: " "), byEar: false) { return true }
        return false
    }

    private static func withoutCourtesy(_ words: [String]) -> [String] {
        var rest = words
        while let last = rest.last {
            if ["favor", "please", "agora", "now", "ai"].contains(last) {
                rest.removeLast()
                if last == "favor", rest.last == "por" { rest.removeLast() }
            } else if rest.count > 2, ["pra mim", "para mim", "for me"].contains(rest.suffix(2).joined(separator: " ")) {
                rest.removeLast(2)
            } else {
                break
            }
        }
        return rest
    }
}

extension FastPathEngine {
    /// Whether `transcript` asks for the window of `front` in full screen: "põe a janela em tela cheia", "make Safari full screen" with Safari in front.
    public func fillsTheScreen(_ transcript: Transcript, front: AppRef) -> Bool {
        guard !Self.isAskedBackOrQuoted(transcript.text), let asked = CommandGrammar.askedOfAWindow(body(of: transcript).words), asked.command == .maximizeWindow else { return false }
        return asked.isTheOneInFront || appResolver?.application(wholeNamed: asked.name.joined(separator: " "))?.bundleID == front.bundleID
    }

    /// Whether `decision` hides, minimizes or fills the screen with an app that was only named ("esconde o terminal"): something in front may have
    /// that name, and only the screen tells. "Esconde o app Terminal" is settled by the words.
    public func mayHideAPartOfTheWindow(_ decision: FastPathDecision, _ transcript: Transcript) -> Bool {
        guard decision.actions.count == 2, case .openApplication = decision.actions[0], case let .press(combo) = decision.actions[1],
              [.hideApp, .minimizeWindow, .maximizeWindow].contains(where: { (command: CommonCommand) in command.keys(on: system) == [combo] }) else { return false }
        return CommandGrammar.askedOfAWindow(body(of: transcript).words)?.isSaidToBeAnApp != true
    }
}
