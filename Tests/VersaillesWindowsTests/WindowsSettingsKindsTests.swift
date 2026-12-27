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
        (.status(.accent, "recomendado"), "status\taccent\trecomendado"), (.status(.small, "ou fale"), "status\tsmall\tou fale"),
        (.status(.current, "Ctrl+Alt+Espaço"), "status\tcurrent\tCtrl+Alt+Espaço"), (.request("“Abre”"), "request\t“Abre”"),
        (.button("a", "Sem falar", .quiet), "button\ta\tSem falar\tquiet\t"),
        (.row("Ouvindo…", "Continue", mark: .microphone, on: .heard), "row\tOuvindo…\tContinue\tmicrophone\theard"),
        (.row("Não ouvi nada.", mark: .attention, on: .said), "row\tNão ouvi nada.\t\tattention\tsaid"),
        (.recorder("r", "Clique", recording: "Pressione"), "recorder\tr\tClique\tPressione"),
        (.recorder("r", "Clique", recording: "Pressione", wide: true, hint: "A mudança é imediata."), "recorder\tr\tClique\tPressione\twide\tA mudança é imediata."),
        (.row("Frases", "Dica", on: .parted), "row\tFrases\tDica\t\tparted"),
        (.row("", on: .joined), "row\t\t\t\tjoined"),
        (.button("add", "Adicionar", .add), "button\tadd\tAdicionar\tadd\t"),
        (.adder("add", "Adicionar"), "button\tadd\tAdicionar\tplain\ttyped"),
        (.chip("less", word: "Uma", name: "Remover Uma"), "button\tless\tRemover Uma\tchip\t\tUma\t"),
        (.chip("less", word: "Uma", name: "Remover Uma", lit: true), "button\tless\tRemover Uma\tchip\t\tUma\t1"),
        (.text("id", value: "v", width: 9, enabled: false), "text\tid\tv\t9\t\t\toff"),
        (.note("Explica.", explains: true), "note\tExplica.\tswitch"),
        (.row("Tempo", "10–300", on: .inline), "row\tTempo\t10–300\t\tinline"),
        (.icon("a", "Remover a frase", .minus), "button\ta\tRemover a frase\ticon\t\t\u{E738}"),
        (.text("t", value: "v", width: 260), "text\tt\tv\t260\t"),
        (.text("t", value: "v", width: 260, hint: "h", name: "Frase 1"), "text\tt\tv\t260\th\tFrase 1"),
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

    /// The words may be outside the row of the switch: what is agreed to is still said with it.
    @Test func whatExplainsASwitchIsReadWithIt() async throws {
        let settings = HiddenSettings([.page(.privacy, title: "Primeira"), .row("Guardar"), .toggle("keep", false, side: .left), .button("erase", "Apagar"),
                                       .note("Desligar apaga tudo.", explains: true), .row("Outra"), .toggle("other", true), .note("De nenhuma.")])
        defer { settings.host.stop() }
        let read = try settings.read()
        #expect(read.contains("CheckBox | Guardar | Desligar apaga tudo. | off") && read.contains("CheckBox | Outra | on"), "\(read)")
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

    /// Takes the row at `index` by its handle and moves it by `rows` places, without letting it go.
    private func lift(_ index: Int, by rows: Int, in settings: HiddenSettings) -> HWND {
        let grips = settings.grips, grip = grips[index], start = settings.place(of: grip).top
        let high = settings.place(of: grips[1]).top - settings.place(of: grips[0]).top
        SendMessageW(grip, UINT(WM_LBUTTONDOWN), 0, LPARAM(8 << 16 | 8))
        for part in 1...4 {
            // The place is told from where the handle is, which is out of sight while its row is in the hand.
            let by = Int(high) * rows * part / 4 + 8 + Int(start - settings.place(of: grip).top)
            SendMessageW(grip, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), LPARAM(Int(UInt32(bitPattern: Int32(by) << 16 | 8))))
        }
        return grip
    }

    /// The steps of the way to a place, without the clock.
    private func settleRows(_ settings: HiddenSettings) {
        guard let page = settings.grips.first.flatMap({ GetParent($0) }) else { return }
        for _ in 0..<60 { SendMessageW(page, UINT(WM_TIMER), 1, 0) }
        settings.settle()
    }

    private func areBack(_ settings: HiddenSettings) -> Bool { settings.grips.allSatisfy { settings.place(of: $0).left > 0 } && settings.misplaced(scale: 96) == [] }

    /// The row in the middle can go both ways, so one that stays was held back.
    @Test(arguments: [-1, 1]) func aRowIsDraggedToItsPlaceAndTheOrderIsToldAtOnce(_ way: Int) throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        let grip = lift(1, by: way, in: settings)
        #expect(settings.heard().isEmpty && settings.place(of: grip).left < 0, "in the hand")
        SendMessageW(grip, UINT(WM_LBUTTONUP), 0, 0)
        #expect(settings.heard() == ["move:b=\(way)"], "before the row gets to its place")
        settings.update(ordered(way > 0 ? ["a", "c", "b"] : ["b", "a", "c"]))
        #expect(settings.place(of: grip).left < 0, "the row goes on to its place")
        settleRows(settings)
        #expect(areBack(settings) && settings.heard().isEmpty)
        #expect(settings.focused == settings.grips[1 + way], "the keyboard went with the row")
    }

    @Test(arguments: ["Esc", "mouse"]) func aRowGoesBackWhenItIsGivenUpOrTheMouseIsLost(_ how: String) throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        for way in [-1, 1] {
            let grip = lift(1, by: way, in: settings)
            if how == "Esc" { settings.press(VK_ESCAPE) } else { SendMessageW(grip, UINT(WM_CAPTURECHANGED), 0, 0) }
            SendMessageW(grip, UINT(WM_LBUTTONUP), 0, 0) // it still comes, after the key
            settleRows(settings)
            #expect(settings.heard().isEmpty && settings.window != nil, "\(way)")
            #expect(settings.grips[1] == grip && areBack(settings))
        }
    }

    @Test func closingTheWindowKeepsTheOrderOfARowThatWasLetGoAndOnlyOfThat() throws {
        for isLetGo in [true, false] {
            let settings = HiddenSettings(ordered())
            defer { settings.host.stop() }
            let grip = lift(1, by: 1, in: settings)
            if isLetGo { SendMessageW(grip, UINT(WM_LBUTTONUP), 0, 0) }
            SendMessageW(settings.window, UINT(WM_CLOSE), 0, 0)
            #expect(settings.heard() == (isLetGo ? ["move:b=1", "window.closed="] : ["window.closed="]) && settings.window == nil)
        }
    }

    @Test func anotherPageWhileARowGoesToItsPlaceLosesNothing() throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        SendMessageW(lift(1, by: -1, in: settings), UINT(WM_LBUTTONUP), 0, 0)
        settings.update(ordered(["b", "a", "c"]))
        SendMessageW(settings.tabs[1], UINT(BM_CLICK), 0, 0)
        settings.settle()
        #expect(settings.heard() == ["move:b=-1"] && settings.grips.isEmpty, "the page of the voice has no rows")
        SendMessageW(settings.tabs[0], UINT(BM_CLICK), 0, 0)
        settings.settle()
        #expect(try settings.read().first { $0.hasPrefix("Button | Subir") } == "Button | Subir | Linha B", "what had come meanwhile")
        #expect(areBack(settings))
    }

    @Test func otherRowsWhileOneIsInTheHandWaitForIt() throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        let grip = lift(1, by: -1, in: settings)
        settings.update(ordered(["b", "c"]))
        #expect(settings.grips.count == 3 && settings.place(of: grip).left < 0, "the row stays in the hand")
        SendMessageW(grip, UINT(WM_LBUTTONUP), 0, 0)
        #expect(settings.heard() == ["move:b=-1"])
        settleRows(settings)
        #expect(settings.grips.count == 2 && areBack(settings))
    }

    /// The guide has its words at the left of the rows, at the same height.
    @Test func inTheGuideOnlyTheRowsAreLifted() throws {
        let words = ["Escolha quem decide", "O texto da esquerda.", "A nota da esquerda."]
        let setup: [SettingsLine] = [.setup(step: 4, of: 7, label: "Passo 4 de 7", storyWidth: 254, title: words[0], body: words[1], detail: words[2])]
            + ordered().dropFirst().prefix { if case .page = $0 { false } else { true } }
        let settings = HiddenSettings(setup)
        defer { settings.host.stop() }
        func story() throws -> [RECT] { try words.map { word in settings.place(of: try #require(settings.controls("STATIC").first { settings.text($0) == word })) } }
        let before = try story(), rows = settings.grips.map { settings.place(of: $0) }
        #expect(before.contains { $0.top < rows[2].bottom && $0.bottom > rows[0].top }, "side by side")
        let grip = lift(1, by: 1, in: settings), during = try story()
        #expect(during.map(\.left) == before.map(\.left) && settings.grips.allSatisfy { settings.place(of: $0).left < 0 })
        SendMessageW(grip, UINT(WM_LBUTTONUP), 0, 0)
        #expect(settings.heard() == ["move:b=1"])
        settleRows(settings)
        #expect(settings.grips.map { settings.place(of: $0).left } == rows.map(\.left))
    }

    @Test(arguments: [96, 120, 144, 192, 240]) func whatTheMacPagesHaveFits(_ scale: Int) throws {
        let settings = HiddenSettings(ordered())
        defer { settings.host.stop() }
        settings.size(760, 520, scale: scale)
        #expect(settings.misplaced(scale: scale) == [])
    }

    // A card of many rows.

    private func card(_ phrases: [String] = ["Um nome", "Outro nome"]) -> [SettingsLine] {
        [.page(.voice, title: "Primeira"),
         .row("Ouvir", String(repeating: "Explica o que isto faz. ", count: 12)), .toggle("on", false, side: .left),
         .row("Frases", "Uma dica curta.", on: .parted), .button("add", "Adicionar", .add), .button("back", "Voltar")]
            + phrases.enumerated().flatMap { number, phrase -> [SettingsLine] in
                [.row("", on: .joined), .text("phrase:\(number)", value: phrase, width: 200, name: "Frase \(number + 1)"),
                 .icon("remove:\(number)", "Remover a frase \(phrase)", .minus)]
            }
            + [.row("Tolerância", on: .joined), .tabs("much", value: "a", [.init(value: "a", title: "Exata"), .init(value: "b", title: "Normal")]),
               .row("Testar", "Veja se chega bem.", on: .parted), .button("test", "Testar"),
               .row("Fora do cartão"), .toggle("other", true)]
    }

    @Test(arguments: [96, 144, 240]) func aFieldIsAsWideAsItsCardAndTheWordsOfASwitchGoUnderIt(_ scale: Int) throws {
        let settings = HiddenSettings(card())
        defer { settings.host.stop() }
        let px = { $0 * scale / 96 }
        for (width, height) in [(864, 554), (760, 520)] {
            settings.size(width, height, scale: scale)
            #expect(settings.misplaced(scale: scale) == [])
            func place(_ name: String) throws -> RECT { settings.place(of: try settings.button(name)) }
            let field = settings.place(of: settings.fields[0]), minus = try place("Remover a frase Um nome"), ring = Int32(px(4))
            #expect(Int(field.right - field.left) > px(width - 150))
            #expect(minus.left >= field.right && minus.top < field.bottom && minus.bottom > field.top)
            let toggle = settings.place(of: try #require(settings.controls("BUTTON").first { settings.text($0) == "Ouvir" }))
            let words = settings.place(of: try #require(settings.controls("STATIC").first { settings.text($0).hasPrefix("Explica") }))
            #expect(words.top >= toggle.bottom - ring && abs(words.left - toggle.left - ring) <= 1, "under the switch, from its left")
            #expect(Int(words.right - words.left) > px(width - 80), "as wide as the card")
            #expect(try place("Adicionar").right <= place("Voltar").left)
        }
    }

    @Test func aScreenReaderKnowsWhichPhraseItIs() throws {
        let settings = HiddenSettings(card())
        defer { settings.host.stop() }
        var read = try settings.read()
        for line in ["Edit | Frase 1 | Um nome", "Edit | Frase 2 | Outro nome", "Button | Remover a frase Um nome", "Button | Remover a frase Outro nome",
                     "Button | Adicionar | Frases"] {
            #expect(read.contains(line), "\(line) in \(read)")
        }
        #expect(read.contains { $0.hasPrefix("CheckBox | Ouvir | Explica") }, "\(read)")
        settings.update(card(["Um nome", "Mais um"]))
        read = try settings.read()
        #expect(read.contains("Button | Remover a frase Mais um") && read.contains("Edit | Frase 2 | Mais um"), "\(read)")
        SendMessageW(try settings.button("Remover a frase Mais um"), UINT(BM_CLICK), 0, 0)
        #expect(settings.heard() == ["remove:1="])
    }

    // The words of a list, the field that adds one, and a number among words.

    private func words(_ words: [String], field: String = "", number: String = "60", on: Bool = true) -> [SettingsLine] {
        [.page(.voice, title: "Primeira"),
         .row("", "Explica as palavras."), .row("", on: .joined), .text("new", value: field, width: 200, hint: "Outra"), .adder("new.add", "Adicionar")]
            + (words.isEmpty ? [] : [.row("", on: .joined)])
            + words.map { .chip("less:\($0)", word: $0, name: "Remover \($0)") }
            + [.row("Continuar", "Explica o que isto faz."), .toggle("on", on, side: .left),
               .row("Tempo (segundos)", "10–300", on: .inline), .text("time", value: number, width: 66, enabled: on)]
    }

    @Test(arguments: [96, 144, 240]) func theWordsOfAListGoSideBySideAndTheNumberIsUnderItsWords(_ scale: Int) throws {
        let long = String(repeating: "comprida", count: 20)
        let all = (1...20).map { "Palavra \($0)" } + [long, "Fim"], settings = HiddenSettings(words(all))
        defer { settings.host.stop() }
        settings.size(760, 640, scale: scale)
        #expect(settings.misplaced(scale: scale) == [])
        let places = try all.map { settings.place(of: try settings.button("Remover \($0)")) }, px = { Int32($0 * scale / 96) }
        #expect(places[0].top == places[1].top && places[1].left - places[0].right == px(6), "one beside the other")
        let lines = Set(places.map(\.top)).sorted()
        #expect(lines.count == 6 && lines[1] - lines[0] == px(28) + px(6), "\(lines)")
        #expect(places[20].left == places[0].left && places[21].top > places[20].top, "the long one has a line of its own")
        let number = settings.place(of: settings.fields[1]), toggle = settings.place(of: try settings.button("Continuar"))
        #expect(number.top > toggle.bottom && number.right - number.left < px(66))
    }

    @Test func theButtonThatAddsIsOnOnlyWhileThereIsSomethingToAdd() throws {
        let settings = HiddenSettings(words([]))
        defer { settings.host.stop() }
        let field = settings.fields[0], add = try settings.button("Adicionar")
        #expect(!IsWindowEnabled(add))
        settings.enter(field)
        settings.type("  ", in: field)
        #expect(!IsWindowEnabled(add), "spaces are nothing")
        settings.type("uma", in: field)
        #expect(IsWindowEnabled(add))
        settings.update(words([], number: "90"))
        #expect(IsWindowEnabled(add) && settings.text(field) == "uma", "what is being typed stays")
        SendMessageW(add, UINT(BM_CLICK), 0, 0)
        #expect(settings.heard() == ["new=uma", "new.add="] && settings.focused == field, "ready for the next one")
        settings.update(words(["uma"]))
        #expect(settings.text(settings.fields[0]).isEmpty && settings.focused == settings.fields[0])
        #expect(try !IsWindowEnabled(settings.button("Adicionar")))
        // Tab takes what was typed too, and goes on: the button it was at is off by then.
        settings.type("outra", in: settings.fields[0])
        settings.press(VK_TAB)
        #expect(settings.heard() == ["new=outra"])
        settings.update(words(["outra", "uma"]))
        #expect(try settings.focused == settings.button("Remover outra"))
    }

    @Test func aCommaEndsTheWordAndTheNextOneMayAlreadyBeOnItsWay() throws {
        let settings = HiddenSettings(words(["um"]))
        defer { settings.host.stop() }
        let field = settings.fields[0]
        settings.enter(field)
        settings.type("dois,", in: field)
        #expect(settings.heard() == ["new=dois,"] && settings.text(field).isEmpty)
        settings.type("tr", in: field)
        settings.update(words(["dois", "um"]))
        #expect(settings.text(settings.fields[0]) == "tr" && settings.focused == settings.fields[0] && settings.heard().isEmpty)
        // A number is not a list.
        settings.type("1,5", in: settings.fields[1])
        #expect(settings.text(settings.fields[1]) == "1,5" && settings.heard().isEmpty)
    }

    @Test func onlyANewPressOfBackspaceInTheEmptyFieldAsksForTheNewestWord() throws {
        let settings = HiddenSettings(words(["dois", "um"]))
        defer { settings.host.stop() }
        let field = settings.fields[0]
        settings.enter(field)
        settings.type("a", in: field)
        SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(VK_BACK), 1)
        #expect(settings.heard().isEmpty, "it erases what is typed")
        settings.type("", in: field)
        SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(VK_BACK), 1 | 1 << 30)
        #expect(settings.heard().isEmpty, "still held")
        SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(VK_BACK), 1)
        #expect(settings.heard() == ["new.add=newest"] && settings.focused == field)
        SendMessageW(settings.fields[1], UINT(WM_KEYDOWN), WPARAM(VK_BACK), 1)
        #expect(settings.heard().isEmpty)
    }

    @Test func theWordsOfAListAreOneStopForTabAndTheKeysThatEraseTakeThemAway() throws {
        let settings = HiddenSettings(words(["um", "dois", "três"]))
        defer { settings.host.stop() }
        settings.enter(settings.fields[0])
        settings.press(VK_TAB)
        #expect(try settings.focused == settings.button("Remover um"))
        settings.press(VK_RIGHT)
        #expect(try settings.focused == settings.button("Remover dois"))
        #expect(settings.heard().isEmpty, "going there takes nothing away")
        settings.press(VK_DELETE)
        #expect(settings.heard() == ["less:dois="])
        settings.update(words(["um", "três"]))
        #expect(try settings.focused == settings.button("Remover três"), "the next one takes its place")
        settings.press(VK_TAB)
        #expect(try settings.focused == settings.button("Continuar"))
        settings.enter(settings.fields[0])
        settings.press(VK_TAB)
        #expect(try settings.focused == settings.button("Remover três"), "where the keyboard was the last time")
        settings.press(VK_BACK)
        #expect(settings.heard() == ["less:três="])
        settings.update(words(["um"]))
        #expect(try settings.focused == settings.button("Remover um"))
        settings.press(VK_BACK)
        settings.update(words([]))
        #expect(settings.focused == settings.fields[0])
    }

    @Test func aClickOnAWordOnlyChoosesItAndOneOnTheCrossTakesItAway() throws {
        let settings = HiddenSettings(words(["um", "dois"]))
        defer { settings.host.stop() }
        let word = try settings.button("Remover dois"), place = settings.place(of: word)
        func click(at x: Int32) {
            let point = LPARAM(x | (place.bottom - place.top) / 2 << 16)
            for message in [WM_LBUTTONDOWN, WM_LBUTTONUP] { SendMessageW(word, UINT(message), 0, point) }
        }
        click(at: 10)
        #expect(settings.focused == word && settings.heard().isEmpty)
        click(at: place.right - place.left - 10)
        #expect(settings.heard() == ["less:dois="])
        SendMessageW(word, UINT(BM_CLICK), 0, 0)
        #expect(settings.heard() == ["less:dois="], "a screen reader has no mouse")
    }

    @Test func aNumberIsReadWithItsWordsAndIsOffWithItsSwitch() throws {
        let settings = HiddenSettings(words([]))
        defer { settings.host.stop() }
        #expect(try settings.read().contains("Edit | Tempo (segundos) | 10–300 | 60"))
        let field = settings.fields[1]
        settings.enter(field)
        settings.type("999", in: field)
        settings.press(VK_RETURN)
        #expect(settings.heard() == ["time=999"])
        settings.update(words([], number: "300", on: false))
        #expect(settings.text(field) == "300" && !IsWindowEnabled(field))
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
