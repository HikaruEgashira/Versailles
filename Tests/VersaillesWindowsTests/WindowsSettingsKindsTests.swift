import CWinNative
import Foundation
import Testing
import WinSDK
@testable import VersaillesWindows

/// The lines that not every page has: what is off, buttons without words, text of many lines, a list that is searched, and the level.
private func page(
    first: Bool = true, text: String = "uma\nduas", preview: String = "Uma linha\nOutra linha", chosen: String = "b", on: Bool = true, note: Bool = false,
    words: [String] = ["Água clara", "Bola azul", "Casa Rápida", "Dado azul"]
) -> [SettingsLine] {
    [
        .page(.providers, title: "Primeira"),
        .group("Em ordem"), .button("restore", "Restaurar", .link, enabled: !first),
        .row("Um lugar", "Explica o lugar"), .icon("up", "Subir", .add, enabled: !first), .icon("down", "Descer", .remove, enabled: first), .toggle("locked", true, enabled: on),
        .row("Um texto longo", "Explica o texto"), .paragraph("long", value: text, lines: 3, hint: "Conte o que houve"),
        .row("Um texto pronto"), .preview(preview, lines: 3),
        .row("Um nome", "Explica o nome"), .button("close", "Fechar"),
        .search("name", value: chosen, hint: "Buscar", of: "de", none: "Nada encontrado", rows: 3, words.map { .init(value: String($0.prefix(1)).lowercased(), title: $0) }),
        .row("Um som"), .level,
        .row(""), .button("save", "Salvar", .main),
        .page(.voice, title: "Segunda"),
    ] + (1...20).flatMap { [SettingsLine.row("Linha \($0)"), .toggle("line\($0)", false)] } + (note ? [.note("Uma nota")] : [])
}

/// Tabs over rows that are put in order, a recorder that is a field, and what has no card.
private func ordered(tab: String = "decision", _ rows: [String] = ["a", "b", "c"]) -> [SettingsLine] {
    [
        .page(.providers, title: "Primeira"),
        .tabs("kind", value: tab, [.init(value: "decision", title: "Decisão"), .init(value: "text", title: "Texto")]), .icon("add", "Adicionar", .add),
    ] + rows.flatMap { id -> [SettingsLine] in
        [.row("Linha \(id.uppercased())", "Explica a linha", on: .line), .handle("move:\(id)", up: "Subir", down: "Descer"), .button("edit:\(id)", "Configurar")]
    } + [
        .row("", "Usar só o que é daqui", on: .bare), .toggle("local", true, side: .left),
        .row("Atalho"), .recorder("record", "De outro jeito", recording: "Pressione", wide: true, hint: "A mudança é imediata."),
        .row("", on: .bare), .button("test", "Testar"), .button("restore", "Voltar ao padrão"),
        .page(.voice, title: "Segunda"),
    ]
}

private extension HiddenSettings {
    /// The upper half of each handle.
    var grips: [HWND] { controls("BUTTON").filter { text($0) == "Subir" } }
    var fields: [HWND] { controls("EDIT") } // the long text, the one to read and the search
    var list: HWND { controls("LISTBOX")[0] }
    /// What the list of the search has in sight.
    var found: [String] {
        (0..<SendMessageW(list, UINT(LB_GETCOUNT), 0, 0)).map { index in
            var text = [WCHAR](repeating: 0, count: 200)
            SendMessageW(list, UINT(LB_GETTEXT), WPARAM(index), text.withUnsafeMutableBufferPointer { LPARAM(Int(bitPattern: $0.baseAddress)) })
            return String(decoding: text.prefix { $0 != 0 }, as: UTF16.self)
        }
    }
    var marked: Int { Int(SendMessageW(list, UINT(LB_GETCURSEL), 0, 0)) }
    /// The words beside the title, that say how many there are.
    var count: String? { controls("STATIC").map(text).first { $0.first?.isNumber == true || $0 == "Nada encontrado" } }

    /// Letters of the keyboard, where the focus is.
    func write(_ words: String) {
        for unit in words.utf16 { PostMessageW(focused, UINT(WM_CHAR), WPARAM(unit), 1) }
        settle()
    }
}

@Suite struct SettingsKindsTests {
    @Test func aLongTextKeepsItsLinesAndTheRestDoesNot() {
        #expect(SettingsLine.encode([.paragraph("id", value: "a\r\nb\nc\td", lines: 4, hint: "e\nf")]) == "paragraph\tid\ta\u{1F}b\u{1F}c d\t4\te f")
        #expect(SettingsLine.encode([.preview("a\nb", lines: 2)]) == "preview\ta\u{1F}b\t2")
    }

