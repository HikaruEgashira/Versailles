import Testing
@testable import VersaillesCore

@Suite("Keys as each keyboard writes them")
struct KeyNamesTests {
    struct Chord: Sendable {
        let key: String
        let modifiers: Set<Modifier>
        /// Nil where the Mac has no name of its own for the key and writes the one the code uses.
        let mac: String?
        let windows: String
        /// Nil where it is the same as on Windows.
        var linux: String?
    }

    static let chords: [Chord] = [
        Chord(key: "s", modifiers: [.command, .shift], mac: "⇧⌘S", windows: "Ctrl+Shift+S"),
        Chord(key: "v", modifiers: [.command], mac: "⌘V", windows: "Ctrl+V"),
        // Typed as another chord there, so it is told as that one.
        Chord(key: "q", modifiers: [.command], mac: "⌘Q", windows: "Alt+F4"),
        Chord(key: "delete", modifiers: [.command, .option], mac: "⌥⌘Delete", windows: "Shift+Delete"),
        // A file goes to the Trash with it, and Backspace would only go back a folder.
        Chord(key: "delete", modifiers: [.command], mac: "⌘Delete", windows: "Delete"),
        Chord(key: "delete", modifiers: [.control], mac: "⌃Delete", windows: "Ctrl+Backspace"),
        Chord(key: "up", modifiers: [.command], mac: "⌘↑", windows: "Ctrl+Home"),
        Chord(key: "left-bracket", modifiers: [.command], mac: nil, windows: "Alt+←"),
        Chord(key: "delete", modifiers: [], mac: "Delete", windows: "Backspace"),
        Chord(key: "forward-delete", modifiers: [], mac: "Delete para a frente", windows: "Delete"),
        Chord(key: "return", modifiers: [], mac: "Return", windows: "Enter"),
        Chord(key: "space", modifiers: [.command], mac: "⌘Espaço", windows: "Ctrl+Espaço"),
        Chord(key: "comma", modifiers: [.command], mac: nil, windows: "Ctrl+,"),
        Chord(key: "h", modifiers: [.command], mac: "⌘H", windows: "Ctrl+H", linux: "Super+H"),
        Chord(key: "m", modifiers: [.command], mac: "⌘M", windows: "Ctrl+M", linux: "Super+H"),
        Chord(key: "h", modifiers: [.control], mac: "⌃H", windows: "Ctrl+H"),
        Chord(key: "left", modifiers: [.control, .function], mac: nil, windows: "Ctrl+←", linux: "Super+←"),
        Chord(key: "f", modifiers: [.control, .function], mac: nil, windows: "Ctrl+F", linux: "Super+↑"),
    ]

    @Test("Each system writes a chord its own way", arguments: chords)
    func written(chord: Chord) throws {
        let combo = try KeyCombo(key: chord.key, modifiers: chord.modifiers)
        if let mac = chord.mac { #expect(combo.written(on: .mac, english: false) == mac) }
        #expect(combo.written(on: .windows, english: false) == chord.windows)
        #expect(combo.written(on: .linux, english: false) == chord.linux ?? chord.windows)
    }

    @Test("And the ones of Linux that have a name there", arguments: [(.printScreen, "Shift+Print Screen"), (.showDesktop, "Super+D"), (.startMenu, "Super")] as [(WindowsCommand, String)])
    func theOnesOfLinux(_ command: WindowsCommand, _ written: String) { #expect(KeyCombo(command).written(on: .linux, english: false) == written) }

    /// The ones typed with the Windows key, and what no key does, told by what it is.
    @Test("What only Windows has is written by what goes down, or by what it does", arguments: [
        (.printScreen, "Windows+Print Screen"), (.showDesktop, "Windows+D"), (.startMenu, "Windows"), (.allWindows, "Windows+Tab"),
        (.desktopLeft, "Windows+Ctrl+←"), (.desktopRight, "Windows+Ctrl+→"), (.searchWindows, "Windows+S"), (.captureArea, "Windows+Shift+S"),
        (.emojiPanel, "Windows+."), (.hideApp, "esconder o app"), (.minimizeWindow, "minimizar a janela"), (.maximizeWindow, "maximizar a janela"),
        (.windowLeft, "pôr a janela na metade esquerda da tela"), (.windowRight, "pôr a janela na metade direita da tela"), (.lockScreen, "bloquear o computador"),
        (.windowTop, "pôr a janela na metade de cima da tela"), (.windowBottom, "pôr a janela na metade de baixo da tela"),
        (.windowTopLeft, "pôr a janela no canto superior esquerdo da tela"), (.windowTopRight, "pôr a janela no canto superior direito da tela"),
        (.windowBottomLeft, "pôr a janela no canto inferior esquerdo da tela"), (.windowBottomRight, "pôr a janela no canto inferior direito da tela"),
    ] as [(WindowsCommand, String)])
    func whatOnlyWindowsHas(_ command: WindowsCommand, _ written: String) {
        #expect(KeyCombo(command).written(on: .windows, english: false) == written)
    }

    @Test func theSpaceBarInEnglish() throws {
        let combo = try KeyCombo(key: "space", modifiers: [.control])
        #expect(combo.written(on: .windows, english: true) == "Ctrl+Space")
        #expect(combo.written(on: .mac, english: true) == "⌃Space")
    }
}