    @Test func whatIsOffSaysSo() {
        #expect(SettingsLine.encode([.toggle("a", true, word: "Perguntar"), .toggle("a", true, enabled: false)])
            == "switch\ta\t1\t\tPerguntar\nswitch\ta\t1\toff\t")
        #expect(SettingsLine.encode([.button("a", "B", enabled: false), .icon("a", "B", .add)]) == "button\ta\tB\tplain\toff\nbutton\ta\tB\ticon\t\t\u{E710}")
    }

    /// The Linux window reads these too: what is written here is what it draws.
    @Test(arguments: [
        (SettingsLine.tabs("provider.tab", value: "text", [.init(value: "decision", title: "Decisão"), .init(value: "text", title: "Texto")]),
         "tabs\tprovider.tab\ttext\tdecision\tDecisão\ttext\tTexto"),
        (.group("Tema da barra"), "group\tTema da barra"),
        (.group("Tema da barra", detail: "Vale já."), "group\tTema da barra\tVale já."),
        (.group("Palavras", mark: .words), "group\tPalavras\t\twords"),
        (.row("Microfone", "Ouve"), "row\tMicrofone\tOuve"),
        (.row("Microfone", "Ouve", mark: .check, on: .line), "row\tMicrofone\tOuve\tcheck\tline"),
        (.row("Modo silencioso", on: .bare), "row\tModo silencioso\t\t\tbare"),
        (.handle("provider.move:jev", up: "Mover para cima", down: "Mover para baixo"), "handle\tprovider.move:jev\tMover para cima\tMover para baixo"),
        (.toggle("a", true, side: .left), "switch\ta\t1\t\t\tleft"),
        (.option("v", value: "x", on: true, title: "T", detail: "D"), "option\tv\tx\t1\tT\tD\t\t\t"),
        (.status(.accent, "recomendado"), "status\taccent\trecomendado"),
        (.recorder("r", "Clique", recording: "Pressione"), "recorder\tr\tClique\tPressione"),
        (.recorder("r", "Clique", recording: "Pressione", wide: true, hint: "A mudança é imediata."), "recorder\tr\tClique\tPressione\twide\tA mudança é imediata."),
        (.column(.left), "column\tleft"),
        (.ring(1, of: 2, label: "1 de 2 permissões"), "ring\t1\t2\t1 de 2 permissões"),
    ])
    func whatTheMacPagesHaveIsWritten(_ line: SettingsLine, _ text: String) { #expect(SettingsLine.encode([line]) == text) }
}

extension WindowsPillTests {
    @Test func aScreenReaderFindsTheOtherKinds() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        let read = try settings.read()
        for line in ["Button | Restaurar | disabled", "Button | Subir | Um lugar | disabled", "Button | Descer | Um lugar",
                     "Edit | Um texto longo | Explica o texto. Conte o que houve | uma\r\nduas", "Edit | Um texto pronto | Uma linha\r\nOutra linha",
                     "Edit | Buscar | Um nome", "List | Um nome", "ListItem | Bola azul | chosen", "Text | 4"] {
            #expect(read.contains(line), "\(line) in \(read)")
        }
    }

    @Test func tabGoesOverWhatCanBeUsed() throws {
        let settings = HiddenSettings(page(on: false))
        defer { settings.host.stop() }
        func order() throws -> [HWND] {
            var stop = GetNextDlgTabItem(settings.window, settings.tabs[0], false), order: [HWND] = []
            while let here = stop, here != settings.tabs[0], order.count < 20 {
                order.append(here)
                stop = GetNextDlgTabItem(settings.window, here, false)
            }
            return order
        }
        let (fields, list) = (settings.fields, settings.list)
        #expect(try order() == [settings.button("Descer"), fields[0], fields[1], settings.button("Fechar"), fields[2], list, settings.button("Salvar")])
        settings.update(page(first: false))
        #expect(try order() == [settings.button("Restaurar"), settings.button("Subir"), settings.button("Um lugar"), fields[0], fields[1], settings.button("Fechar"),
                                fields[2], list, settings.button("Salvar")])
        // A field with many lines does not keep Tab for itself.
        settings.enter(fields[0])
        settings.press(VK_TAB)
        #expect(settings.focused == fields[1])
        settings.press(VK_TAB)
        #expect(try settings.focused == settings.button("Fechar"))
        #expect(settings.heard().isEmpty)
    }

    @Test func whatIsOffDoesNothingAndDoesNotKeepTheKeyboard() throws {
        let settings = HiddenSettings(page(first: false))
        defer { settings.host.stop() }
        try settings.click("Subir")
        #expect(settings.heard() == ["up="])
        settings.enter(try settings.button("Subir"))
        #expect(settings.heard() == ["up="])
        // It went up, and is the first now.
        settings.update(page())
        #expect(try settings.focused == settings.button("Descer") && !IsWindowEnabled(settings.button("Subir")))
        settings.press(VK_RETURN)
        #expect(settings.heard() == ["down="])
        settings.update(page(first: false))
        #expect(try settings.focused == settings.button("Subir"))
        // The same when the page is made again.
        settings.update(page(note: true))
        #expect(try settings.focused == settings.button("Descer"))
    }

    /// A drawing alone does not say what it does.
    @Test func theMouseIsToldTheNameOfAButtonWithoutWords() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        let tips = try #require(ownWindow("tooltips_class32"))
        #expect(SendMessageW(tips, UINT(TTM_GETTOOLCOUNT), 0, 0) == 2)
        settings.open(page(), .voice)
        #expect(ownWindow("tooltips_class32") == nil)
    }

    @Test func enterBeginsAnotherLineOfALongTextAndEscDoesNotCloseTheWindow() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        let field = settings.fields[0]
        settings.enter(field)
        settings.type("primeira", in: field)
        settings.press(VK_RETURN)
        settings.write("segunda")
        #expect(settings.text(field) == "primeira\r\nsegunda")
        settings.press(VK_ESCAPE)
        settings.update(page(text: "outro"))
        #expect(settings.window != nil && settings.text(field) == "primeira\r\nsegunda" && settings.heard().isEmpty, "it is still being typed")
        settings.press(VK_TAB)
        #expect(settings.heard() == ["long=primeira\nsegunda"])
        settings.update(page(text: "outro\ntexto"))
        #expect(settings.text(field) == "outro\r\ntexto")
    }

    @Test func aTextToReadScrollsWhenItIsLongAndIsNeverChanged() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        let field = settings.fields[1]
        func hasBar() -> Bool { GetWindowLongW(field, GWL_STYLE) & WS_VSCROLL != 0 }
        #expect(!hasBar())
        settings.update(page(preview: (1...30).map { "Linha \($0)" }.joined(separator: "\n")))
        #expect(hasBar() && settings.fields[1] == field)
        settings.enter(field)
        settings.write("nada")
        settings.press(VK_RETURN)
        settings.leave(field)
        #expect(settings.text(field).hasPrefix("Linha 1\r\nLinha 2\r\n") && settings.text(field).hasSuffix("Linha 30"))
        #expect(settings.heard() == ["save="], "Enter does what the page is for")
        settings.update(page())
        #expect(!hasBar())
    }

    @Test func aListIsSearchedWithoutCapitalsOrAccents() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        let search = settings.fields[2]
        #expect(settings.found == ["Água clara", "Bola azul", "Casa Rápida", "Dado azul"] && settings.marked == 1 && settings.count == "4")
        settings.enter(search)
        for (typed, found, count) in [("AGUA", ["Água clara"], "1 de 4"), ("rapida", ["Casa Rápida"], "1 de 4"), (" azul ", ["Bola azul", "Dado azul"], "2 de 4"),
                                      ("nenhuma", [], "Nada encontrado"), ("", ["Água clara", "Bola azul", "Casa Rápida", "Dado azul"], "4")] {
            settings.type(typed, in: search)
            #expect(settings.found == found && settings.count == count, "\(typed): \(settings.found), \(settings.count ?? "")")
        }
        #expect(settings.heard().isEmpty, "looking is not choosing")
        // With no list to go to, the arrows leave the person where they are.
        settings.type("nenhuma", in: search)
        for key in [VK_DOWN, VK_UP, VK_RETURN] { settings.press(key) }
        #expect(settings.focused == search && settings.heard().isEmpty)
    }

    @Test func aSearchIsAllByKeyboard() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        let (search, list) = (settings.fields[2], settings.list)
        settings.enter(search)
        settings.write("azul")
        settings.press(VK_RETURN)
        #expect(settings.heard() == ["name=b"], "the first one found")
        settings.press(VK_DOWN)
        #expect(settings.focused == list && settings.marked == 1)
        settings.press(VK_RETURN)
        #expect(settings.heard() == ["name=d"])
        settings.press(VK_UP)
        #expect(settings.focused == list && settings.marked == 0)
        settings.press(VK_UP)
        #expect(settings.focused == search, "above the first one is the field")
        settings.press(VK_DOWN)
        settings.write("x")
        #expect(settings.focused == search && settings.text(search).contains("x") && settings.found.isEmpty, "letters go on being typed in the field")
        settings.press(VK_ESCAPE)
        #expect(settings.window != nil && settings.heard() == ["name.close="])
    }

    @Test func aClickChoosesAndTheEmptyPartOfTheListDoesNot() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        settings.enter(settings.fields[2])
        settings.type("azul", in: settings.fields[2])
        let line = Int(SendMessageW(settings.list, UINT(LB_GETITEMHEIGHT), 0, 0))
        for (row, told) in [(1, ["name=d"]), (0, ["name=b"]), (2, [])] {
            let place = LPARAM((row * line + line / 2) << 16 | 20)
            for message in [WM_LBUTTONDOWN, WM_LBUTTONUP] { SendMessageW(settings.list, UINT(message), 0, place) }
            #expect(settings.heard() == told, "line \(row)")
        }
    }

    /// What is being looked for is of the window: the rest of the app goes on around it.
    @Test func anUpdateLeavesTheSearchAsItIs() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        settings.enter(settings.fields[2])
        settings.write("azul")
        settings.press(VK_DOWN)
        settings.update(page(chosen: "d"))
        #expect(settings.found == ["Bola azul", "Dado azul"] && settings.count == "2 de 4" && settings.focused == settings.list)
        settings.press(VK_UP)
        // Another control on the page, and the page is made again.
        settings.update(Array(page(chosen: "d").prefix(2)) + page(chosen: "d").dropFirst(3))
        #expect(settings.text(settings.fields[2]) == "azul" && settings.found == ["Bola azul", "Dado azul"] && settings.count == "2 de 4")
        settings.update(page(words: ["Bola azul", "Dado azul", "Escada azul", "Folha"]))
        #expect(settings.found == ["Bola azul", "Dado azul", "Escada azul"] && settings.count == "3 de 4")
        #expect(settings.heard().isEmpty)
    }

    /// The level comes many times a second, so nothing is described again.
    @Test func theLevelMovesTheBarAndNothingElse() throws {
        versailles_win_settings_level(50) // with no window there is nobody to hear it
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        let title = try #require(settings.controls("STATIC").first { settings.text($0) == "Um som" }), window = try #require(GetParent(title))
        SendMessageW(window, UINT(WM_MOUSEWHEEL), WPARAM(UInt32(bitPattern: -120 * 100 << 16)), 0) // to the end of the page
        /// Which parts of the bar have its color: near the start, before the middle, after it, and near the end.
        func lit() throws -> [Bool] {
            settings.settle()
            let place = settings.place(of: title), y = place.bottom + 9 * LONG(GetDpiForWindow(window)) / 96
            var r = RECT()
            GetClientRect(window, &r)
            try #require(y < r.bottom, "the bar is in sight")
            let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, r.right, r.bottom)
            defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
            SelectObject(dc, bitmap)
            SendMessageW(window, UINT(WM_PRINTCLIENT), WPARAM(UInt(bitPattern: dc)), LPARAM(PRF_CLIENT))
            let colors = [5, 40, 60, 90, 98].map { GetPixel(dc, place.left + (place.right - place.left) * $0 / 100, y) }
            return colors.dropLast().map { $0 != colors[4] }
        }
        #expect(try lit() == [false, false, false, false], "what came before the window is not of it")
        for (level, parts) in [(50, [true, true, false, false]), (95, [true, true, true, true]), (10, [true, false, false, false]), (-3, [false, false, false, false])] {
            versailles_win_settings_level(Int32(level))
            #expect(try lit() == parts, "\(level)")
        }
        versailles_win_settings_level(50)
        settings.update(page(text: "outro"))
        #expect(try lit() == [true, true, false, false], "a new description knows nothing of it")
        #expect(settings.heard().isEmpty)
    }

    @Test func aNoticeTakesTheKeyboardToWhatItIsAbout() throws {
        let settings = HiddenSettings(page())
        defer { settings.host.stop() }
        settings.open([.window(title: "Configurações", at: "line18")] + page(), .voice)
        #expect(try settings.focused == settings.button("Linha 18"))
        var line = RECT(), window = RECT()
        GetWindowRect(try settings.button("Linha 18"), &line)
        GetWindowRect(settings.window, &window)
        #expect(line.top > window.top && line.bottom < window.bottom)
        settings.open([.window(title: "Configurações", at: "nothing")] + page(), .providers)
        #expect(settings.text(settings.fields[0]) == "uma\r\nduas", "the page, at least")
        settings.update([.window(title: "Configurações", at: "name")] + page(text: "outro"))
        #expect(settings.focused == settings.fields[2], "what the person did can take it elsewhere too")
        settings.update([.window(title: "Configurações")] + page(text: "mais um"))
        #expect(settings.focused == settings.fields[2])
        #expect(settings.heard().isEmpty)
    }

    // What the pages of the Mac have: tabs, rows that are put in order, and what the guide has under its words.

    @Test func aScreenReaderKnowsTheTabsAndMovesARow() throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        let read = try settings.read()
        for line in ["RadioButton | Decisão | chosen", "RadioButton | Texto", "Button | Subir | Linha A", "Button | Descer | Linha A",
                     "Button | De outro jeito | Atalho", "CheckBox | Usar só o que é daqui | on"] {
            #expect(read.contains(line), "\(line) in \(read)")
        }
        for half in settings.controls("BUTTON").filter({ settings.text($0) == "Descer" }).prefix(1) { SendMessageW(half, UINT(BM_CLICK), 0, 0) }
        #expect(settings.heard() == ["move:a=1"])
    }

    @Test func theKeyboardGoesOverTabsAndMovesRows() throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        settings.enter(try settings.button("Decisão"))
        settings.press(VK_RIGHT)
        #expect(settings.heard() == ["kind=text"])
        settings.update(ordered(tab: "text"))
        #expect(try settings.focused == settings.button("Texto"))
        settings.press(VK_TAB)
        settings.press(VK_TAB)
        #expect(settings.focused == settings.grips[0], "one stop for the two halves")
        settings.press(VK_DOWN)
        #expect(settings.heard() == ["move:a=1"])
        // The row went down, and the keyboard with it.
        settings.update(ordered(tab: "text", ["b", "a", "c"]))
        #expect(settings.focused == settings.grips[1])
        settings.press(VK_UP)
        #expect(settings.heard() == ["move:a=-1"])
    }

    @Test func aRowIsDraggedToItsPlaceAndEscGivesUp() throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        let grip = settings.grips[0], page = try #require(GetParent(grip)), high = settings.place(of: settings.grips[1]).top - settings.place(of: grip).top
        /// The steps of the way back to a place, without the clock.
        func settleRows() { for _ in 0..<60 { SendMessageW(page, UINT(WM_TIMER), 1, 0) } }
        func drag(by rows: Int, _ end: () -> Void) {
            let start = settings.place(of: grip).top
            SendMessageW(grip, UINT(WM_LBUTTONDOWN), 0, LPARAM(8 << 16 | 8))
            for part in 1...4 {
                // The place is told from where the handle is, which is out of sight while its row is in the hand.
                let by = Int(high) * rows * part / 4 + 8 + Int(start - settings.place(of: grip).top)
                SendMessageW(grip, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), LPARAM(Int(UInt32(bitPattern: Int32(by) << 16 | 8))))
            }
            end()
            settleRows()
        }
        drag(by: 2) { SendMessageW(grip, UINT(WM_LBUTTONUP), 0, 0) }
        #expect(settings.heard() == ["move:a=2"])
        settings.update(ordered(["b", "c", "a"]))
        #expect(settings.place(of: settings.grips[2]).left > 0, "the controls came back")
        drag(by: -1) { settings.press(VK_ESCAPE) }
        #expect(settings.heard().isEmpty && settings.window != nil, "the row went back, and the window stays")
        #expect(settings.place(of: settings.grips[2]).left > 0)
        #expect(settings.misplaced(scale: 96) == [])
    }

    @Test(arguments: [96, 120, 144, 192, 240]) func whatTheMacPagesHaveFits(_ scale: Int) throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        settings.size(760, 520, scale: scale)
        #expect(settings.misplaced(scale: scale) == [])
    }

    /// For the eye, as in `pictures`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"] != nil), arguments: [false, true])
    func picturesOfTheOtherKinds(light: Bool) throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try withWindows(light: light) {
            let settings = HiddenSettings(page(preview: (1...30).map { "Linha \($0)" }.joined(separator: "\n"),
                                               words: ["exemplo/modelo-grande", "exemplo/modelo-de-nome-bem-comprido", "outro/modelo"] + (1...20).map { "teste/modelo-\($0)" }))
            defer { settings.host.stop() }
            for scale in [96, 144] {
                settings.size(860, 760, scale: scale)
                versailles_win_settings_level(65)
                settings.settle()
                for (name, look) in [("top", settings.fields[0]), ("search", settings.fields[2])] {
                    settings.enter(look)
                    if name == "search" { settings.press(VK_DOWN) }
                    let file = "kinds-\(light ? "light" : "dark")-\(scale * 100 / 96)-\(name).png"
                    try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent(file))
                }
            }
        }
    }
}
